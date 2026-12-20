// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: separate matching evidence, scoped discovery and shared owner checks.

import Darwin
import Foundation

/// Pure ownership and leftover-matching rules for the Uninstaller. Bundle
/// identifiers never become paths by concatenation with a display name;
/// names are only compared against directory listings that already exist.
enum UninstallerSupport {
    enum Kind: Equatable {
        case support, caches, preferences, containers, logs, state, other
    }

    struct FileIdentity: Equatable, Hashable {
        let device: UInt64
        let inode: UInt64
    }

    /// An app the uninstaller has agreed to take: its verified bundle
    /// identifier, its standardized path, and the identities that later
    /// prove the bundle on disk is still the one that was selected.
    struct Selection: Equatable {
        let bundleID: String
        let url: URL
        let identity: FileIdentity
        let infoIdentity: FileIdentity

        var isCurrent: Bool {
            url == url.resolvingSymlinksInPath()
                && applicationIdentityMatches(url, appIdentity: identity, infoIdentity: infoIdentity)
                && bundleIdentifier(of: url) == bundleID
        }
    }

    /// Why the uninstaller turned an app down. A refused drop springs back,
    /// so the empty state names the rule instead of staying silent (#1582).
    enum Refusal: Error, Equatable {
        /// A web link, a document or a folder rather than an app.
        case notAnApp
        /// Part of macOS: protected by the system, with live OS state as its data.
        case systemApp
        /// Apple's apps and components other apps embed: their identifiers
        /// also name data that macOS or those apps still use.
        case sharedIdentifier
        /// Shipped inside another app, which needs it.
        case insideAnotherApp
        /// YQUtilities itself, which removes itself from Advanced settings.
        case thisApp
        /// A link to an app kept somewhere else, never its destination.
        case link
        /// No Info.plist or bundle identifier that says which app it is.
        case unidentified
        case unverifiedTrashMove
    }

    /// An app the uninstaller turned down, named the way the drop zone says it.
    struct RefusedApp: Equatable {
        let name: String
        let refusal: Refusal

        func message(_ strings: Strings) -> String {
            switch refusal {
            case .notAnApp: return strings.uninstallerRefusedNotApp
            case .systemApp: return String(format: strings.uninstallerRefusedSystemFormat, name)
            case .sharedIdentifier: return String(format: strings.uninstallerRefusedSharedFormat, name)
            case .insideAnotherApp: return String(format: strings.uninstallerRefusedNestedFormat, name)
            case .thisApp: return String(format: strings.uninstallerRefusedSelfFormat, strings.tabAdvanced)
            case .link: return String(format: strings.uninstallerRefusedLinkFormat, name)
            case .unidentified: return String(format: strings.uninstallerRefusedUnidentifiedFormat, name)
            case .unverifiedTrashMove: return strings.uninstallerTrashUnavailable
            }
        }
    }

    /// Tokens that identify one selected app. Bundle identifiers stay exact;
    /// display names are compared after stripping punctuation so "App Name"
    /// and "AppName.plist" can meet without turning the name into a path.
    struct Identity: Equatable {
        var bundleIDs: Set<String>
        var nameTokens: Set<String>
        var teamIDs: Set<String>
        var groupIDs: Set<String>
    }

    enum LeftoverMatch: Equatable {
        case none
        /// Signed group or owned bundle identifier. Starts checked.
        case exact
        /// Related by a longer name fragment or team prefix. Starts unchecked.
        case related
    }

    /// What a select-all control shows for the leftover rows: nothing chosen,
    /// everything chosen, or some of each.
    enum BulkSelection: Equatable {
        case none, some, all

        init(included: Int, total: Int) {
            if total == 0 || included == 0 {
                self = .none
            } else if included >= total {
                self = .all
            } else {
                self = .some
            }
        }

        /// The choice the next click applies: anything short of all fills in
        /// the rest, a full selection clears.
        var nextInclude: Bool { self != .all }
    }

    struct DirListing: Equatable {
        let name: String
        let children: [DirListing]
        let bundleIdentifier: String?

        init(name: String, children: [DirListing], bundleIdentifier: String? = nil) {
            self.name = name
            self.children = children
            self.bundleIdentifier = bundleIdentifier
        }
    }

    struct Hit: Equatable {
        let path: String
        let confidence: LeftoverMatch
        let bundleIdentifier: String?
    }

