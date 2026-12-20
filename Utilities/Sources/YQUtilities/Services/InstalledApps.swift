// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20. Index the first app per identity before sorting duplicate display names.

import AppKit
import CoreServices
import Darwin

/// Small lookups for resolving a bundle identifier to a human name and icon,
/// and for listing apps the user might pick. Shared by the auto-quit exception
/// list and the uninstaller.
enum InstalledApps {
    struct InstalledApp: Identifiable, Equatable {
        let id: String
        let name: String
        let bundleID: String?
        let url: URL
        let isSystem: Bool
        /// The other names macOS knows this app by. Filled in only where a
        /// search wants them; every other picker leaves them empty rather than
        /// paying Spotlight for a list nobody is going to type into.
        var alternateNames: [String] = []
        /// What the running process answers to when the row was built from a
        /// process rather than a bundle on disk, so the picker stores exactly
        /// what the taps will compare against.
        var explicitIdentity: String? = nil
        /// Disk space the bundle takes and when Spotlight last saw it opened.
        /// Filled in later by `usage(of:)` for the lists that show them.
        var usage: Usage? = nil

        var identity: String? {
            explicitIdentity ?? bundleID
        }

        var icon: NSImage {
            NSWorkspace.shared.icon(forFile: url.path)
        }
    }

    struct Usage: Equatable {
        /// Nil after a completed attempt whose full size could not be read.
        let size: Int64?
        let lastUsed: Date?
    }

    /// Nil means cancellation. An unreadable bundle still has a finished
    /// result, including whatever last-used date Spotlight could provide.
    static func usage(of url: URL, cancel: CleanerSupport.ScanCancellation,
                      lastUsedDate: (URL) -> Date? = spotlightLastUsed,
                      visited: (() -> Void)? = nil) -> Usage? {
        guard !cancel.isCancelled else { return nil }
        let size = allocatedSize(of: url, cancel: cancel, visited: visited)
        guard !cancel.isCancelled else { return nil }
        return Usage(size: size, lastUsed: lastUsedDate(url))
    }

