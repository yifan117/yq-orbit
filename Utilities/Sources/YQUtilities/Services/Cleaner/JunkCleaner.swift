// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Rework scan sequencing, inventory and removal accounting.
// Modified by YQ Software Solutions on 2026-12-20: rebuild plugin, launch item, backup and Trash enumeration.

import AppKit
import Combine

/// Finds junk the Mac accumulates — leftovers of uninstalled apps, orphaned
/// startup items, caches, logs, developer build junk, the Trash, forgotten
/// screenshots — lets the user review every single path with its size, and
/// moves what they confirm to the Trash. Nothing is deleted in place,
/// nothing is touched while the scan runs, and nothing runs at all until the
/// user opens the tool.
///
/// The safety model, in order of importance:
/// 1. Review first. Every item shows its full path and size before anything
///    happens, and uncertain finds start unchecked.
/// 2. Trash, not delete. Every removal is a reversible move to the Trash
///    (the Trash category itself is the one explicit exception).
/// 3. Never guess against a living app. A leftover needs a bundle shaped
///    name whose owner is not installed, not running, not Apple, and not
///    related to any installed identifier (dot boundary family match),
///    or container metadata that names that owner. Shared wrappers and plain
///    names are never treated as proof in this general scan.
/// 4. Scoped roots only. Items come from fixed, well known junk locations,
///    plus the top level of the screenshot folders, where only files macOS
///    itself marked as screen captures are ever considered. The general
///    scan never enters another app's support tree; symbolic links are
///    never followed and each item is bound to its observed file identity.
final class JunkCleaner: ObservableObject {
    static let shared = JunkCleaner()

    enum Phase: Equatable {
        case idle
        case scanning
        case results
        case cleaning
        case done(freed: Int64, failed: Int)
    }

    struct Item: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let category: CleanerSupport.Category
        let size: Int64
        /// A short secondary line: the owning bundle identifier or label.
        let detail: String
        let fileIdentity: UninstallerSupport.FileIdentity?
        /// Whether this find is safe enough to clean without a second look.
        /// Recommended items start selected and live in the safe section of
        /// the interface; the rest wait unchecked under optional.
        let recommended: Bool
        var include: Bool

        var name: String { url.lastPathComponent }

        init(url: URL, category: CleanerSupport.Category, size: Int64,
             detail: String, recommended: Bool) {
            self.url = url
            self.category = category
            self.size = size
            self.detail = detail
            self.fileIdentity = UninstallerSupport.fileIdentity(at: url)
            self.recommended = recommended
            self.include = recommended
        }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.id == rhs.id && lhs.include == rhs.include
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published var items: [Item] = []
    /// The category currently being scanned, for the progress line.
    @Published private(set) var scanningCategory: CleanerSupport.Category?

    private init() {}

    /// Serializes scans so a re-scan started while one runs is ignored.
    private(set) var scanToken = UUID()
    /// Lets the running scan's background loop see a cancel; the token only
    /// guards what reaches the main thread.
    private var scanCancellation: CleanerSupport.ScanCancellation?
    private var scanHost: UUID?
    private var scanWasViewed = false
    let presentations = CleanupPresentations()

    var selectedSize: Int64 { items.lazy.filter(\.include).reduce(0) { $0 + $1.size } }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedCount: Int { items.lazy.filter(\.include).count }

    func items(in category: CleanerSupport.Category) -> [Item] {
        items.filter { $0.category == category }
    }