    struct SearchFolder: Equatable {
        let url: URL
        let kind: Kind
        /// Unmatched directories are opened this many levels to catch
        /// vendor/app nesting such as Application Support/Vendor/App.
        let extraChildDepth: Int
        let crashReporter: Bool
        let readsContainerMetadata: Bool
        /// Display names are useful but ambiguous. Sensitive and Unix-style
        /// roots only accept signed group or bundle identifiers.
        let allowsNameMatches: Bool
        /// Shared group containers require an exact group from the selected
        /// app's valid signature; its bundle identifier alone is not proof.
        let requiresSignedGroup: Bool
    }

    /// Cancellation for one leftover scan. The main thread cancels it; the
    /// scan's background work reads it between steps and stops early instead
    /// of walking every folder for a result nobody is waiting for.
    final class ScanCancellation {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    /// The symbol a finished removal shows. A tick is for a removal that took
    /// everything; anything left behind gets a warning, so a done state cannot
    /// report success over its own survivors.
    static func doneSymbol(hasLeftovers: Bool) -> String {
        hasLeftovers ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    /// Whether Full Disk Access could have changed a failed removal. Only
    /// sandboxed container data is gated by that permission; an item kept
    /// back for ownership or identity reasons would fail exactly the same
    /// with it granted, so offering the permission there misleads.
    static func failureNeedsFullDiskAccess(paths: [String]) -> Bool {
        let protected = ["/Library/Containers/", "/Library/Group Containers/",
                         "/Library/Application Scripts/"]
        return paths.contains { path in protected.contains { path.contains($0) } }
    }

    /// A bundle's Info.plist values, read from disk on every call.
    /// Bundle(url:) caches by path for the life of the process, so a
    /// different app that later sits at a path already read, such as a
    /// Trash name reused after Empty Trash, would still show the old one.
    /// This reads the same Info.plist Bundle would, wrappers included.
    static func infoDictionary(of bundleURL: URL) -> [String: Any]? {
        CFBundleCopyInfoDictionaryInDirectory(bundleURL as CFURL) as? [String: Any]
    }

    static func bundleIdentifier(of bundleURL: URL) -> String? {
        infoDictionary(of: bundleURL)?["CFBundleIdentifier"] as? String
    }

    static func verifiedBundleID(_ rawValue: String?) -> String? {
        guard let rawValue,
              CleanerSupport.looksLikeBundleID(rawValue),
              !CleanerSupport.isProtectedBundleID(rawValue) else { return nil }
        return rawValue
    }

    /// The one answer for "will the uninstaller take this app": the picker
    /// offers only what this accepts, and a drop of anything else is refused.
    static func selection(for appURL: URL) -> Selection? {
        try? evaluate(appURL).get()
    }

    /// The selection, or the rule that refused it.
    static func evaluate(_ appURL: URL) -> Result<Selection, Refusal> {
        guard appURL.isFileURL else { return .failure(.notAnApp) }
        let path = appURL.standardizedFileURL
        for parent in path.pathComponents.dropLast() where parent.lowercased().hasSuffix(".app") {
            return .failure(.insideAnotherApp)
        }
        let unreadable: Refusal = appURL.pathExtension.lowercased() == "app" ? .unidentified : .notAnApp
        guard let info = infoDictionary(of: appURL) else { return .failure(unreadable) }
        if InstalledApps.isSystemApplication(at: appURL) { return .failure(.systemApp) }
        guard let identifier = info["CFBundleIdentifier"] as? String,
              CleanerSupport.looksLikeBundleID(identifier) else { return .failure(unreadable) }
        if CleanerSupport.isProtectedBundleID(identifier) {
            return .failure(isOwnBundleID(identifier) ? .thisApp : .sharedIdentifier)
        }
        return verifyLocation(of: appURL, path: path, identifier: identifier, unreadable: unreadable)
    }

    // Only bind the selection to disk after the app and identifier checks have succeeded.
    private static func verifyLocation(of source: URL, path: URL, identifier: String,
                                       unreadable: Refusal) -> Result<Selection, Refusal> {
        if path.resolvingSymlinksInPath() != path { return .failure(.link) }
        if path == Bundle.main.bundleURL.standardizedFileURL { return .failure(.thisApp) }
        if isSymbolicLink(source) { return .failure(.link) }
        guard let bundle = fileIdentity(at: path) else { return .failure(unreadable) }
        let plist = infoPlistURL(in: path)
        guard let metadata = fileIdentity(at: plist), removalPathIsSafe(plist, within: path) else {
            return .failure(.unidentified)
        }
        return .success(.init(bundleID: identifier, url: path, identity: bundle, infoIdentity: metadata))
    }

    /// The Info.plist that holds the identifier a selection verified. A Mac
    /// app keeps it in Contents. An iPhone or iPad app installed on a Mac
    /// with Apple silicon is a wrapper instead: the real bundle sits in its
    /// Wrapper folder with the Info.plist at the top, and Bundle reads it
    /// through the WrappedBundle link even when a Contents folder exists too.
    static func infoPlistURL(in appURL: URL) -> URL {
        guard let wrapped = wrappedBundleURL(in: appURL) else {
            return appURL.appendingPathComponent("Contents/Info.plist")
        }
        let contents = wrapped.appendingPathComponent("Contents", isDirectory: true)
        return fileIdentity(at: contents) == nil
            ? wrapped.appendingPathComponent("Info.plist")
            : contents.appendingPathComponent("Info.plist")
    }

    /// The bundle a wrapper's WrappedBundle link names. Bundle follows only a
    /// relative link to an app inside the Wrapper folder, and only with a
    /// lowercase .app, so nothing else counts as a wrapper here either.
    static func wrappedBundleURL(in appURL: URL) -> URL? {
        let link = appURL.appendingPathComponent("WrappedBundle")
        guard isSymbolicLink(link),
              let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path),
              target.first != "/", target.last != "/" else { return nil }

        // Check the normalized destination, allowing subfolders but never a
        // sibling whose name merely starts with Wrapper.
        let bundle = appURL.appendingPathComponent(target, isDirectory: true).standardizedFileURL
        guard bundle.pathExtension == "app" else { return nil }
        let wrapper = appURL.appendingPathComponent("Wrapper", isDirectory: true)
        return isNestedBundle(bundle, in: wrapper) ? bundle : nil
    }