    /// A missing bundle finishes with an unavailable size. Only cancellation
    /// stops the remaining apps from being measured.
    static func measureUsage(of apps: [InstalledApp], cancel: CleanerSupport.ScanCancellation,
                             publish: ([String: Usage]) -> Void) {
        var batch: [String: Usage] = [:]
        for app in apps {
            guard let result = usage(of: app.url, cancel: cancel) else { return }
            batch[app.id] = result
            if batch.count == 8 {
                publish(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !batch.isEmpty { publish(batch) }
    }

    private static func spotlightLastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreate(nil, url.path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    private static func allocatedSize(of url: URL, cancel: CleanerSupport.ScanCancellation,
                                      visited: (() -> Void)?) -> Int64? {
        func attributes(_ url: URL) -> stat? {
            var entry = stat()
            return lstat(url.path, &entry) == 0 ? entry : nil
        }
        guard let root = attributes(url), root.st_mode & S_IFMT == S_IFDIR else { return nil }

        var complete = true
        guard let entries = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [],
                                                           options: [], errorHandler: { _, _ in
            complete = false
            return false
        }) else { return nil }

        // Count disk blocks, including the bundle directory. Only regular
        // files can share storage via hard links. Never follow a symlink.
        var blocks = root.st_blocks
        var counted = Set<UninstallerSupport.FileIdentity>()
        for case let file as URL in entries {
            guard !cancel.isCancelled, let entry = attributes(file) else { return nil }
            switch entry.st_mode & S_IFMT {
            case S_IFLNK:
                continue
            case S_IFREG where entry.st_nlink > 1:
                let key = UninstallerSupport.FileIdentity(device: UInt64(bitPattern: Int64(entry.st_dev)),
                                                            inode: UInt64(entry.st_ino))
                guard counted.insert(key).inserted else { continue }
            default:
                break
            }
            blocks += entry.st_blocks
            visited?()
        }
        return complete ? blocks * Int64(S_BLKSIZE) : nil
    }

    static func url(for bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    /// A list entry can also be the path of a program that is not packaged as
    /// an app, which has no bundle identifier to be named by (issue #1009).
    private static func fileURL(forIdentity identity: String) -> URL? {
        guard MouseAppExceptionSupport.isExecutablePathIdentity(identity) else {
            return url(for: identity)
        }
        return URL(fileURLWithPath: identity)
    }

    /// Where a path identity's file sits, spelled from home. Every bundled
    /// Java runtime is displayed as "java" (issue #1009), so the directory is
    /// what tells two of them apart in a list. A bundle identifier names its
    /// app on its own and carries no location.
    static func location(for identity: String) -> String? {
        guard MouseAppExceptionSupport.isExecutablePathIdentity(identity) else { return nil }
        return ((identity as NSString).deletingLastPathComponent as NSString)
            .abbreviatingWithTildeInPath
    }

    /// The file manager spells a bundle's name with its ".app" while the
    /// Finder is set to show every extension. The lists of apps read it
    /// without, as the application walk does.
    static func displayName(fromFinderName finderName: String) -> String {
        var name = finderName
        if name.hasSuffix(".app") { name.removeLast(4) }
        return name
    }

    /// `finderName` is the file manager's name for a path. Only a test passes it.
    static func name(
        for bundleID: String,
        finderName: (String) -> String = { FileManager.default.displayName(atPath: $0) }
    ) -> String {
        guard let url = fileURL(forIdentity: bundleID) else { return bundleID }
        return displayName(fromFinderName: finderName(url.path))
    }

    static func icon(for bundleID: String) -> NSImage {
        if let url = fileURL(forIdentity: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    /// Apps that belong to the system wherever their bundle really sits. An
    /// app inside these is never offered for uninstalling, and only shows up
    /// in the pickers that ask for system apps too.
    private static let systemPathPrefixes = ["/System/", "/Library/Apple/"]

    /// Apps the user knows well but that no application folder holds. The file
    /// manager cannot reach them by walking, so they are resolved by identity
    /// instead of by a hardcoded path.
    private static let systemBundleIDsOutsideFolders = ["com.apple.finder"]

    static func isSystemApplication(at url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return systemPathPrefixes.contains { path.hasPrefix($0) }
    }

    /// Whether `url` sits somewhere under one of the folders installed apps
    /// live in - /Applications or ~/Applications - at any depth, not just
    /// directly inside them. Matches `installedApplications`'s own walk of
    /// these same two roots, which recurses into subfolders (an installer
    /// that drops its app inside a vendor subfolder, such as
    /// /Applications/Vendor/App.app, is exactly what that walk already
    /// treats as installed) - this used to require the app sit directly in
    /// one of the roots, which meant a bundle `installedApplications` would
    /// list could still be refused here.
    static func isInApplicationsFolder(_ url: URL) -> Bool {
        let containingDirectory = url.deletingLastPathComponent()
            .resolvingSymlinksInPath().standardizedFileURL.path
        let roots = [
            URL(fileURLWithPath: "/Applications").standardizedFileURL.path,
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications")
                .standardizedFileURL.path,
        ]
        return roots.contains { containingDirectory == $0 || containingDirectory.hasPrefix($0 + "/") }
    }

    /// The apps an app ships for people to open, in its own
    /// Contents/Applications folder, where Xcode keeps Instruments, FileMerge
    /// and its other tools, and in Contents/Developer/Applications, where it
    /// keeps Simulator. Helpers anywhere else in a bundle, such as login
    /// items or a browser's renderer apps, are not apps a person opens.
    static func bundledApplications(in appURL: URL, fileManager fm: FileManager = .default) -> [URL] {
        ["Contents/Applications", "Contents/Developer/Applications"].flatMap { relativePath -> [URL] in
            let folder = appURL.appendingPathComponent(relativePath, isDirectory: true)
            guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
            return names.filter { $0.lowercased().hasSuffix(".app") }.sorted()
                .map { folder.appendingPathComponent($0, isDirectory: true) }
        }
    }

    /// CoreServices keeps user-facing tools such as Keychain Access in its
    /// Applications folder. Walking the parent would also expose system helpers.
    static func applicationRoots(includeSystemApplications: Bool,
                                 homeDirectory: String) -> [URL] {
        var roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: homeDirectory, isDirectory: true)
                .appendingPathComponent("Applications", isDirectory: true),
        ]
        if includeSystemApplications {
            roots.append(URL(fileURLWithPath: "/System/Applications", isDirectory: true))
            roots.append(URL(fileURLWithPath: "/System/Library/CoreServices/Applications",
                             isDirectory: true))
        }
        return roots
    }

    /// `includeBundledApplications` adds the tools apps ship for people, for
    /// a search that should find them. Pickers that act on whole apps, such as
    /// the uninstaller's, leave them out. Explicit roots replace both the
    /// default folders and the separate Finder lookup.
    static func installedApplications(includeSystemApplications: Bool = false,
                                      includeBundledApplications: Bool = false,
                                      spotlightPaths: [String] = [],
                                      roots folders: [URL]? = nil) -> [InstalledApp] {
        let fm = FileManager.default
        let roots = folders ?? applicationRoots(includeSystemApplications: includeSystemApplications,
                                                homeDirectory: NSHomeDirectory())
        var accepted = Set<String>()
        var apps = [InstalledApp]()

        // Deduplicate by the destination, but keep the first URL for Finder.
        enum Origin { case folder, spotlight, other }
        @discardableResult
        func record(_ candidate: URL, from source: Origin = .other) -> Bool {
            let resolved = source == .spotlight ? candidate : candidate.resolvingSymlinksInPath()
            let key = resolved.standardizedFileURL.path
            if source == .folder && !includeSystemApplications && isSystemApplication(at: candidate) {
                return false
            }
            guard accepted.insert(key).inserted else { return false }
            apps.append(app(at: candidate, fileManager: fm))
            return true
        }

        for folder in roots where fm.fileExists(atPath: folder.path) {
            // Include hidden links such as Safari, but never walk a package.
            guard let contents = fm.enumerator(at: folder,
                                               includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                               options: .skipsPackageDescendants) else { continue }
            for case let bundle as URL in contents where bundle.pathExtension == "app" {
                record(bundle, from: .folder)
                if includeBundledApplications {
                    for tool in bundledApplications(in: bundle, fileManager: fm) {
                        record(tool, from: .folder)
                    }
                }
            }
        }
        if folders == nil && includeSystemApplications {
            for id in systemBundleIDsOutsideFolders {
                if let bundle = url(for: id) { record(bundle) }
            }
        }

        let indexed = applicationScanPaths(folderPaths: [], spotlightPaths: spotlightPaths,
                                           homeDirectory: NSHomeDirectory())
        for path in indexed where fm.fileExists(atPath: path) {
            // These paths are already resolved. Expand only new bundles.
            let bundle = URL(fileURLWithPath: path)
            guard record(bundle, from: .spotlight) else { continue }
            if includeBundledApplications {
                for tool in bundledApplications(in: bundle, fileManager: fm) { record(tool) }
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Merges the normal Applications folders with shallow Spotlight results
    /// from the user's home. Deep build products, hidden folders, nested apps
    /// and system-owned bundles are not installed apps a person should see.
    static func applicationScanPaths(folderPaths: [String],
                                     spotlightPaths: [String],
                                     homeDirectory: String) -> [String] {
        let home = URL(fileURLWithPath: homeDirectory)
            .resolvingSymlinksInPath()
            .standardizedFileURL.path
        let homePrefix = home.hasSuffix("/") ? home : home + "/"
        var indexed = Set<String>()

        func shallowHomePath(_ path: String) -> Bool {
            guard path.hasPrefix(homePrefix) else { return false }
            let parts = path.dropFirst(homePrefix.count).split(separator: "/")
            return (1...3).contains(parts.count)
                && parts.first?.lowercased() != "library"
                && parts.dropLast().allSatisfy { !$0.hasPrefix(".") }
        }

        func collect(_ paths: [String], accepting: (String) -> Bool) -> [String] {
            paths.compactMap { path in
                let bundle = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
                let key = bundle.path
                guard bundle.pathExtension.lowercased() == "app", accepting(key),
                      !isSystemApplication(at: bundle), !indexed.contains(key) else { return nil }
                for ancestor in key.split(separator: "/").dropLast() {
                    if ancestor.lowercased().hasSuffix(".app") { return nil }
                }
                indexed.insert(key)
                return key
            }
        }

        var paths = collect(folderPaths) { _ in true }
        paths += collect(spotlightPaths, accepting: shallowHomePath)
        return paths
    }

    private static func app(at url: URL, fileManager fm: FileManager) -> InstalledApp {
        let name = displayName(fromFinderName: fm.displayName(atPath: url.path))
        return InstalledApp(id: url.standardizedFileURL.path,
                            name: name,
                            bundleID: Bundle(url: url)?.bundleIdentifier,
                            url: url,
                            isSystem: isSystemApplication(at: url))
    }

    /// A program with no .app bundle (a runtime a game launcher starts, issue #865)
    /// is listed only for lists that store path identities, because a list that
    /// takes only apps would drop the pick silently and show a row that does nothing.
    static func runningApplication(activationPolicy: NSApplication.ActivationPolicy,
                                   bundleID: String?,
                                   bundleURL: URL?,
                                   executableURL: URL?,
                                   localizedName: String?,
                                   acceptsExecutables: Bool) -> InstalledApp? {
        guard activationPolicy == .regular, bundleID?.isEmpty != true else { return nil }

        let location: URL
        let key: String
        let identifier: String?
        let explicit: String?
        if let bundleID, let bundleURL, bundleURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame {
            location = bundleURL
            key = bundleURL.standardizedFileURL.path
            identifier = bundleID
            explicit = nil
        } else {
            guard acceptsExecutables, let executableURL,
                  let identity = MouseAppExceptionSupport.identity(bundleID: bundleID,
                                                                  executablePath: executableURL.path)
            else { return nil }
            let path = MouseAppExceptionSupport.isExecutablePathIdentity(identity)
            location = path ? URL(fileURLWithPath: identity) : executableURL
            identifier = path ? nil : identity
            key = identity
            explicit = identity
        }
        return InstalledApp(id: key,
                            name: localizedName ?? FileManager.default.displayName(atPath: location.path),
                            bundleID: identifier, url: location,
                            isSystem: isSystemApplication(at: location), explicitIdentity: explicit)
    }

    static func runningApplication(_ app: NSRunningApplication,
                                   acceptsExecutables: Bool) -> InstalledApp? {
        runningApplication(activationPolicy: app.activationPolicy,
                           bundleID: app.bundleIdentifier,
                           bundleURL: app.bundleURL,
                           executableURL: app.executableURL,
                           localizedName: app.localizedName,
                           acceptsExecutables: acceptsExecutables)
    }

    static func deduplicatedAndFiltered(_ apps: [InstalledApp],
                                        excluding excludedIdentities: Set<String>) -> [InstalledApp] {
        var first: [String: InstalledApp] = [:]
        for app in apps {
            guard let key = app.identity, !excludedIdentities.contains(key), first[key] == nil else { continue }
            first[key] = app
        }
        return first.sorted { left, right in
            switch left.value.name.localizedCaseInsensitiveCompare(right.value.name) {
            case .orderedSame: return left.key < right.key
            case .orderedAscending: return true
            case .orderedDescending: return false
            }
        }.map(\.value)
    }

    static func installedBundleApplications(excluding excludedBundleIDs: Set<String>,
                                            includeRunningApplications: Bool = false,
                                            acceptsExecutables: Bool = false) -> [InstalledApp] {
        var apps = installedApplications(includeSystemApplications: true)
        if includeRunningApplications {
            apps += NSWorkspace.shared.runningApplications.compactMap { runningApp in
                runningApplication(runningApp, acceptsExecutables: acceptsExecutables)
            }
        }

        return deduplicatedAndFiltered(apps, excluding: excludedBundleIDs)
    }
}

/// How the uninstaller's app list is ordered. Size puts the biggest first;
/// last used puts the apps opened longest ago (or never) first, so the ones
/// nobody needs are at the top. Apps still being measured always sit last.
enum AppListSort: Hashable {
    case name, size, lastUsed

    /// Ties always fall back to the name, so rows never swap places at random.
    private static func byName(_ lhs: InstalledApps.InstalledApp, _ rhs: InstalledApps.InstalledApp) -> Bool {
        lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }

    static func sorted(_ apps: [InstalledApps.InstalledApp], by order: AppListSort) -> [InstalledApps.InstalledApp] {
        guard order != .name else { return apps }
        return apps.sorted { lhs, rhs in
            if order == .size {
                let left = lhs.usage?.size ?? -1
                let right = rhs.usage?.size ?? -1
                if left != right { return left > right }
            }
            // A completed scan with no value still precedes pending work.
            if (lhs.usage == nil) != (rhs.usage == nil) { return lhs.usage != nil }
            if order == .lastUsed {
                let left = lhs.usage?.lastUsed ?? .distantPast
                let right = rhs.usage?.lastUsed ?? .distantPast
                if left != right { return left < right }
            }
            return byName(lhs, rhs)
        }
    }
}
