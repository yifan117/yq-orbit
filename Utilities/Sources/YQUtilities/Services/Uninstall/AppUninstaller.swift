// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Rework ownership, candidate selection and Trash processing.

import AppKit
import Combine
import CoreServices
import Darwin
import Security

/// Finds the files an app leaves around — caches, preferences, logs, support
/// folders, containers, preference panes, plugins — and removes only what you
/// pick. Ordinary files go to the Trash; after an extra confirmation, a
/// package-managed app is delegated to its package manager before the remaining
/// choices go to the Trash.
final class AppUninstaller: ObservableObject {
    static let shared = AppUninstaller()

    enum Phase: Equatable {
        case empty
        case scanning
        case results
        case removing
        case done(freed: Int64, failed: [Leftover])
    }

    struct Target: Equatable {
        let name: String
        let bundleID: String?
        let url: URL
        let icon: NSImage

        static func == (lhs: Target, rhs: Target) -> Bool { lhs.url == rhs.url }
    }

    enum Category: Int, CaseIterable {
        case app, support, caches, preferences, containers, logs, state, other

        var sortRank: Int { rawValue }
    }

    struct Leftover: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        let category: Category
        let size: Int64
        let ownerBundleID: String?
        let ownerGroupID: String?
        let evidenceBundleID: String?
        let confidence: UninstallerSupport.LeftoverMatch
        let fileIdentity: UninstallerSupport.FileIdentity
        var include: Bool = true

        var name: String { url.lastPathComponent }