    /// Whether the app at url is still the one a selection verified: the same
    /// bundle and the same Info.plist, found the way the selection found it,
    /// so a wrapper stays selected once its scan ends.
    static func applicationIdentityMatches(
        _ url: URL,
        appIdentity: FileIdentity?,
        infoIdentity: FileIdentity?
    ) -> Bool {
        guard let appIdentity, let infoIdentity,
              fileIdentity(at: url) == appIdentity else { return false }
        let infoURL = infoPlistURL(in: url)
        return fileIdentity(at: infoURL) == infoIdentity
            && removalPathIsSafe(infoURL, within: url)
    }

    /// The name the uninstaller shows for an app, without its extension.
    static func appName(at url: URL) -> String {
        var name = url.isFileURL
            ? FileManager.default.displayName(atPath: url.path) : url.lastPathComponent
        if name.hasSuffix(".app") { name.removeLast(4) }
        return name
    }

    /// What the pickers list. An app that selection(for:) would refuse is
    /// left out rather than offered and then silently turned down.
    static func offeredApplications() -> [InstalledApps.InstalledApp] {
        InstalledApps.installedApplications().filter { selection(for: $0.url) != nil }
    }

    /// The listed apps the same check accepts, for a list built on the main
    /// thread. Each check reads the disk, so it runs once with the
    /// background scan that found the apps.
    static func acceptedApplicationIDs(_ apps: [InstalledApps.InstalledApp]) -> Set<String> {
        Set(apps.lazy.filter { !$0.isSystem && selection(for: $0.url) != nil }.map(\.id))
    }

    static func fileIdentity(at url: URL) -> FileIdentity? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileIdentity(device: UInt64(info.st_dev), inode: UInt64(info.st_ino))
    }