    func setInclude(_ include: Bool, for id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].include = include
    }

    /// A whole group in one pass and one published change. Going item by
    /// item searches the list and republishes it for each one, which holds
    /// the app for seconds on a group of thousands.
    func setInclude(_ include: Bool, forItems ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        items = items.map { item in
            guard ids.contains(item.id) else { return item }
            var result = item
            result.include = include
            return result
        }
    }

    func setInclude(_ include: Bool, forCategory category: CleanerSupport.Category) {
        for index in items.indices where items[index].category == category {
            items[index].include = include
        }
    }

    func reset() {
        scanToken = UUID()
        scanCancellation?.cancel()
        scanCancellation = nil
        scanHost = nil
        items = []
        scanningCategory = nil
        phase = .idle
    }

    /// Only the close button of the panel that started a scan cancels it.
    func cancelHostedScan(from host: UUID) {
        if phase == .scanning && scanHost == host { reset() }
    }

    /// Stopping the schedule can discard only its own unseen, unedited work.
    func discardUnseenScan(_ token: UUID) {
        guard scanToken == token, phase == .scanning || phase == .results,
              !scanWasViewed, !presentations.hasViewers,
              items.allSatisfy({ $0.include == $0.recommended }) else { return }
        reset()
    }

    /// The scheduler must get its own completion before it resets the model.
    func endHostedSession() {
        // Remember even a brief visit in case the schedule is switched off.
        if presentations.hasViewers { scanWasViewed = true }
        guard case .done(_, failed: 0) = phase, !CleanerScheduler.shared.isRunning else { return }
        reset()
    }

    // MARK: - Scan

    /// `attended: false` is a pass nobody watches: it skips the screenshot
    /// search, which reads the user's own folders and can ask for access.
    func scan(attended: Bool, host: UUID? = nil, token: UUID = UUID()) {
        guard phase != .scanning else { return }
        scanHost = attended ? host : nil
        scanWasViewed = attended || presentations.hasViewers
        scanToken = token
        scanCancellation?.cancel()
        let cancellation = CleanerSupport.ScanCancellation()
        scanCancellation = cancellation
        items = []
        phase = .scanning
        let screenshots = attended ? Self.screenshotSearch() : nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard !cancellation.isCancelled else { return }
            let audioPluginIDs = Self.installedAudioPluginBundleIDs()
            let installedApps = Self.installedBundleIDs()
            // Only the leftover pass claims entries from later categories.
            var claimed = Set<String>()
            var order: [CleanerSupport.Category] = [.leftovers, .loginItems, .caches, .logs,
                                                     .developer, .trash, .deviceBackups]
            if screenshots != nil { order.append(.screenshots) }
            for category in order {
                guard !cancellation.isCancelled else { return }
                DispatchQueue.main.async { [weak self] in
                    guard self?.scanToken == token else { return }
                    self?.scanningCategory = category
                }

                let batch: [Item]
                switch category {
                case .leftovers:
                    batch = Self.scanLeftovers(installedApps: installedApps, audioPluginIDs: audioPluginIDs)
                    claimed = Set(batch.map { $0.url.standardizedFileURL.path })
                case .loginItems:
                    batch = Self.scanOrphanedLaunchPlists(installed: installedApps.union(audioPluginIDs))
                case .caches:
                    batch = Self.scanCaches(excluding: claimed, audioPluginIDs: audioPluginIDs)
                case .logs:
                    batch = Self.scanLogs(excluding: claimed)
                case .developer:
                    batch = Self.scanDeveloperJunk()
                case .trash:
                    batch = Self.scanTrash()
                case .deviceBackups:
                    batch = Self.scanDeviceBackups()
                case .screenshots:
                    guard let screenshots else { continue }
                    batch = Self.scanScreenshots(in: screenshots.folders, days: screenshots.days)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.scanToken == token else { return }
                    self.items.append(contentsOf: batch)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanToken == token else { return }
                self.scanCancellation = nil
                self.scanningCategory = nil
                self.phase = .results
            }
        }
    }

    // MARK: - Clean

    /// Each batch shares one app inventory across its serial removal checks.
    private static func cachedAppLookup(_ load: @escaping () -> Set<String>) -> () -> Set<String> {
        var cached: Set<String>?
        return {
            if let cached { return cached }
            let apps = load()
            cached = apps
            return apps
        }
    }

    private static func removalCheck(for items: [Item]) -> (Item) -> Bool {
        let needsPluginIDs = items.contains { [.leftovers, .loginItems, .caches, .logs].contains($0.category) }
        let audioPluginIDs = needsPluginIDs ? installedAudioPluginBundleIDs() : []
        let installedApps = cachedAppLookup(installedBundleIDs)
        return { mayRemove($0, installedApps: installedApps, audioPluginIDs: audioPluginIDs) }
    }

    /// `escalate: false` leaves whatever the Trash move refused in place
    /// instead of handing it to Finder, which is an administrator password
    /// prompt. No default: each caller says whether someone is there to answer.
    func cleanSelected(escalate: Bool) {
        let chosen = items.filter(\.include)
        guard !chosen.isEmpty else { return }
        let token = scanToken
        phase = .cleaning

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Every selection starts as a failure. Credit a row only once the
            // relevant operation has succeeded, including zero-byte entries.
            var remaining = chosen.count
            var bytes: Int64 = 0
            func credit(_ item: Item) {
                remaining -= 1
                bytes += item.size
            }

            // An explicit empty must precede every move. It can block for
            // consent, so build the ownership inventory only after it returns.
            for item in chosen where item.category == .trash {
                if Self.emptyTrash() { credit(item) }
            }
            let eligible = Self.removalCheck(for: chosen)
            var refused: [Item] = []
            for item in chosen where item.category != .trash && eligible(item) {
                do {
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                    credit(item)
                } catch {
                    // A job could reacquire its owner during Finder's prompt.
                    if escalate && item.category != .loginItems { refused.append(item) }
                }
            }

            let requested = refused.filter(eligible)
            if !requested.isEmpty && AppleScriptRunner.consentToAutomate(bundleID: "com.apple.finder") {
                let verified = requested.filter(Self.removalCheck(for: requested))
                if !verified.isEmpty { Self.trashViaFinder(verified.map(\.url)) }
                for item in verified where UninstallerSupport.isConfirmedAbsent(at: item.url) {
                    credit(item)
                }
            }
            let result = Phase.done(freed: bytes, failed: remaining)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanToken == token, self.phase == .cleaning else { return }
                self.items = []
                self.phase = result
            }
        }
    }

    /// Exact match guard against ever removing a critical root, even if a
    /// scanner bug produced one. Items are already scoped by construction;
    /// this is the last line of defense.
    private static func mayRemove(_ item: Item, installedApps: () -> Set<String>,
                                  audioPluginIDs: Set<String>) -> Bool {
        let url = item.url
        let path = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        let critical: Set<String> = [
            "/", "/Applications", "/Library", "/System", "/Users", "/usr",
            "/bin", "/sbin", "/etc", "/var", "/private", "/opt",
            home, home + "/Library", home + "/Documents", home + "/Desktop",
            home + "/Downloads", home + "/Pictures", home + "/Music", home + "/Movies",
        ]
        guard !critical.contains(path),
              !url.lastPathComponent.lowercased().hasSuffix(".localized"),
              let expectedIdentity = item.fileIdentity,
              UninstallerSupport.fileIdentity(at: url) == expectedIdentity,
              !UninstallerSupport.isSymbolicLink(url),
              url.resolvingSymlinksInPath().standardizedFileURL.path == path else { return false }
        guard url.pathComponents.count >= 4 else { return false }
        let directory = url.deletingLastPathComponent()
        let entry = url.lastPathComponent
        let cache = item.category == .caches || (item.category == .leftovers && directory.lastPathComponent == "Caches")
        if cache && CleanerPolicy.isExcludedCacheEntry(entry, audioPluginIDs: audioPluginIDs) { return false }

        switch item.category {
        case .developer:
            // Manual selection can opt into a folder that was offered unchecked.
            return !item.recommended || path != home + CleanerPolicy.derivedDataPath || !isXcodeRunning()
        case .caches, .logs:
            guard item.recommended, !audioPluginIDs.isEmpty,
                  let id = leftoverOwner(entry: entry, url: url, usesContainerMetadata: false),
                  !CleanerSupport.isProtectedBundleID(id) else { return true }
            let pluginClaim = CleanerSupport.isOwned(candidate: id, byInstalled: audioPluginIDs)
                || CleanerSupport.sharesVendorNamespace(candidate: id, withInstalled: audioPluginIDs)
            return !pluginClaim || hasLivingOwner(id, installed: installedApps())
        case .leftovers:
            let apps = installedApps()
            let owners = usesAppOwnersForLeftovers(in: directory) ? apps : apps.union(audioPluginIDs)
            return isDirectLeftoverRootChild(url)
                && CleanerSupport.isAttributableBundleID(item.detail)
                && !CleanerSupport.isProtectedBundleID(item.detail)
                && !hasLivingLeftoverOwner(item.detail, at: url, installed: owners)
        case .loginItems:
            let owners = installedApps().union(audioPluginIDs)
            return orphanedLaunchPlistDetail(at: url, installed: owners) == item.detail
        case .screenshots:
            return isScreenshotFolderChild(url) && isScreenCapture(url)
        case .deviceBackups, .trash:
            return true
        }
    }

    private static func trashViaFinder(_ urls: [URL]) {
        let targets = urls
            .map { "set end of targets to POSIX file \(AppleScriptRunner.literal($0.path))" }
            .joined(separator: "\n")
        let source = """
        set targets to {}
        \(targets)
        tell application "Finder" to delete targets
        """
        _ = AppleScriptRunner.run(source)
    }

    /// Emptying the Trash is the one permanent action here, clearly labeled
    /// in the interface. Finder owns it, exactly like the menu command.
    private static func emptyTrash() -> Bool {
        guard AppleScriptRunner.consentToAutomate(bundleID: "com.apple.finder") else { return false }
        return AppleScriptRunner.run("tell application \"Finder\" to empty trash").ok
    }

    // MARK: - Installed apps oracle

    /// Every bundle identifier that must be treated as
    /// alive: apps found in the application folders (three levels deep,
    /// covering subfolders and suites), everything currently running, and
    /// login item helpers nested inside those apps.
    private static func installedBundleIDs() -> Set<String> {
        var identifiers = Set<String>()
        func record(_ url: URL) {
            if let id = Bundle(url: url)?.bundleIdentifier { identifiers.insert(id.lowercased()) }
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        var pending = roots.reversed().map { (URL(fileURLWithPath: $0), 3) }
        while let (directory, depth) = pending.popLast() {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            else { continue }
            for entry in entries {
                guard let attributes = try? entry.resourceValues(forKeys: keys),
                      attributes.isDirectory == true, attributes.isSymbolicLink != true else { continue }
                if entry.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
                    record(entry)
                    pending.append((entry.appendingPathComponent("Contents/Library/LoginItems"), 1))
                } else if depth > 1 {
                    pending.append((entry, depth - 1))
                }
            }
        }
        for process in NSWorkspace.shared.runningApplications {
            if let id = process.bundleIdentifier { identifiers.insert(id.lowercased()) }
            if let bundle = process.bundleURL { record(bundle) }
        }
        return identifiers
    }

    /// Audio plugins are not apps, yet they keep preferences, support data
    /// and licenses under their own identifiers. An installed plugin is a
    /// living owner like an app; without it, a plugin's license reads as the
    /// leftover of an uninstalled app.
    private static func installedAudioPluginBundleIDs() -> Set<String> {
        let formats: Set<String> = ["component", "vst", "vst3", "clap", "aaxplugin"]
        let locations = ["/Audio/Plug-Ins", "/Application Support/Avid/Audio/Plug-Ins"]
        var plugins = Set<String>()
        for library in [NSHomeDirectory() + "/Library", systemLibrary] {
            for location in locations {
                let root = URL(fileURLWithPath: library + location, isDirectory: true)
                guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
                for case let file as URL in files where formats.contains(file.pathExtension.lowercased()) {
                    if let bundle = Bundle(url: file)?.bundleIdentifier { plugins.insert(bundle.lowercased()) }
                }
            }
        }
        return plugins
    }

    /// The final say on whether a candidate identifier has a living owner:
    /// the collected set (family match), the vendor namespace rule (suites
    /// and updaters share a namespace with sibling identifiers), and Launch
    /// Services, which knows apps registered anywhere on disk.
    private static func hasLivingOwner(_ candidate: String, installed: Set<String>) -> Bool {
        if CleanerSupport.isOwned(candidate: candidate, byInstalled: installed) { return true }
        if CleanerSupport.sharesVendorNamespace(candidate: candidate, withInstalled: installed) { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate) != nil
    }

    private static func hasLivingLeftoverOwner(_ owner: String, at url: URL, installed: Set<String>) -> Bool {
        if hasLivingOwner(owner, installed: installed) { return true }

        // Reversed domains are evidence only for top-level support folders.
        func isSupportChild(in library: String) -> Bool {
            let root = URL(fileURLWithPath: library + "/Application Support", isDirectory: true)
            return CleanerSupport.isDirectChild(url, of: root)
        }
        guard isSupportChild(in: NSHomeDirectory() + "/Library") || isSupportChild(in: systemLibrary),
              CleanerSupport.isOwnedSupportDomain(url.lastPathComponent, byInstalled: installed) else {
            return false
        }
        // Only a confirmed non-directory can be released for cleanup.
        let attributes = try? url.resourceValues(forKeys: [.isDirectoryKey])
        return attributes?.isDirectory ?? true
    }

    // MARK: - Category scanners

    private static let systemLibrary = "/Library"

    /// Library locations where uninstalled apps leave data behind. Only direct
    /// children are eligible. A selected app's Uninstaller can prove deeper
    /// ownership; the general Cleaner cannot safely infer it.
    private static let leftoverRoots: [(path: String, usesContainerMetadata: Bool)] = [
        ("Application Support", false),
        ("Caches", false),
        ("Preferences", false),
        ("Preferences/ByHost", false),
        ("Saved Application State", false),
        ("HTTPStorages", false),
        ("WebKit", false),
        ("Logs", false),
        ("Containers", true),
        ("Cookies", false),
        ("PreferencePanes", false),
        ("Internet Plug-Ins", false),
        ("Services", false),
        ("QuickLook", false),
        ("Spotlight", false),
        ("Input Methods", false),
        ("Screen Savers", false),
        ("ColorPickers", false),
        ("Widgets", false),
        ("Address Book Plug-Ins", false),
        ("Contextual Menu Items", false),
        ("Safari/Extensions", false),
        ("Automator", false),
        ("CoreImage", false),
        ("Dictionaries", false),
        ("Components", false),
        ("Audio/Plug-Ins", false),
    ]

    private static func isDirectLeftoverRootChild(_ url: URL) -> Bool {
        [NSHomeDirectory() + "/Library", systemLibrary].contains { library in
            leftoverRoots.contains { root in
                CleanerSupport.isDirectChild(
                    url,
                    of: URL(fileURLWithPath: library + "/" + root.path, isDirectory: true)
                )
            }
        }
    }

    /// Plugin caches have a separate exclusion. The user log scanner recommends
    /// eligible unclaimed entries, so only apps can establish ownership there.
    private static func usesAppOwnersForLeftovers(in directory: URL) -> Bool {
        if directory.lastPathComponent == "Caches" { return true }
        guard directory.lastPathComponent == "Logs" else { return false }
        let userLibrary = URL(fileURLWithPath: NSHomeDirectory() + "/Library", isDirectory: true)
        return CleanerSupport.isDirectChild(directory, of: userLibrary)
    }

    private static func scanLeftovers(installedApps: Set<String>, audioPluginIDs: Set<String>) -> [Item] {
        let fm = FileManager.default
        let libraries = [NSHomeDirectory() + "/Library", systemLibrary]
        let installed = installedApps.union(audioPluginIDs)
        var found: [Item] = []
        for library in libraries {
            for root in leftoverRoots {
                let dir = URL(fileURLWithPath: library + "/" + root.path, isDirectory: true)
                let owners = usesAppOwnersForLeftovers(in: dir) ? installedApps : installed
                appendLeftovers(in: dir,
                                usesContainerMetadata: root.usesContainerMetadata,
                                installed: owners,
                                audioPluginIDs: audioPluginIDs,
                                fm: fm,
                                into: &found)
            }
        }
        return sorted(found)
    }

    private static func appendLeftovers(in root: URL,
                                        usesContainerMetadata: Bool,
                                        installed: Set<String>,
                                        audioPluginIDs: Set<String>,
                                        fm: FileManager,
                                        into found: inout [Item]) {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey]
        guard let entries = try? fm.contentsOfDirectory(at: root,
                                                        includingPropertiesForKeys: Array(keys),
                                                        options: []) else { return }
        let cache = root.lastPathComponent == "Caches"
        for url in entries {
            let name = url.lastPathComponent
            guard !name.hasPrefix("."),
                  !(cache && CleanerPolicy.isExcludedCacheEntry(name, audioPluginIDs: audioPluginIDs)),
                  (try? url.resourceValues(forKeys: keys))?.isSymbolicLink != true,
                  let owner = leftoverOwner(entry: name, url: url, usesContainerMetadata: usesContainerMetadata),
                  !CleanerSupport.isProtectedBundleID(owner),
                  !hasLivingLeftoverOwner(owner, at: url, installed: installed) else { continue }
            found.append(Item(url: url, category: .leftovers, size: directorySize(of: url, fm: fm),
                              detail: owner, recommended: CleanerPolicy.precheckLeftovers))
        }
    }

    private static func leftoverOwner(entry: String,
                                      url: URL,
                                      usesContainerMetadata: Bool) -> String? {
        // Finder uses this suffix for display names, not application ownership.
        guard !entry.lowercased().hasSuffix(".localized") else { return nil }
        if usesContainerMetadata, let owner = containerOwner(at: url) {
            return owner
        }
        guard !CleanerSupport.hasSharedContainerWrapper(entry) else { return nil }
        return CleanerSupport.bundleIDCandidate(fromEntryName: entry)
    }

    /// The owning bundle identifier of a container folder, from the metadata
    /// the container manager writes inside it.
    private static func containerOwner(at url: URL) -> String? {
        let metadata = url.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        guard let dict = NSDictionary(contentsOf: metadata),
              let owner = dict["MCMMetadataIdentifier"] as? String,
              !CleanerSupport.hasSharedContainerWrapper(owner) else { return nil }
        return CleanerSupport.bundleIDCandidate(fromEntryName: owner)
    }

    /// Launch agents and daemons whose every referenced executable is gone
    /// and whose label has no living owner: the classic ghost that keeps a
    /// deleted app listed under Login Items and Extensions.
    private static func scanOrphanedLaunchPlists(installed: Set<String>) -> [Item] {
        let fm = FileManager.default
        let locations = [NSHomeDirectory() + "/Library/LaunchAgents",
                         systemLibrary + "/LaunchAgents", systemLibrary + "/LaunchDaemons"]
        let items = locations.flatMap { directory -> [Item] in
            guard let files = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
            let folder = URL(fileURLWithPath: directory)
            return files.compactMap { name in
                guard name.hasSuffix(".plist") else { return nil }
                let file = folder.appendingPathComponent(name)
                guard !UninstallerSupport.isSymbolicLink(file),
                      let label = orphanedLaunchPlistDetail(at: file, installed: installed) else { return nil }
                return Item(url: file, category: .loginItems, size: directorySize(of: file, fm: fm),
                            detail: label, recommended: CleanerPolicy.precheckLoginItems)
            }
        }
        return sorted(items)
    }

    /// Reads the current plist so a selected job must still qualify at cleanup.
    private static func orphanedLaunchPlistDetail(at url: URL, installed: Set<String>) -> String? {
        guard let plist = NSDictionary(contentsOf: url) as? [String: Any] else { return nil }
        let label = plist["Label"] as? String
        let executables = CleanerSupport.executablePaths(inLaunchPlist: plist)
        guard CleanerSupport.launchPlistIsRemovableOrphan(
            label: label,
            executables: executables,
            executableIsConfirmedAbsent: { path in
                UninstallerSupport.isConfirmedAbsent(at: URL(fileURLWithPath: path, isDirectory: false))
            }
        ) else { return nil }
        if let label, hasLivingOwner(label, installed: installed) { return nil }
        return label ?? url.lastPathComponent
    }

    private static func scanCaches(excluding claimed: Set<String>, audioPluginIDs: Set<String>) -> [Item] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches")
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        return sorted(names.compactMap { name in
            guard !name.hasPrefix("."), !CleanerPolicy.isExcludedCacheEntry(name, audioPluginIDs: audioPluginIDs)
            else { return nil }
            let file = root.appendingPathComponent(name)
            guard !claimed.contains(file.standardizedFileURL.path) else { return nil }
            let bytes = directorySize(of: file, fm: fm)
            guard bytes > 0 else { return nil }
            return Item(url: file, category: .caches, size: bytes, detail: name,
                        recommended: CleanerPolicy.precheckCacheEntry(name, audioPluginIDs: audioPluginIDs))
        })
    }

    private static func scanLogs(excluding claimed: Set<String>) -> [Item] {
        let fm = FileManager.default
        let root = NSHomeDirectory() + "/Library/Logs"
        let reports = "DiagnosticReports"
        let entries = (try? fm.contentsOfDirectory(atPath: root)) ?? []
        // DiagnosticReports is always probed separately, even when listing
        // the parent directory failed. Keep it last among same-sized rows.
        let names = entries.filter { $0 != reports && !$0.hasPrefix(".") && !CleanerPolicy.isExcludedCacheEntry($0) }
        return sorted((names + [reports]).compactMap { name in
            let file = URL(fileURLWithPath: root + "/" + name)
            guard name == reports || !claimed.contains(file.standardizedFileURL.path) else { return nil }
            let bytes = directorySize(of: file, fm: fm)
            guard bytes > 0 else { return nil }
            return Item(url: file, category: .logs, size: bytes, detail: name, recommended: CleanerPolicy.precheckLogs)
        })
    }

    private static func isXcodeRunning() -> Bool {
        NSWorkspace.shared.runningApplications
            .contains { $0.bundleIdentifier == "com.apple.dt.Xcode" }
    }

    private static func scanDeveloperJunk() -> [Item] {
        let fm = FileManager.default
        var found: [Item] = []
        let xcodeRunning = isXcodeRunning()
        for path in CleanerPolicy.developerJunkPaths {
            let url = URL(fileURLWithPath: NSHomeDirectory() + path)
            guard fm.fileExists(atPath: url.path) else { continue }
            let size = directorySize(of: url, fm: fm)
            guard size > 0 else { continue }
            found.append(Item(url: url, category: .developer, size: size,
                              detail: url.lastPathComponent,
                              recommended: CleanerPolicy.precheckDeveloperPath(path, xcodeRunning: xcodeRunning)))
        }
        return sorted(found)
    }

    /// Old iPhone and iPad backups under MobileSync: with caches, the other
    /// classic tenant of the storage macOS files under "Other". They are the
    /// user's safety net, so every find starts unchecked and names the
    /// device and the backup date. Without Full Disk Access the folder is
    /// unreadable and nothing is offered.
    private static func scanDeviceBackups() -> [Item] {
        let fm = FileManager.default
        let directory = NSHomeDirectory() + "/Library/Application Support/MobileSync/Backup"
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        func description(_ backup: URL, fallback: String) -> String {
            let info = NSDictionary(contentsOf: backup.appendingPathComponent("Info.plist"))
            var parts = [String]()
            if let name = info?["Device Name"] as? String { parts.append(name) }
            if let date = info?["Last Backup Date"] as? Date {
                parts.append(DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none))
            }
            let label = parts.joined(separator: ", ")
            return label.isEmpty ? fallback : label
        }
        let root = URL(fileURLWithPath: directory)
        return sorted(entries.compactMap { entry in
            guard !entry.hasPrefix(".") else { return nil }
            let backup = root.appendingPathComponent(entry)
            var folder: ObjCBool = false
            guard fm.fileExists(atPath: backup.path, isDirectory: &folder), folder.boolValue else { return nil }
            let bytes = directorySize(of: backup, fm: fm)
            guard bytes > 0 else { return nil }
            return Item(url: backup, category: .deviceBackups, size: bytes,
                        detail: description(backup, fallback: entry), recommended: CleanerPolicy.precheckDeviceBackups)
        })
    }

    /// The folders and age of the forgotten screenshot search, or nil when
    /// the user turned it off.
    private static func screenshotSearch() -> (folders: [URL], days: Int)? {
        let days = CleanerPolicy.sanitizedScreenshotAgeDays(
            UserDefaults.standard.integer(forKey: DefaultsKey.cleanerScreenshotAgeDays))
        guard days > 0 else { return nil }
        return (screenshotFolders(), days)
    }

    /// Where macOS saves screenshots and, when its screenshot tool is
    /// installed, where this app saves its own.
    private static func screenshotFolders() -> [URL] {
        let home = NSHomeDirectory()
        let location = CFPreferencesCopyAppValue("location" as CFString,
                                                 "com.apple.screencapture" as CFString) as? String
        var paths = [CleanerSupport.screenshotFolder(location: location, home: home)]
        if AppFeature.screenshot.isAvailable {
            let stored = UserDefaults.standard.string(forKey: DefaultsKey.screenshotSaveFolder) ?? ""
            paths.append(stored.isEmpty ? home + "/Desktop" : (stored as NSString).expandingTildeInPath)
        }
        var seen = Set<String>()
        return paths
            // The real path: the removal guard refuses anything reached
            // through a symbolic link.
            .map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL }
            .filter { seen.insert($0.path).inserted }
    }

    private static func isScreenshotFolderChild(_ url: URL) -> Bool {
        screenshotFolders().contains { CleanerSupport.isDirectChild(url, of: $0) }
    }

    /// Screenshots nobody touched for `days`: only the top level of the
    /// screenshot folders, only files macOS itself marked as captures, and
    /// only under the dated name they were saved with. Moving or renaming
    /// one is a decision about it, so it never shows up again. Without
    /// access to a folder nothing from it is offered.
    private static func scanScreenshots(in folders: [URL], days: Int) -> [Item] {
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey,
                                         .isSymbolicLinkKey, .isRegularFileKey]
        let now = Date()
        func inspect(_ file: URL) -> Item? {
            guard let attributes = try? file.resourceValues(forKeys: keys),
                  attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  let date = attributes.creationDate, isScreenCapture(file),
                  CleanerSupport.screenshotKeepsDefaultName(file.lastPathComponent, created: date) else { return nil }

            let opened = extendedAttribute(CleanerSupport.lastUsedDateAttribute, of: file)
                .flatMap(CleanerSupport.lastUsedDate(fromAttribute:))
            guard CleanerSupport.isForgottenScreenshot(created: date, modified: attributes.contentModificationDate,
                                                       lastUsed: opened, now: now, days: days) else { return nil }
            let size = fileSize(file)
            guard size > 0 else { return nil }
            return Item(url: file, category: .screenshots, size: size,
                        detail: DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .none),
                        recommended: CleanerPolicy.precheckScreenshots)
        }

        let fields = Array(keys)
        var captures: [Item] = []
        for directory in folders {
            let children = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: fields, options: [.skipsHiddenFiles])
            if let children { captures.append(contentsOf: children.compactMap(inspect)) }
        }
        return sorted(captures)
    }

    private static func isScreenCapture(_ url: URL) -> Bool {
        extendedAttribute(CleanerSupport.screenCaptureAttribute, of: url)
            .map(CleanerSupport.isScreenCaptureFlag) ?? false
    }

    private static func extendedAttribute(_ name: String, of url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length > 0, length <= 4096 else { return nil }
            var data = Data(count: length)
            let read = data.withUnsafeMutableBytes {
                getxattr(path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
            }
            return read == length ? data : nil
        }
    }

    private static func scanTrash() -> [Item] {
        let fm = FileManager.default
        let directory = URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var bytes: Int64 = 0
        for name in names where !name.hasPrefix(".") {
            bytes += directorySize(of: directory.appendingPathComponent(name), fm: fm)
        }
        if bytes <= 0 { return [] }
        return [Item(url: directory, category: .trash, size: bytes, detail: "", recommended: false)]
    }

    // MARK: - Helpers

    private static func sorted(_ items: [Item]) -> [Item] {
        items.sorted { $0.size > $1.size }
    }

    private static func directorySize(of url: URL, fm: FileManager) -> Int64 {
        if UninstallerSupport.isSymbolicLink(url) { return 0 }
        var directory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &directory) else { return 0 }
        guard directory.boolValue else { return fileSize(url) }
        let fields: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let files = fm.enumerator(at: url, includingPropertiesForKeys: fields, options: [], errorHandler: nil) else {
            return 0
        }
        return files.reduce(Int64.zero) { size, child in
            guard let file = child as? URL, !UninstallerSupport.isSymbolicLink(file) else { return size }
            return size + fileSize(file)
        }
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
        return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
    }
}