        static func == (lhs: Leftover, rhs: Leftover) -> Bool {
            lhs.id == rhs.id && lhs.include == rhs.include
        }
    }

    @Published private(set) var phase: Phase = .empty
    @Published private(set) var target: Target?
    @Published private(set) var homebrewPackage: HomebrewPackage?
    @Published private(set) var homebrewCheckFailed = false
    /// The app the last selection turned down, so the empty state can say
    /// why instead of springing back in silence (#1582). An accepted
    /// selection or a reset clears it.
    @Published private(set) var refusal: UninstallerSupport.RefusedApp?
    @Published var items: [Leftover] = []
    private var allowedRemovalPaths = Set<String>()
    private var targetSelection: UninstallerSupport.Selection?
    private var targetTrashMove: UninstallerSupport.TrashMove?
    private var homebrewRemovalSize: Int64 = 0
    private var homebrewRemovedApplication = false
    private var homebrewRemovalObservation: AnyCancellable?
    private var scanCancellation: UninstallerSupport.ScanCancellation?
    private var scanHost: UUID?
    let presentations = CleanupPresentations()

    private struct ScanCandidate {
        let url: URL
        let category: Category
        let ownerBundleID: String?
        let ownerGroupID: String?
        let evidenceBundleID: String?
        let confidence: UninstallerSupport.LeftoverMatch
        var include: Bool
    }

    private init() {}

    var selectedSize: Int64 { items.filter(\.include).reduce(0) { $0 + $1.size } }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedHomebrewPackage: HomebrewPackage? {
        guard items.contains(where: { $0.category == .app && $0.include }) else { return nil }
        return homebrewPackage
    }
    var isRemovingWithHomebrew: Bool {
        guard let package = selectedHomebrewPackage,
              let status = HomebrewManager.shared.operationStatus else { return false }
        return status.action == .uninstall
            && status.package?.id == package.id
            && status.isActive
    }

    /// An unsolicited offer must not replace a checklist the person is using.
    func canOfferTrashCleanup(of move: UninstallerSupport.TrashMove) -> Bool {
        switch phase {
        case .empty, .done:
            return targetSelection?.identity != move.selection.identity && Self.trashMoveIsCurrent(move)
        case .scanning, .results, .removing:
            return false
        }
    }

    private static func trashMoveIsCurrent(_ move: UninstallerSupport.TrashMove) -> Bool {
        let id = move.selection.bundleID
        return move.isLastCopy(registered: NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id),
                               running: !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty,
                               home: FileManager.default.homeDirectoryForCurrentUser)
    }

    var isRemoving: Bool {
        phase == .removing || isRemovingWithHomebrew
    }

    var canRemoveSelected: Bool {
        phase == .results && !isRemoving && !homebrewCheckFailed
            && items.contains(where: \.include)
    }

    /// What the Homebrew confirmation showed, since the panel, Settings and the
    /// command bar share this uninstaller and can change it while it is open.
    struct HomebrewRemovalConfirmation {
        let package: HomebrewPackage
        let targetURL: URL
        let selectedIDs: Set<UUID>
    }

    var homebrewRemovalConfirmation: HomebrewRemovalConfirmation? {
        guard canRemoveSelected,
              let package = selectedHomebrewPackage, let target else { return nil }
        return HomebrewRemovalConfirmation(package: package, targetURL: target.url,
                                           selectedIDs: Set(items.filter(\.include).map(\.id)))
    }

    // MARK: - Selection & scan

    /// Reads an app bundle and starts scanning for its leftovers.
    @discardableResult
    func select(appURL: URL, trashMove: UninstallerSupport.TrashMove? = nil, host: UUID? = nil) -> Bool {
        guard !isRemoving else { return false }
        let selection: UninstallerSupport.Selection
        switch UninstallerSupport.evaluate(appURL) {
        case let .success(accepted):
            selection = accepted
        case let .failure(reason):
            refusal = UninstallerSupport.RefusedApp(name: UninstallerSupport.appName(at: appURL),
                                                    refusal: reason)
            return false
        }
        refusal = nil
        let bundleID = selection.bundleID
        let selectedURL = selection.url
        let name = UninstallerSupport.appName(at: appURL)
        let isTrashed = UninstallerSupport.isInTrash(selectedURL, home: FileManager.default.homeDirectoryForCurrentUser)
        if isTrashed || trashMove != nil {
            guard let trashMove, trashMove.selection == selection,
                  HomebrewManager.shared.operation == nil, Self.trashMoveIsCurrent(trashMove) else {
                refusal = UninstallerSupport.RefusedApp(name: name, refusal: .unverifiedTrashMove)
                return false
            }
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)

        target = Target(name: name, bundleID: bundleID, url: selectedURL, icon: icon)
        targetSelection = selection
        targetTrashMove = trashMove
        homebrewPackage = nil
        homebrewCheckFailed = false
        homebrewRemovalSize = 0
        homebrewRemovedApplication = false
        homebrewRemovalObservation?.cancel()
        homebrewRemovalObservation = nil
        items = []
        allowedRemovalPaths = []
        // A new selection supersedes any scan still running, even for the
        // same app, so only this scan can deliver results.
        scanCancellation?.cancel()
        let cancellation = UninstallerSupport.ScanCancellation()
        scanCancellation = cancellation
        scanHost = host
        phase = .scanning

        // Both completions run on main. Keep the first reply until its peer
        // arrives, then publish a single review after rechecking the target.
        typealias Ownership = Result<HomebrewPackage?, HomebrewOwnershipError>
        var replies: (files: [Leftover]?, package: Ownership?) = (nil, nil)
        let publish = { [weak self] in
            guard let self, !cancellation.isCancelled, self.phase == .scanning,
                  self.target?.url == selectedURL,
                  let rows = replies.files, let status = replies.package else { return }
            guard selection.isCurrent else { self.reset(); return }
            let package: HomebrewPackage?
            let failed: Bool
            switch status {
            case .success(let owner): (package, failed) = (owner, false)
            case .failure: (package, failed) = (nil, true)
            }
            if let move = trashMove {
                guard Self.trashMoveIsCurrent(move), HomebrewManager.shared.operation == nil, package == nil else {
                    self.reset()
                    self.refusal = UninstallerSupport.RefusedApp(name: name, refusal: .unverifiedTrashMove)
                    return
                }
            }
            self.items = rows
            self.homebrewPackage = package
            self.homebrewCheckFailed = failed
            self.allowedRemovalPaths = Set(rows.map { $0.url.standardizedFileURL.path })
            self.scanCancellation = nil
            self.phase = .results
        }
        HomebrewManager.shared.packageManagingApplication(at: trashMove?.originalURL ?? selectedURL) { result in
            replies.package = result
            publish()
        }

        DispatchQueue.global(qos: .userInitiated).async {
            guard !cancellation.isCancelled else { return }
            let ownedBundleIDs = Self.allBundleIDs(in: selectedURL, fm: .default)
            let trusted = trashMove != nil || UninstallerSupport.applicationIsInTrustedInstallRoot(
                selectedURL, home: FileManager.default.homeDirectoryForCurrentUser)
            let knownApplications = trusted
                ? Self.knownApplicationURLs(candidateBundleIDs: ownedBundleIDs)
                : []
            let knownApplicationIDs = Self.applicationBundleIdentifiers(in: knownApplications)
            // If the primary app survives, even an old exclusive helper must
            // not claim its live parent's profile through a display-name match.
            let mayClaimSharedData = trusted && UninstallerSupport.sharedDataIsExclusive(
                selectedURL: selectedURL, bundleID: bundleID, knownApplications: knownApplicationIDs)
            let exclusiveBundleIDs = mayClaimSharedData
                ? Self.exclusiveOwnedBundleIDs(
                    in: selectedURL, candidates: ownedBundleIDs,
                    knownApplicationIDs: knownApplicationIDs)
                : []
            guard !cancellation.isCancelled else { return }
            let signing = Self.signingIdentity(in: selectedURL, requireValidSignature: true)
            let exclusiveGroupIDs = mayClaimSharedData
                ? Self.exclusiveGroupIDs(
                    signing.groupIDs, selectedURL: selectedURL,
                    knownApplications: knownApplications)
                : []
            let found = Self.collect(appURL: selectedURL,
                                     primaryBundleID: bundleID,
                                     exclusiveBundleIDs: exclusiveBundleIDs,
                                     teamIDs: signing.teamIDs,
                                     exclusiveGroupIDs: exclusiveGroupIDs,
                                     cancellation: cancellation)
            guard !cancellation.isCancelled else { return }
            DispatchQueue.main.async {
                replies.files = found
                publish()
            }
        }
        return true
    }

    func setInclude(_ include: Bool, for id: UUID) {
        guard !isRemoving else { return }
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].include = include
    }

    /// What the select-all checkbox above the results shows for the rows.
    var bulkSelection: UninstallerSupport.BulkSelection {
        UninstallerSupport.BulkSelection(included: items.filter(\.include).count, total: items.count)
    }

    /// Checks or clears every detected file at once. Like a single row, it
    /// refuses to change a removal that already started.
    func setAllIncluded(_ include: Bool) {
        guard !isRemoving else { return }
        var updated = items
        for index in updated.indices {
            updated[index].include = include
        }
        items = updated
    }

    func retryHomebrewCheck() {
        retryHomebrewCheck(host: nil)
    }

    func retryHomebrewCheck(host: UUID?) {
        guard phase == .results, homebrewCheckFailed, let target else { return }
        _ = select(appURL: target.url, trashMove: targetTrashMove, host: host)
    }

    /// Drops the refusal note, for an uninstaller view that opens or closes.
    func clearRefusal() {
        refusal = nil
    }

    func reset() {
        guard !isRemoving else { return }
        refusal = nil
        scanCancellation?.cancel()
        scanCancellation = nil
        scanHost = nil
        target = nil
        targetSelection = nil
        targetTrashMove = nil
        homebrewPackage = nil
        homebrewCheckFailed = false
        homebrewRemovalSize = 0
        homebrewRemovedApplication = false
        homebrewRemovalObservation?.cancel()
        homebrewRemovalObservation = nil
        items = []
        allowedRemovalPaths = []
        phase = .empty
    }

    func cancelHostedScan(from host: UUID) {
        if phase == .scanning && scanHost == host { reset() }
    }

    /// The command bar still needs the target to finish its own review.
    func endHostedSession() {
        guard case let .done(_, failed) = phase, failed.isEmpty,
              !CommandBarService.shared.mode.isUninstallFlow else { return }
        reset()
    }

    // MARK: - Removal

    func removeSelected() {
        guard canRemoveSelected, selectedHomebrewPackage == nil else { return }
        let chosen = items.filter(\.include)
        guard !chosen.isEmpty, let selection = targetSelection else { return }
        if let move = targetTrashMove {
            guard HomebrewManager.shared.operation == nil, Self.trashMoveIsCurrent(move) else {
                phase = .done(freed: 0, failed: chosen)
                return
            }
            // The rename has no author. During a non-atomic update the install
            // path can still be empty, just as it is after an uninstall.
            let alert = NSAlert()
            alert.messageText = target?.name ?? move.selection.url.lastPathComponent
            alert.informativeText = L10n.shared.s.uninstallerConfirmTrashCleanup
            alert.addButton(withTitle: L10n.shared.s.uninstallerCancel)
            alert.addButton(withTitle: L10n.shared.s.uninstallerRemove)
            guard alert.runModal() == .alertSecondButtonReturn,
                  canRemoveSelected, targetTrashMove == move, items.filter(\.include) == chosen else { return }
            phase = .removing
            HomebrewManager.shared.packageManagingApplication(at: move.originalURL) { [weak self] result in
                guard let self else { return }
                guard case .success(nil) = result, HomebrewManager.shared.operation == nil,
                      Self.trashMoveIsCurrent(move) else {
                    self.phase = .done(freed: 0, failed: chosen)
                    return
                }
                self.remove(chosen, selection: selection, trashMove: move)
            }
            return
        }
        phase = .removing
        remove(chosen, selection: selection, trashMove: nil)
    }

    /// Only the claims recorded at review may be renewed for removal.
    private struct Claims {
        var bundles = Set<String>()
        var groups = Set<String>()
        var evidence = Set<String>()

        func authorises(_ item: Leftover) -> Bool {
            if item.category == .app { return true }
            if let group = item.ownerGroupID { return groups.contains(group) }
            guard let owner = item.ownerBundleID, bundles.contains(owner) else { return false }
            return item.evidenceBundleID.map(evidence.contains) ?? true
        }
    }

    private static func renew(_ claims: Claims, for selection: UninstallerSupport.Selection,
                              current: Bool, removedByPackage: Bool) -> Claims {
        let target = selection.url
        let mayClaimSharedData = (current || removedByPackage)
            && (!claims.bundles.isEmpty || !claims.groups.isEmpty)
        let knownApplications = mayClaimSharedData
            ? knownApplicationURLs(candidateBundleIDs: claims.bundles.union(claims.evidence).union([selection.bundleID]))
            : []
        guard mayClaimSharedData else { return Claims() }
        let roster = applicationBundleIdentifiers(in: knownApplications)
        guard UninstallerSupport.sharedDataIsExclusive(selectedURL: target, bundleID: selection.bundleID,
                                                       knownApplications: roster) else { return Claims() }

        var verified = Claims()
        verified.bundles = exclusiveOwnedBundleIDs(in: target, candidates: claims.bundles,
                                                   knownApplicationIDs: roster,
                                                   requiresCurrentOwnership: !removedByPackage)
        verified.evidence = UninstallerSupport.exclusiveBundleIDs(claims.evidence, selectedURL: target,
                                                                  knownApplications: roster)
        if !claims.groups.isEmpty {
            var groups = claims.groups
            if current {
                groups.formIntersection(signingIdentity(in: target, requireValidSignature: true).groupIDs)
            }
            verified.groups = exclusiveGroupIDs(groups, selectedURL: target, knownApplications: knownApplications)
        }
        return verified
    }

    private func remove(_ chosen: [Leftover], selection: UninstallerSupport.Selection,
                        trashMove: UninstallerSupport.TrashMove?) {
        let targetURL = selection.url
        let targetBundleID = selection.bundleID
        // Quit the app and any background app embedded inside it before the
        // bundle moves. Embedded helpers do not always share the main bundle ID.
        if trashMove == nil, selection.isCurrent {
            for app in NSWorkspace.shared.runningApplications where
                app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == targetURL
                || UninstallerSupport.isNestedBundle(app.bundleURL, in: targetURL) {
                app.terminate()
            }
        }

        let allowedPaths = allowedRemovalPaths
        let claims = Claims(bundles: Set(chosen.compactMap(\.ownerBundleID)),
                            groups: Set(chosen.compactMap(\.ownerGroupID)),
                            evidence: Set(chosen.compactMap(\.evidenceBundleID)))
        let packageSize = homebrewRemovalSize
        let packageSucceeded = homebrewRemovedApplication
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.3) { [weak self] in
            let fm = FileManager.default
            let current = selection.isCurrent
            var removed = packageSucceeded && UninstallerSupport.isConfirmedAbsent(at: targetURL)
            let verified = Self.renew(claims, for: selection, current: current, removedByPackage: removed)

            func targetMatches(_ item: Leftover) -> Bool {
                if let move = trashMove { return item.category != .app && Self.trashMoveIsCurrent(move) }
                // A replacement arriving between rows invalidates the remaining work.
                if item.category != .app && removed { return UninstallerSupport.isConfirmedAbsent(at: targetURL) }
                return selection.isCurrent
            }
            func pathMatches(_ item: Leftover) -> Bool {
                Self.removalIsStillSafe(item.url, expectedIdentity: item.fileIdentity,
                                        allowedPaths: allowedPaths, targetURL: targetURL)
            }
            var failed: [Leftover] = []
            var stubborn: [Leftover] = []
            var freed = packageSize
            func accountForMissingPath(_ item: Leftover, allowFinder: Bool) {
                if UninstallerSupport.isConfirmedAbsent(at: item.url) {
                    freed += item.size
                } else if allowFinder && trashMove == nil && fm.fileExists(atPath: item.url.path) {
                    stubborn.append(item)
                } else {
                    failed.append(item)
                }
            }
            for item in chosen {
                guard targetMatches(item), verified.authorises(item) else {
                    failed.append(item)
                    continue
                }
                guard pathMatches(item) else {
                    accountForMissingPath(item, allowFinder: false)
                    continue
                }
                do {
                    try fm.trashItem(at: item.url, resultingItemURL: nil)
                    if item.category == .app { removed = true }
                    freed += item.size
                } catch {
                    accountForMissingPath(item, allowFinder: true)
                }
            }

            // Revalidate every rejected move before asking Finder once. Preserve
            // failure order without searching the retry list for each row.
            var retry: [Leftover] = []
            for item in stubborn {
                if targetMatches(item) && pathMatches(item) { retry.append(item) }
                else { failed.append(item) }
            }
            if !retry.isEmpty {
                Self.trashViaFinder(retry.map(\.url))
                for item in retry { accountForMissingPath(item, allowFinder: false) }
            }
            let result = Phase.done(freed: freed, failed: failed)
            DispatchQueue.main.async {
                // The user may have dismissed the flow while files moved.
                guard let self, self.phase == .removing else { return }
                self.items = []
                self.phase = result
                if trashMove == nil {
                    Self.removeCommandBarState(ofRemovedAppAt: targetURL, bundleID: targetBundleID)
                }
            }
        }
    }

    /// After Homebrew has removed its package receipt and app artifact, clean
    /// only the other items the person selected. The app itself is excluded so
    /// this flow never tries to remove the same bundle twice.
    func removeSelectedWithHomebrew(confirmation: HomebrewRemovalConfirmation) {
        guard canRemoveSelected,
              target?.url == confirmation.targetURL,
              targetSelection?.isCurrent == true,
              selectedHomebrewPackage?.id == confirmation.package.id,
              Set(items.filter(\.include).map(\.id)) == confirmation.selectedIDs else {
            QuickToolHUD.show(icon: "exclamationmark.circle",
                              message: L10n.shared.s.uninstallerConfirmationExpired)
            return
        }
        let package = confirmation.package
        let manager = HomebrewManager.shared
        guard manager.operation == nil else { return }
        homebrewRemovalObservation?.cancel()
        homebrewRemovalObservation = manager.$operationStatus
            .dropFirst()
            .compactMap { $0 }
            .filter { $0.action == .uninstall && $0.package?.id == package.id }
            .sink { [weak self] status in
                guard status.result != .running else { return }
                self?.homebrewRemovalObservation?.cancel()
                self?.homebrewRemovalObservation = nil
                if status.result == .succeeded {
                    self?.finishRemovalAfterHomebrew(package: package)
                }
            }
        manager.uninstall(package, fromUninstaller: true)
        if manager.operation == nil { homebrewRemovalObservation = nil }
    }

    private func finishRemovalAfterHomebrew(package: HomebrewPackage) {
        guard phase == .results,
              homebrewPackage?.id == package.id,
              let app = items.first(where: { $0.category == .app && $0.include }),
              let targetURL = target?.url else { return }
        // Completion is published before the stored status stops reading as
        // active. Clear the package before changing the guarded selection,
        // and credit the app only after its absence is confirmed.
        homebrewRemovedApplication = true
        homebrewPackage = nil
        setInclude(false, for: app.id)
        if UninstallerSupport.isConfirmedAbsent(at: targetURL) {
            homebrewRemovalSize = app.size
        } else if FileManager.default.fileExists(atPath: targetURL.path) {
            // Package removal succeeded but left the bundle. Re-select only the
            // app so removeSelected can finish it under the package flag,
            // counting size once when it is actually gone.
            homebrewRemovalSize = 0
            setInclude(true, for: app.id)
        } else {
            // A failed lookup is not proof of removal. Keep the failure visible.
            homebrewRemovalSize = 0
            homebrewRemovedApplication = false
            setInclude(true, for: app.id)
            phase = .done(freed: 0, failed: [app])
            return
        }
        if items.contains(where: \.include) {
            removeSelected()
        } else {
            phase = .done(freed: homebrewRemovalSize, failed: [])
            Self.removeCommandBarState(ofRemovedAppAt: targetURL, bundleID: target?.bundleID)
        }
    }

    /// A remaining copy keeps the preferences shared under its bundle ID.
    /// Only apps with shared preferences need the folder and Spotlight scan;
    /// path-specific state can go without it, even while the bar is disabled.
    private static func removeCommandBarState(ofRemovedAppAt url: URL, bundleID: String?) {
        let bundleIDs: Set<String> = bundleID.map {
            CommandBarService.shared.hasStoredApplicationState(bundleID: $0) ? [$0] : []
        } ?? []
        DispatchQueue.global(qos: .utility).async {
            guard UninstallerSupport.isConfirmedAbsent(at: url) else { return }
            let remaining: Set<String> = bundleIDs.isEmpty ? [] : Set(InstalledApps.installedApplications(
                includeSystemApplications: true,
                spotlightPaths: CommandBarService.spotlightApplicationPaths())
                .compactMap(\.bundleID))
            DispatchQueue.main.async {
                // A reinstall while the scan was pending must keep its state.
                guard UninstallerSupport.isConfirmedAbsent(at: url) else { return }
                CommandBarService.shared.removeApplicationState(
                    bundleIDs: bundleIDs, urls: [url], remainingBundleIDs: remaining)
            }
        }
    }

    /// Asks Finder to trash `urls` in one batch. Finder owns the privilege
    /// elevation (the standard administrator prompt) and the result is a
    /// reversible move to the Trash, never a permanent delete. Waits until the
    /// user answers the prompt; a cancel simply leaves the items in place.
    private static func trashViaFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard AppleScriptRunner.consentToAutomate(bundleID: "com.apple.finder") else { return }
        // In-process Apple Events (see AppleScriptRunner): the Finder Automation
        // consent is attributed to this app and re-requested if it was lost,
        // instead of a fragile osascript subprocess. Paths are embedded as
        // escaped string literals (no argv).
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

    // MARK: - Scanning

    private static func collect(appURL: URL,
                                primaryBundleID: String,
                                exclusiveBundleIDs: Set<String>,
                                teamIDs: Set<String>,
                                exclusiveGroupIDs: Set<String>,
                                cancellation: UninstallerSupport.ScanCancellation) -> [Leftover] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        // The target header already identifies the trashed app. Keep the
        // bundle out of the checklist, including Select All and space totals.
        let appAlreadyTrashed = UninstallerSupport.isInTrash(
            appURL, home: fm.homeDirectoryForCurrentUser)
        var paths = appAlreadyTrashed ? [] : [ScanCandidate(url: appURL, category: .app,
                                   ownerBundleID: nil, ownerGroupID: nil,
                                   evidenceBundleID: nil,
                                   confidence: .exact, include: true)]
        let info = UninstallerSupport.infoDictionary(of: appURL)
        var displayNames = UninstallerSupport.displayNames(
            localizedName: fm.displayName(atPath: appURL.path),
            fileName: appURL.lastPathComponent,
            bundleName: info?["CFBundleName"] as? String,
            bundleDisplayName: info?["CFBundleDisplayName"] as? String
        )
        if let executable = info?["CFBundleExecutable"] as? String {
            displayNames.append(executable)
        }
        let identity = UninstallerSupport.identity(
            primaryBundleID: primaryBundleID,
            bundleIDs: exclusiveBundleIDs,
            displayNames: displayNames,
            teamIDs: teamIDs,
            groupIDs: exclusiveGroupIDs
        )
        let allowedRoots = scanRoots(home: home)

        let folders = UninstallerSupport.searchFolders(
            home: URL(fileURLWithPath: home, isDirectory: true),
            darwinCache: darwinUserDirectory(_CS_DARWIN_USER_CACHE_DIR),
            darwinTemp: darwinUserDirectory(_CS_DARWIN_USER_TEMP_DIR)
        )
        // Each folder is listed and matched on its own, and Spotlight is one
        // more lookup, so they all run side by side. Matches keep the order
        // they had one after another: the folders in turn, then Spotlight.
        // A nil folder represents the final Spotlight pass. Preserve folder
        // precedence even when the individual scans finish out of order.
        let sources: [UninstallerSupport.SearchFolder?] = folders.map(Optional.some) + [nil]
        let batches = parallelBatches(sources) { folder -> [ScanCandidate] in
            guard !cancellation.isCancelled else { return [] }
            var batch: [ScanCandidate] = []
            let manager = FileManager()
            if let folder {
                appendMatches(in: folder, identity: identity, fm: manager, into: &batch)
            } else {
                appendSpotlightMatches(identity: identity, roots: spotlightRoots(home: home),
                                       fm: manager, into: &batch)
            }
            return batch
        }
        guard !cancellation.isCancelled else { return [] }
        paths.append(contentsOf: batches.joined())
        let appPath = appURL.standardizedFileURL.path
        let safe = dedupe(paths).filter { candidate in
            let path = candidate.url.standardizedFileURL.path
            if path == appPath {
                return !UninstallerSupport.isSymbolicLink(candidate.url)
            }
            guard let root = allowedRoots.first(where: { path.hasPrefix($0.path + "/") }) else {
                return false
            }
            return UninstallerSupport.removalPathIsSafe(candidate.url, within: root)
        }
        return safe
            .compactMap { candidate -> Leftover? in
                // Sizing walks every folder found; stop there too.
                guard !cancellation.isCancelled,
                      let fileIdentity = UninstallerSupport.fileIdentity(at: candidate.url) else {
                    return nil
                }
                return Leftover(url: candidate.url, category: candidate.category,
                                size: directorySize(of: candidate.url, fm: fm),
                                ownerBundleID: candidate.ownerBundleID,
                                ownerGroupID: candidate.ownerGroupID,
                                evidenceBundleID: candidate.evidenceBundleID,
                                confidence: candidate.confidence,
                                fileIdentity: fileIdentity,
                                include: !appAlreadyTrashed && candidate.include)
            }
            .sorted { ($0.category.sortRank, -$0.size) < ($1.category.sortRank, -$1.size) }
    }

    private static func appendMatches(in folder: UninstallerSupport.SearchFolder,
                                      identity: UninstallerSupport.Identity,
                                      fm: FileManager,
                                      into paths: inout [ScanCandidate]) {
        let listings = dirListings(at: folder.url, remainingDepth: folder.extraChildDepth, fm: fm)
        guard !listings.isEmpty else { return }
        let category = category(for: folder.kind)
        let matchingIdentity: UninstallerSupport.Identity
        if folder.requiresSignedGroup {
            matchingIdentity = UninstallerSupport.Identity(
                bundleIDs: [], nameTokens: [], teamIDs: [], groupIDs: identity.groupIDs)
        } else {
            matchingIdentity = folder.allowsNameMatches
                ? identity : UninstallerSupport.technicalIdentity(identity)
        }
        // Resolve metadata and ordinary hits with the same priority. A signed
        // group supersedes both the nominal bundle and the fallback filename.
        func record(_ url: URL, name: String, identifier: String?, confidence: UninstallerSupport.LeftoverMatch,
                    metadata: Bool) {
            let group = identifier.flatMap { UninstallerSupport.matchingGroupID($0, identity: matchingIdentity) }
                ?? UninstallerSupport.matchingGroupID(name, identity: matchingIdentity)
            var owner: String?
            var evidence: String?
            if group == nil {
                owner = identifier.flatMap { UninstallerSupport.ownerBundleID(for: $0, identity: matchingIdentity) }
                    ?? UninstallerSupport.ownerBundleID(for: name, identity: matchingIdentity,
                                                       crashReporter: !metadata && folder.crashReporter)
                    ?? matchingIdentity.bundleIDs.min { $0.count < $1.count }
                guard owner != nil else { return }
                evidence = metadata ? UninstallerSupport.verifiedBundleID(identifier) : identifier
            }
            paths.append(ScanCandidate(url: url, category: category, ownerBundleID: owner, ownerGroupID: group,
                                       evidenceBundleID: evidence, confidence: confidence, include: confidence == .exact))
        }

        let hits = UninstallerSupport.leftoverHitRecords(listings: listings, identity: matchingIdentity,
                                                        extraChildDepth: folder.extraChildDepth,
                                                        crashReporter: folder.crashReporter)
        for hit in hits {
            let name = (hit.path as NSString).lastPathComponent
            let id = hit.bundleIdentifier ?? CleanerSupport.bundleIDCandidate(fromEntryName: name)
            let url = hit.path.split(separator: "/").reduce(folder.url) { $0.appendingPathComponent(String($1)) }
            record(url, name: name, identifier: id, confidence: hit.confidence, metadata: false)
        }
        guard folder.readsContainerMetadata else { return }
        var claimed = Set(hits.map(\.path))
        for entry in listings where !claimed.contains(entry.name) {
            let url = folder.url.appendingPathComponent(entry.name)
            guard let identifier = containerMetadataIdentifier(at: url) else { continue }
            let confidence = UninstallerSupport.containerMetadataMatches(identifier, identity: matchingIdentity)
            guard confidence != .none else { continue }
            claimed.insert(entry.name)
            record(url, name: entry.name, identifier: identifier, confidence: confidence, metadata: true)
        }
    }

    private static func dirListings(at url: URL,
                                    remainingDepth: Int,
                                    fm: FileManager) -> [UninstallerSupport.DirListing] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let entries = try? fm.contentsOfDirectory(at: url,
                                                        includingPropertiesForKeys: Array(keys),
                                                        options: []) else { return [] }
        return entries.compactMap { entry -> UninstallerSupport.DirListing? in
            let name = entry.lastPathComponent
            guard !name.hasPrefix(".") else { return nil }
            let values = try? entry.resourceValues(forKeys: keys)
            guard values?.isSymbolicLink != true else { return nil }
            var children: [UninstallerSupport.DirListing] = []
            if remainingDepth > 0, values?.isDirectory == true {
                children = dirListings(at: entry, remainingDepth: remainingDepth - 1, fm: fm)
            }
            let bundleIdentifier = packageExtensions.contains(entry.pathExtension.lowercased())
                ? UninstallerSupport.verifiedBundleID(UninstallerSupport.bundleIdentifier(of: entry))
                : nil
            return UninstallerSupport.DirListing(name: name, children: children,
                                                  bundleIdentifier: bundleIdentifier)
        }
    }

    private static func containerMetadataIdentifier(at url: URL) -> String? {
        let metadata = url.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        guard let dict = NSDictionary(contentsOf: metadata) as? [String: Any] else { return nil }
        return dict["MCMMetadataIdentifier"] as? String
    }

    private static func appendSpotlightMatches(identity: UninstallerSupport.Identity,
                                               roots: [URL],
                                               fm: FileManager,
                                               into paths: inout [ScanCandidate]) {
        guard let expression = UninstallerSupport.leftoverSpotlightExpression(identity: identity)
        else { return }
        let scopes = roots.map(\.path).filter { fm.fileExists(atPath: $0) }
        guard !scopes.isEmpty,
              let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil)
        else { return }
        MDQuerySetMaxCount(query, 200)
        MDQuerySetSearchScope(query, scopes as CFArray, 0)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return }
        let count = min(MDQueryGetResultCount(query), 200)
        var added = 0
        for index in 0..<count {
            guard added < 80,
                  let raw = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = unsafeBitCast(raw, to: MDItem.self)
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                  UninstallerSupport.leftoverSpotlightPathIsAllowed(path, roots: roots)
            else { continue }
            let url = URL(fileURLWithPath: path)
            let matchingIdentity = UninstallerSupport.spotlightIdentity(for: path, identity: identity)
            let match = UninstallerSupport.leftoverMatch(
                url.lastPathComponent, identity: matchingIdentity)
            guard match != .none else { continue }
            let groupID = UninstallerSupport.matchingGroupID(
                url.lastPathComponent, identity: matchingIdentity)
            let evidence = groupID == nil
                ? CleanerSupport.bundleIDCandidate(fromEntryName: url.lastPathComponent) : nil
            let owner = groupID == nil
                ? (UninstallerSupport.ownerBundleID(
                    for: evidence ?? url.lastPathComponent, identity: matchingIdentity)
                    ?? matchingIdentity.bundleIDs.min(by: { $0.count < $1.count }))
                : nil
            guard owner != nil || groupID != nil else { continue }
            paths.append(ScanCandidate(url: url, category: category(forPath: path),
                                       ownerBundleID: owner, ownerGroupID: groupID,
                                       evidenceBundleID: evidence,
                                       confidence: match, include: false))
            added += 1
        }
    }

    private static func category(forPath path: String) -> Category {
        if path.contains("/Caches") { return .caches }
        if path.contains("/Preferences") { return .preferences }
        if path.contains("/Group Containers") || path.contains("/Containers") { return .containers }
        if path.contains("/Logs") { return .logs }
        if path.contains("/Saved Application State") { return .state }
        if path.contains("/Application Support") { return .support }
        return .other
    }

    private static func codeSigningIdentity(at appURL: URL,
                                            requireValidSignature: Bool)
        -> (teamIDs: Set<String>, groupIDs: Set<String>) {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return ([], []) }
        if requireValidSignature,
           SecStaticCodeCheckValidity(staticCode, [], nil) != errSecSuccess {
            return ([], [])
        }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let info else { return ([], []) }
        let dict = info as NSDictionary
        var teamIDs: Set<String> = []
        if let team = dict[kSecCodeInfoTeamIdentifier] as? String {
            teamIDs.insert(team)
        }
        var groupIDs: Set<String> = []
        if let entitlements = dict[kSecCodeInfoEntitlementsDict] as? [String: Any],
           let groups = entitlements["com.apple.security.application-groups"] as? [String] {
            groupIDs.formUnion(groups.filter { !$0.isEmpty })
        }
        return (teamIDs, groupIDs)
    }

    /// Main app plus owned executable extensions. Resource bundles and
    /// arbitrary nested apps are excluded because their identifiers may be
    /// shared by unrelated products.
    private static func signingIdentity(in appURL: URL,
                                        requireValidSignature: Bool)
        -> (teamIDs: Set<String>, groupIDs: Set<String>) {
        if requireValidSignature, !codeSignatureIsValid(at: appURL) {
            return ([], [])
        }
        var result = codeSigningIdentity(at: appURL,
                                         requireValidSignature: requireValidSignature)
        visitEmbeddedCode(in: appURL, fm: .default) { url in
            let nested = codeSigningIdentity(at: url, requireValidSignature: requireValidSignature)
            result.teamIDs.formUnion(nested.teamIDs)
            result.groupIDs.formUnion(nested.groupIDs)
            return true
        }
        return result
    }

    private static func codeSignatureIsValid(at url: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }
        return SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess
    }

    private static func category(for kind: UninstallerSupport.Kind) -> Category {
        switch kind {
        case .support: return .support
        case .caches: return .caches
        case .preferences: return .preferences
        case .containers: return .containers
        case .logs: return .logs
        case .state: return .state
        case .other: return .other
        }
    }

    private static func knownApplicationURLs(candidateBundleIDs: Set<String>) -> [URL] {
        var urls = InstalledApps.installedApplications(
            includeSystemApplications: true, spotlightPaths: CommandBarService.spotlightApplicationPaths()).map(\.url)
        urls += NSWorkspace.shared.runningApplications.compactMap(\.bundleURL)
        for id in candidateBundleIDs {
            urls += NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
        }
        var seen = Set<String>()
        return urls.compactMap { url in
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.pathExtension.caseInsensitiveCompare("app") == .orderedSame,
                  FileManager.default.fileExists(atPath: resolved.path),
                  seen.insert(resolved.path).inserted else { return nil }
            return resolved
        }
    }

    private static func exclusiveOwnedBundleIDs(in selectedURL: URL,
                                                candidates: Set<String>,
                                                knownApplicationIDs: [(url: URL, bundleID: String)],
                                                requiresCurrentOwnership: Bool = true) -> Set<String> {
        var eligible = candidates
        if requiresCurrentOwnership {
            let current = allBundleIDs(in: selectedURL, fm: .default)
            eligible = Set(candidates.filter { candidate in
                current.contains(where: {
                    $0.caseInsensitiveCompare(candidate) == .orderedSame
                })
            })
        }
        return UninstallerSupport.exclusiveBundleIDs(eligible,
                                                     selectedURL: selectedURL,
                                                     knownApplications: knownApplicationIDs)
    }

    private static func applicationBundleIdentifiers(in applications: [URL])
        -> [(url: URL, bundleID: String)] {
        // Walking every installed app's bundle is most of a scan's time.
        // Each walk is independent, so they run side by side.
        parallelBatches(applications) { url in
            allBundleIDs(in: url, fm: FileManager()).map { (url, $0) }
        }.flatMap { $0 }
    }

    private static func parallelBatches<Input, Element>(_ sources: [Input],
                                                        load: (Input) -> [Element]) -> [[Element]] {
        var batches = Array(repeating: [Element](), count: sources.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: sources.count) { index in
            let values = load(sources[index])
            lock.lock()
            batches[index] = values
            lock.unlock()
        }
        return batches
    }

    private static func exclusiveGroupIDs(_ candidates: Set<String>,
                                          selectedURL: URL,
                                          knownApplications: [URL]) -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        var remaining = candidates
        let selected = selectedURL.resolvingSymlinksInPath().standardizedFileURL.path
        for app in knownApplications {
            let other = app.resolvingSymlinksInPath().standardizedFileURL.path
            if other == selected || other.hasPrefix(selected + "/") { continue }
            remaining.subtract(signingIdentity(in: app, requireValidSignature: false).groupIDs)
            if remaining.isEmpty { break }
        }
        return remaining
    }

    private static func removalIsStillSafe(_ url: URL,
                                           expectedIdentity: UninstallerSupport.FileIdentity,
                                           allowedPaths: Set<String>,
                                           targetURL: URL?) -> Bool {
        let path = url.standardizedFileURL.path
        guard allowedPaths.contains(path), let targetURL,
              UninstallerSupport.fileIdentity(at: url) == expectedIdentity else { return false }
        if path == targetURL.standardizedFileURL.path {
            return !UninstallerSupport.isSymbolicLink(url)
        }
        guard let root = scanRoots(home: NSHomeDirectory()).first(where: {
            path.hasPrefix($0.path + "/")
        }) else { return false }
        return UninstallerSupport.removalPathIsSafe(url, within: root)
    }

    private static func allBundleIDs(in appURL: URL, fm: FileManager) -> Set<String> {
        var ids = Set<String>()
        func record(_ bundle: URL) -> Bool {
            guard let id = UninstallerSupport.verifiedBundleID(UninstallerSupport.bundleIdentifier(of: bundle))
            else { return false }
            ids.insert(id)
            return true
        }
        _ = record(appURL)
        visitEmbeddedCode(in: appURL, fm: fm, accept: record)
        return ids
    }

    /// Signing counts every qualifying bundle. The identifier inventory counts
    /// only bundles with verified identifiers, including repeats.
    private static func visitEmbeddedCode(in app: URL, fm: FileManager, accept: (URL) -> Bool) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let entries = fm.enumerator(at: app, includingPropertiesForKeys: Array(keys),
                                          options: [.skipsHiddenFiles], errorHandler: nil) else { return }
        var remaining = 256
        for case let entry as URL in entries {
            guard let values = try? entry.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true, values.isDirectory == true,
                  ownedEmbeddedCode(entry, in: app), accept(entry) else { continue }
            remaining -= 1
            if remaining == 0 { return }
        }
    }

    private static func ownedEmbeddedCode(_ url: URL, in appURL: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "appex", "xpc":
            return true
        case "app":
            let loginItems = appURL.appendingPathComponent(
                "Contents/Library/LoginItems", isDirectory: true).standardizedFileURL.path
            return url.standardizedFileURL.path.hasPrefix(loginItems + "/")
        default:
            return false
        }
    }

    private static let packageExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "webplugin",
        "prefpane", "qlgenerator", "mdimporter", "service", "saver",
        "colorpicker", "wdgt", "component", "vst", "vst3", "clap", "dpm",
        "aaxplugin", "dictionary", "action", "workflow", "mailbundle",
    ]

    private static func scanRoots(home: String) -> [URL] {
        var roots = [
            URL(fileURLWithPath: home + "/Library", isDirectory: true),
            URL(fileURLWithPath: "/Library", isDirectory: true),
            URL(fileURLWithPath: home + "/.config", isDirectory: true),
            URL(fileURLWithPath: home + "/.cache", isDirectory: true),
            URL(fileURLWithPath: home + "/.local/share", isDirectory: true),
            URL(fileURLWithPath: "/private/var/db/receipts", isDirectory: true),
            URL(fileURLWithPath: "/Users/Shared/Library", isDirectory: true),
        ]
        if let cache = darwinUserDirectory(_CS_DARWIN_USER_CACHE_DIR) { roots.append(cache) }
        if let temp = darwinUserDirectory(_CS_DARWIN_USER_TEMP_DIR) { roots.append(temp) }
        return roots.map(\.standardizedFileURL)
    }

    private static func spotlightRoots(home: String) -> [URL] {
        [
            URL(fileURLWithPath: home + "/Library", isDirectory: true),
            URL(fileURLWithPath: "/Library", isDirectory: true),
            URL(fileURLWithPath: "/Users/Shared/Library", isDirectory: true),
        ].map(\.standardizedFileURL)
    }

    private static func darwinUserDirectory(_ name: Int32) -> URL? {
        let length = confstr(name, nil, 0)
        guard length > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(name, &buffer, length) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true).standardizedFileURL
    }

    /// Drops exact duplicates and any path nested inside another already found.
    /// An exact match upgrades a related one already recorded at the same path.
    private static func dedupe(_ paths: [ScanCandidate]) -> [ScanCandidate] {
        // Index whole parent paths, so similarly named siblings never mask
        // each other and a related folder cannot swallow an exact child.
        func parents(of path: String) -> [String] {
            path.indices.compactMap { index in
                path[index] == "/" ? String(path[..<index]) : nil
            }
        }
        let ordered = paths.sorted { $0.url.path.count < $1.url.path.count }
            .map { ($0, $0.url.standardizedFileURL.path) }
        var protected = Set<String>()
        for (candidate, path) in ordered where candidate.confidence == .exact {
            protected.formUnion(parents(of: path))
        }

        var index: [String: Int] = [:]
        var rows: [ScanCandidate] = []
        for (candidate, path) in ordered {
            if candidate.confidence == .related && protected.contains(path) { continue }
            if let slot = index[path] {
                let checked = rows[slot].include || candidate.include
                if candidate.confidence == .exact && rows[slot].confidence != .exact {
                    rows[slot] = candidate
                }
                rows[slot].include = checked
            } else if !parents(of: path).contains(where: { index[$0] != nil }) {
                index[path] = rows.count
                rows.append(candidate)
            }
        }
        return rows
    }

    static func directorySize(of url: URL, fm: FileManager) -> Int64 {
        if UninstallerSupport.isSymbolicLink(url) { return fileSize(url) }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return fileSize(url) }

        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: url,
                                          includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey],
                                          options: [], errorHandler: nil) {
            for case let item as URL in enumerator {
                if UninstallerSupport.isSymbolicLink(item) {
                    continue
                }
                total += fileSize(item)
            }
        }
        return total
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
        return Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
    }
}