    /// A missing entry or ancestor is absence; an unreadable or invalid path
    /// is not. Use the same lookup for both the entry and its error so an
    /// earlier directory listing cannot turn lost access into success.
    /// Unlike stat, lstat also sees dangling links as existing entries.
    static func isConfirmedAbsent(at url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) != 0 else { return false }
        return errno == ENOENT
    }

    /// A removal path must still exist below the root that produced it and no
    /// component from the item through that root may have become a symlink.
    static func removalPathIsSafe(_ url: URL, within root: URL) -> Bool {
        let boundary = root.standardizedFileURL.path
        var item = url.standardizedFileURL
        guard item.path.hasPrefix(boundary + "/") else { return false }

        while removalEntryIsSafe(item) {
            if item.path == boundary { return true }
            let parent = item.deletingLastPathComponent().standardizedFileURL
            guard parent.path != item.path,
                  parent.path == boundary || parent.path.hasPrefix(boundary + "/") else { return false }
            item = parent
        }
        return false
    }

    // Bind the type and identity to one non-following lookup. A failed
    // lookup must never be treated as evidence that an entry is not a link.
    static func removalEntryIsSafe(_ url: URL, expectedIdentity: FileIdentity? = nil) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return false }
        guard let expectedIdentity else { return true }
        return expectedIdentity.device == UInt64(info.st_dev) && expectedIdentity.inode == UInt64(info.st_ino)
    }

    static func isSymbolicLink(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFLNK
    }

    static func isNestedBundle(_ candidateURL: URL?, in appURL: URL) -> Bool {
        guard let candidateURL else { return false }
        let appPath = appURL.standardizedFileURL.path
        let candidatePath = candidateURL.standardizedFileURL.path
        return candidatePath.hasPrefix(appPath + "/")
    }

    static func sharedDataIsExclusive(selectedURL: URL,
                                      bundleID: String,
                                      knownApplications: [(url: URL, bundleID: String)]) -> Bool {
        exclusiveBundleIDs([bundleID], selectedURL: selectedURL, knownApplications: knownApplications).contains(bundleID)
    }

    static func exclusiveBundleIDs(_ candidates: Set<String>,
                                   selectedURL: URL,
                                   knownApplications: [(url: URL, bundleID: String)]) -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let selected = selectedURL.resolvingSymlinksInPath().standardizedFileURL.path
        var available = candidates
        for other in knownApplications {
            let ids = available.filter { $0.caseInsensitiveCompare(other.bundleID) == .orderedSame }
            if ids.isEmpty { continue }
            let path = other.url.resolvingSymlinksInPath().standardizedFileURL.path
            if path != selected && !path.hasPrefix(selected + "/") {
                available.subtract(ids)
                if available.isEmpty { break }
            }
        }
        return available
    }

    static func applicationIsInTrustedInstallRoot(_ url: URL, home: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ].map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        return roots.contains { path.hasPrefix($0 + "/") }
    }

    // MARK: - Trash

    /// The user's Trash on the startup disk, where Finder moves an app
    /// deleted from /Applications or ~/Applications.
    static func trashURL(home: URL) -> URL {
        home.appendingPathComponent(".Trash", isDirectory: true)
    }

    /// Only direct children of the local Trash participate in a cleanup offer.
    static func isInTrash(_ url: URL, home: URL) -> Bool {
        let parent = url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path
        let trash = trashURL(home: home).resolvingSymlinksInPath().standardizedFileURL.path
        return parent == trash
    }

    /// A witnessed rename from a real installation. A Trash path alone also
    /// describes discarded downloads and old versions left by an updater.
    struct TrashMove: Equatable {
        let originalURL: URL
        let selection: Selection

        init?(from original: URL, to trashed: URL, inode: UInt64, home: URL) {
            guard original.pathExtension.lowercased() == "app", trashed.pathExtension.lowercased() == "app",
                  Self.isInstallation(original, home: home), isInTrash(trashed, home: home),
                  isConfirmedAbsent(at: original) else { return nil }

            // Inodes identify a move only within the same filesystem.
            guard let moved = UninstallerSupport.selection(for: trashed),
                  moved.identity.inode == inode,
                  let parent = fileIdentity(at: original.deletingLastPathComponent()),
                  parent.device == moved.identity.device else { return nil }
            originalURL = original.standardizedFileURL
            selection = moved
        }

        private static func isInstallation(_ source: URL, home: URL) -> Bool {
            let components = source.pathComponents
            guard !components.contains(where: { $0.hasPrefix(".") }),
                  !components.dropLast().contains(where: { $0.lowercased().hasSuffix(".app") }) else {
                return false
            }
            return applicationIsInTrustedInstallRoot(source, home: home)
        }

        var isCurrent: Bool {
            isConfirmedAbsent(at: originalURL) && selection.isCurrent
        }

        func isLastCopy(registered: [URL], running: Bool, home: URL) -> Bool {
            guard !running, isCurrent else { return false }
            return registered.allSatisfy { url in
                if isInTrash(url, home: home) || isConfirmedAbsent(at: url) { return true }
                // Launch Services can still associate a reused path with its old ID.
                guard let actual = bundleIdentifier(of: url) else { return false }
                return actual.caseInsensitiveCompare(selection.bundleID) != .orderedSame
            }
        }
    }

    /// FSEvents reports both sides of a rename with the same file ID. Only
    /// pair consecutive records. Two separate moves via Downloads, a lost
    /// event or an update replacing the original path grant no ownership.
    struct TrashRenames {
        private var source: (id: UInt64, inode: UInt64, url: URL)?

        mutating func accept(_ url: URL, inode: UInt64, eventID: UInt64, home: URL) -> TrashMove? {
            let previous = source
            source = nil
            guard inode != 0, url.pathExtension.lowercased() == "app" else { return nil }
            if applicationIsInTrustedInstallRoot(url, home: home) {
                source = (eventID, inode, url)
                return nil
            }
            guard let previous, previous.id &+ 1 == eventID, previous.inode == inode else { return nil }
            return TrashMove(from: previous.url, to: url, inode: inode, home: home)
        }
    }

    static func strippedAppName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".app") {
            name.removeLast(4)
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func displayNames(localizedName: String,
                             fileName: String,
                             bundleName: String?,
                             bundleDisplayName: String?) -> [String] {
        [localizedName, fileName, bundleName, bundleDisplayName]
            .compactMap { $0 }
            .map(strippedAppName)
            .filter { !$0.isEmpty && !$0.contains("$") && !$0.contains("/") && !$0.contains("..") }
    }

    /// Lowercased letters and digits only, so "Example App 2" and "exampleapp2"
    /// compare as the same token. Punctuation never becomes a path.
    static func normalizedToken(_ raw: String) -> String {
        String(strippedAppName(raw).lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func identity(primaryBundleID: String? = nil,
                         bundleIDs: Set<String>,
                         displayNames: [String],
                         teamIDs: Set<String> = [],
                         groupIDs: Set<String> = []) -> Identity {
        var names = Set<String>()
        func consider(_ raw: String, minimum: Int) {
            let key = normalizedToken(raw)
            guard key.count >= minimum, !ignoredLastComponents.contains(key) else { return }
            names.insert(key)
        }
        for title in displayNames {
            consider(title, minimum: 3)
            consider(nameWithoutTrailingVersion(title), minimum: 3)
        }
        let primary = primaryBundleID ?? (bundleIDs.count == 1 ? bundleIDs.first : nil)
        if let component = primary?.split(separator: ".").last { consider(String(component), minimum: 4) }
        let teams = teamIDs.compactMap { id -> String? in
            let code = id.uppercased()
            return CleanerSupport.isTeamIdentifier(code) ? code : nil
        }
        return Identity(bundleIDs: bundleIDs, nameTokens: names, teamIDs: Set(teams), groupIDs: groupIDs)
    }

    static func technicalIdentity(_ identity: Identity) -> Identity {
        Identity(bundleIDs: identity.bundleIDs, nameTokens: [],
                 teamIDs: identity.teamIDs, groupIDs: identity.groupIDs)
    }

    static func leftoverMatch(_ rawName: String,
                              identity: Identity,
                              crashReporter: Bool = false) -> LeftoverMatch {
        if rawName.hasPrefix(".") || rawName.contains("/") || rawName.contains("..") { return .none }
        let base = stripKnownSuffix(rawName)
        let variants = base == rawName ? [rawName] : [base, rawName]
        if variants.contains(where: identity.groupIDs.contains) { return .exact }

        let folded = variants.map { $0.lowercased() }
        var descendant = false
        for bundle in identity.bundleIDs {
            let id = bundle.lowercased()
            if folded.contains(id) || byHostPreference(rawName, belongsTo: bundle) { return .exact }
            if variants.contains(where: { hasTeamPrefix($0, remainder: bundle, teamIDs: identity.teamIDs) }) {
                return .exact
            }
            // Keep checking for a more specific exact match before suggesting a descendant.
            descendant = descendant || folded.contains { $0.hasPrefix(id + ".") }
        }
        if descendant { return .related }

        func known(_ key: String) -> Bool { key.count >= 3 && identity.nameTokens.contains(key) }
        let keys = variants.map(normalizedToken)
        if keys.contains(where: known) { return .related }
        if crashReporter {
            let stem = rawName.split { $0 == "_" || $0 == "-" }.first ?? ""
            if known(normalizedToken(String(stem))) { return .related }
            if identity.bundleIDs.contains(where: rawName.hasPrefix) { return .exact }
        }
        if !variants.contains(where: CleanerSupport.looksLikeBundleID),
           rawName.range(of: #"[_-]\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil {
            for key in keys {
                if identity.nameTokens.contains(where: { $0.count >= 5 && key.hasPrefix($0) }) { return .related }
            }
        }
        let upper = variants.map { $0.uppercased() }
        for team in identity.teamIDs {
            if base.uppercased() == team || upper.contains(where: { $0.hasPrefix(team + ".") }) { return .related }
        }
        return .none
    }

    static func matchingGroupID(_ rawName: String, identity: Identity) -> String? {
        let stripped = stripKnownSuffix(rawName)
        return identity.groupIDs.first { $0 == rawName || $0 == stripped }
    }

    static func leftoverEntryMatches(_ rawName: String,
                                     identity: Identity,
                                     crashReporter: Bool = false) -> Bool {
        leftoverMatch(rawName, identity: identity, crashReporter: crashReporter) != .none
    }

    static func containerMetadataMatches(_ identifier: String, identity: Identity) -> LeftoverMatch {
        let match = leftoverMatch(identifier, identity: identity)
        if match != .none { return match }
        if let owner = CleanerSupport.bundleIDCandidate(fromEntryName: identifier) {
            return leftoverMatch(owner, identity: identity)
        }
        return .none
    }

    /// The most specific owned identifier that claims this entry, or the
    /// shortest identifier when only a display name matched.
    static func ownerBundleID(for entry: String,
                              identity: Identity,
                              crashReporter: Bool = false) -> String? {
        let candidates = identity.bundleIDs.sorted { $0.count > $1.count }
        let direct = candidates.first { bundle in
            let isolated = Identity(bundleIDs: [bundle], nameTokens: [], teamIDs: [], groupIDs: [])
            return leftoverMatch(entry, identity: isolated, crashReporter: crashReporter) != .none
        }
        if let direct { return direct }
        if leftoverMatch(entry, identity: identity, crashReporter: crashReporter) == .none { return nil }
        return identity.bundleIDs.min { $0.count < $1.count }
    }

    /// Relative leftover names from one folder listing. Extra depth records
    /// `Vendor/App` when the vendor folder itself is not a match.
    static func leftoverHitRecords(listings: [DirListing],
                                   identity: Identity,
                                   extraChildDepth: Int,
                                   crashReporter: Bool = false,
                                   prefix: String = "") -> [Hit] {
        var results = [Hit]()
        func classify(_ value: String) -> LeftoverMatch {
            leftoverMatch(value, identity: identity, crashReporter: crashReporter)
        }
        func visit(_ item: DirListing, under parent: String, depth: Int) {
            let path = parent.isEmpty ? item.name : parent + "/" + item.name
            let metadata = item.bundleIdentifier.map(classify) ?? .none
            let filename = classify(item.name)
            let exact = metadata == .exact || filename == .exact
            if !exact && depth > 0 {
                // Prefer the most specific matching children over a related enclosing folder.
                let before = results.count
                for child in item.children { visit(child, under: path, depth: depth - 1) }
                if before != results.count { return }
            }
            guard metadata != .none || filename != .none else { return }
            results.append(Hit(path: path, confidence: exact ? .exact : .related,
                               bundleIdentifier: metadata == .none ? nil : item.bundleIdentifier))
        }
        for item in listings { visit(item, under: prefix, depth: extraChildDepth) }
        return results
    }

    static func searchFolders(home: URL,
                              darwinCache: URL?,
                              darwinTemp: URL?) -> [SearchFolder] {
        let user = home.appendingPathComponent("Library", isDirectory: true)
        let system = URL(fileURLWithPath: "/Library", isDirectory: true)
        var roots = sharedLibraryFolders.flatMap { record in
            [folder(record, under: user), folder(record, under: system)]
        }
        roots += userLibraryFolders.map { folder($0, under: user) }
        roots += systemLibraryFolders.map { folder($0, under: system) }
        for record in [spec(".config", .support, names: false), spec(".cache", .caches, names: false),
                       spec(".local/share", .support, names: false)] {
            roots.append(folder(record, under: home))
        }
        for directory in [darwinCache, darwinTemp].compactMap({ $0 }) {
            roots.append(folder(spec("", .caches, names: false), under: directory))
        }
        let filesystem = URL(fileURLWithPath: "/", isDirectory: true)
        roots.append(folder(spec("private/var/db/receipts", .other, names: false), under: filesystem))
        roots.append(folder(spec("Users/Shared/Library/Application Support", .support, depth: 2), under: filesystem))
        return roots
    }

    /// Spotlight query scoped later to Library-like roots. Bundle identifiers
    /// and display-name tokens match as prefixes so `.plist` siblings and
    /// app containers come back. Never queries personal folders.
    static func leftoverSpotlightExpression(identity: Identity) -> String? {
        let identifiers = identity.bundleIDs.sorted().prefix(16)
        let names = identity.nameTokens.filter { $0.count >= 4 }.sorted().prefix(24 - identifiers.count)
        if identifiers.isEmpty && names.isEmpty { return nil }
        return (identifiers + names).map { word in
            "kMDItemFSName == \"\(spotlightEscape(word))*\"cd"
        }.joined(separator: " || ")
    }

    static func leftoverSpotlightPathIsAllowed(_ path: String, roots: [URL]) -> Bool {
        let forbidden = ["/Desktop/", "/Documents/", "/Downloads/",
                         "/Movies/", "/Music/", "/Pictures/", "/Public/"]
        if forbidden.contains(where: { path.contains($0) }) { return false }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let matchingRoot = roots.first(where: { standardized.hasPrefix($0.path + "/") }) else { return false }
        let relative = String(standardized.dropFirst(matchingRoot.path.count + 1))
        let components = relative.split(separator: "/")
        // Leftovers never live deeper than a vendor/app folder or root entry
        return components.count <= 2
    }

    /// Spotlight spans the whole Library and must preserve the stricter rules
    /// used by direct scans for shared containers and privileged locations.
    static func spotlightIdentity(for path: String, identity: Identity) -> Identity {
        if path.contains("/Group Containers/") {
            return Identity(bundleIDs: [], nameTokens: [], teamIDs: [],
                            groupIDs: identity.groupIDs)
        }
        let technicalSegments = [
            "/Application Scripts/", "/Containers/", "/Preferences/ByHost/",
            "/SyncedPreferences/", "/LaunchAgents/", "/LaunchDaemons/",
            "/PrivilegedHelperTools/", "/Extensions/", "/StartupItems/",
        ]
        if technicalSegments.contains(where: path.contains) {
            return technicalIdentity(identity)
        }
        return identity
    }

    static func nameWithoutTrailingVersion(_ raw: String) -> String {
        let stripped = strippedAppName(raw)
        let suffixes = #"\d+(\.\d+)*|nightly|beta|alpha|dev|canary|preview|insider|stable|release|rc|lts|developer edition|technology preview"#
        guard let regex = try? NSRegularExpression(
            pattern: "\\s+(?:\(suffixes))\\s*$", options: [.caseInsensitive]) else {
            return stripped
        }
        let range = NSRange(stripped.startIndex..., in: stripped)
        return regex.stringByReplacingMatches(in: stripped, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private

    private struct LibraryFolderSpec: Equatable {
        let relative: String
        let kind: Kind
        let extraChildDepth: Int
        let crashReporter: Bool
        let readsContainerMetadata: Bool
        let allowsNameMatches: Bool
        let requiresSignedGroup: Bool
    }

    /// Last bundle-id components that name a role, not the app. Matching
    /// those as folder names would claim helpers that belong to everyone.
    private static let ignoredLastComponents: Set<String> = [
        "app", "mac", "macos", "osx", "helper", "agent", "daemon", "service",
        "desktop", "client", "launcher", "plugin", "extension", "web", "free",
        "pro", "lite", "plus", "ui", "xpc", "login", "updater", "installer",
        "renderer", "gpu", "worker", "crashpad", "broker", "utility", "alert",
        "network", "audio", "server", "shared", "core", "common", "framework",
        "bundle", "process", "handler", "tool", "runtime", "electron", "java",
        "python", "node", "mono", "wine",
    ]

    private static let leftoverSuffixes = [
        ".plist", ".savedState", ".binarycookies", ".prefPane", ".qlgenerator",
        ".mdimporter", ".service", ".appex", ".plugin", ".webplugin", ".saver",
        ".colorPicker", ".wdgt", ".bundle", ".sfl", ".sfl2", ".sfl3", ".bom",
        ".action", ".workflow", ".app", ".framework", ".component", ".vst",
        ".vst3", ".clap", ".dpm", ".aaxplugin", ".dictionary", ".safariextz",
        ".mailbundle",
    ]

    private static let sharedLibraryFolders: [LibraryFolderSpec] = [
        spec("Application Support", .support, depth: 2),
        spec("Application Support/CrashReporter", .logs, crash: true),
        spec("Caches", .caches, depth: 1),
        spec("Preferences", .preferences),
        spec("Logs", .logs, depth: 1),
        spec("Logs/DiagnosticReports", .logs, crash: true),
        spec("LaunchAgents", .other, names: false),
        spec("PreferencePanes", .other),
        spec("Internet Plug-Ins", .other),
        spec("Services", .other),
        spec("QuickLook", .other),
        spec("Spotlight", .other),
        spec("Input Methods", .other),
        spec("Screen Savers", .other),
        spec("ColorPickers", .other),
        spec("Audio/Plug-Ins", .other, depth: 1),
        spec("PrivilegedHelperTools", .other, names: false),
        spec("Frameworks", .other),
        spec("Automator", .other),
        spec("CoreImage", .other),
        spec("Dictionaries", .other),
        spec("Components", .other),
    ]

    private static let userLibraryFolders: [LibraryFolderSpec] = [
        spec("Preferences/ByHost", .preferences, names: false),
        spec("Saved Application State", .state),
        spec("Autosave Information", .state),
        spec("SyncedPreferences", .preferences, names: false),
        spec("HTTPStorages", .caches),
        spec("WebKit", .caches),
        spec("WebKit/com.apple.WebKit.WebContent", .caches, names: false),
        spec("Containers", .containers, metadata: true, names: false),
        spec("Group Containers", .containers, metadata: true, names: false, signedGroup: true),
        spec("Application Scripts", .containers, names: false),
        spec("Application Support/FileProvider", .support, names: false),
        spec("Caches/com.apple.nsurlsessiond/Downloads", .caches, names: false),
        spec("Cookies", .caches),
        spec("Widgets", .other),
        spec("Address Book Plug-Ins", .other),
        spec("Contextual Menu Items", .other),
        spec("Safari/Extensions", .other),
        spec("Accessibility", .other),
        spec("Mail/Bundles", .other),
        spec("Workflows", .other),
        spec("Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments",
             .preferences),
    ]

    private static let systemLibraryFolders: [LibraryFolderSpec] = [
        spec("LaunchDaemons", .other, names: false),
        spec("Extensions", .other, names: false),
        spec("StartupItems", .other, names: false),
    ]

    private static func spec(_ relative: String,
                             _ kind: Kind,
                             depth: Int = 0,
                             crash: Bool = false,
                             metadata: Bool = false,
                             names: Bool = true,
                             signedGroup: Bool = false) -> LibraryFolderSpec {
        LibraryFolderSpec(relative: relative, kind: kind, extraChildDepth: depth,
                          crashReporter: crash, readsContainerMetadata: metadata,
                          allowsNameMatches: names, requiresSignedGroup: signedGroup)
    }

    private static func folder(_ spec: LibraryFolderSpec, under root: URL) -> SearchFolder {
        SearchFolder(url: url(root, spec.relative),
                     kind: spec.kind,
                     extraChildDepth: spec.extraChildDepth,
                     crashReporter: spec.crashReporter,
                     readsContainerMetadata: spec.readsContainerMetadata,
                     allowsNameMatches: spec.allowsNameMatches,
                     requiresSignedGroup: spec.requiresSignedGroup)
    }

    private static func url(_ root: URL, _ relative: String) -> URL {
        relative.split(separator: "/").reduce(root) {
            $0.appendingPathComponent(String($1), isDirectory: true)
        }
    }

    /// YQUtilities's own identifiers, among the protected ones.
    private static func isOwnBundleID(_ id: String) -> Bool {
        let lowered = id.lowercased()
        return lowered == "com.yqsoftware.utilities" || lowered.hasPrefix("com.yqsoftware.utilities.")
            || lowered.hasPrefix("yqlegacyutilities.")
    }

    private static func stripKnownSuffix(_ rawName: String) -> String {
        let lowered = rawName.lowercased()
        for suffix in leftoverSuffixes where lowered.hasSuffix(suffix.lowercased()) {
            return String(rawName.dropLast(suffix.count))
        }
        return rawName
    }

    private static func hasTeamPrefix(_ rawName: String,
                                      remainder: String,
                                      teamIDs: Set<String>) -> Bool {
        let pair = rawName.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard pair.count == 2, CleanerSupport.isTeamIdentifier(String(pair[0])),
              String(pair[1]).caseInsensitiveCompare(remainder) == .orderedSame else { return false }
        return teamIDs.contains { $0.caseInsensitiveCompare(String(pair[0])) == .orderedSame }
    }

    private static func byHostPreference(_ rawName: String, belongsTo bundleID: String) -> Bool {
        guard rawName.lowercased().hasSuffix(".plist") else { return false }
        let withoutPlist = String(rawName.dropLast(".plist".count))
        guard let dot = withoutPlist.lastIndex(of: ".") else { return false }
        let owner = String(withoutPlist[..<dot])
        let host = String(withoutPlist[withoutPlist.index(after: dot)...])
        return host.count == 36
            && CleanerSupport.containsUUIDComponent(host)
            && owner.caseInsensitiveCompare(bundleID) == .orderedSame
    }

    private static func spotlightEscape(_ word: String) -> String {
        word.reduce(into: "") { escaped, character in
            if "\\\"*?".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
    }
}
