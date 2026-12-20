// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rework scan coordination, metadata reads and update batches.

import AppKit
import Combine
import CoreServices

/// Finds which of the installed apps have a newer version waiting, in one
/// list, and updates the ones the person picks.
///
/// Managed apps can be updated in place or handed to the store. Other apps
/// are compared conservatively with a public online catalog and only opened,
/// leaving their own updater in control.
///
/// Nothing runs at rest. The scan happens when the person opens the list or
/// asks for it, and the background check only exists while its schedule is on.
final class AppUpdatesService: ObservableObject {
    static let shared = AppUpdatesService()

    @Published private(set) var items: [AppUpdatesSupport.Item] = []
    @Published private(set) var rules: [AppUpdatesSupport.UpdateRule] = []
    /// Latest scan, including skipped versions, so removing a rule needs no network work.
    private var allItems: [AppUpdatesSupport.Item] = []
    @Published private(set) var isChecking = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var nextCheck: Date?
    /// Rows the person ticked. New findings arrive ticked, so the common
    /// case is one click.
    @Published var selection: Set<String> = []
    /// False means package-managed apps cannot be updated from this list.
    @Published private(set) var packageManagerAvailable = false
    /// False means the online source failed, so an empty list is incomplete.
    @Published private(set) var onlineCatalogAvailable = true
    @Published private(set) var appStoreAvailable = true
    @Published private(set) var uncheckedAppNames: [String] = []
    /// Apps the catalog knows whose own version cannot be compared with it.
    /// They are named instead of listed, so nothing claims an update for them
    /// or implies they are current.
    @Published private(set) var uncomparableAppNames: [String] = []
    private var uncheckedApps = AppUpdatesSupport.ReportedApps()
    private var uncomparableApps = AppUpdatesSupport.ReportedApps()
    /// A check finished in THIS process. The time of the last check survives
    /// relaunches, but its findings do not, so nothing may claim the Mac is
    /// up to date until a scan has actually run here.
    @Published private(set) var hasCheckedThisSession = false
    @Published private(set) var lastError: String?

    private let workQueue = DispatchQueue(label: "com.yqsoftware.utilities.appupdates", qos: .utility)
    private lazy var lookupSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()
    private lazy var catalogSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.requestCachePolicy = .useProtocolCachePolicy
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var scanGeneration = 0
    private var sourceRefreshPending = false
    private var automaticCheckPending = false
    private var knownIDs = Set<String>()
    /// The person was sent elsewhere to finish an update, so the list is
    /// about to be wrong until it is read again.
    private var pendingUpdateHandoffs = Set<UUID>()
    var updateHandoffPending: Bool {
        !pendingUpdateHandoffs.isEmpty
    }

    private var onlineCatalogCache: (loadedAt: Date, entries: [AppUpdatesSupport.CatalogEntry])?
    /// Alive only while an upgrade this service started is running, so the
    /// list refreshes itself even when no window is on screen to notice.
    private var upgradeObserver: AnyCancellable?

    private init() {
        let stamp = UserDefaults.standard.double(forKey: DefaultsKey.appUpdatesLastCheck)
        lastCheck = stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
        rules = AppUpdatesSupport.decodedRules(
            UserDefaults.standard.string(forKey: DefaultsKey.appUpdatesRules))
    }

    // MARK: - Lifecycle

    var frequency: AppUpdatesSupport.CheckFrequency {
        AppUpdatesSupport.CheckFrequency.sanitized(
            UserDefaults.standard.string(forKey: DefaultsKey.appUpdatesCheckFrequency))
    }

    func syncWithPreferences() {
        reloadRules()
        guard AppFeature.appUpdates.isAvailable, frequency != .off else {
            stop()
            return
        }
        installWakeObserver()
        scheduleNext()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
        if nextCheck != nil { nextCheck = nil }
    }

    private func installWakeObserver() {
        guard wakeObserver == nil else { return }
        // A check that came due during sleep never fires its timer; waking up
        // recomputes and catches the miss.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.scheduleNext()
        }
    }

    private func scheduleNext() {
        guard let fireDate = AppUpdatesSupport.nextCheckDate(lastCheck: lastCheck,
                                                             frequency: frequency,
                                                             now: Date()) else { return }
        timer?.invalidate()
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            self?.check(automatic: true)
        }
        // One shot a day: a loose tolerance costs nothing and lets the system
        // group the wake-up with other work.
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if nextCheck != fireDate { nextCheck = fireDate }
    }

    // MARK: - Checking

    /// A source switch changes the answer. Let an in-flight scan finish its
    /// read, discard that answer and immediately run once with the new choice.
    func sourceSelectionDidChange() {
        if isChecking {
            sourceRefreshPending = true
        } else {
            check()
        }
    }

    /// Scans the enabled sources. `automatic` marks the background pass,
    /// which alone can post a notification and re-arm the schedule.
    func check(automatic: Bool = false) {
        guard AppFeature.appUpdates.isAvailable else { return }
        if isChecking {
            automaticCheckPending = automaticCheckPending || automatic
            return
        }
        let preferences = AppUpdatesSupport.CheckPreferences(UserDefaults.standard)
        reloadRules(preferences.rules)
        let excludedBundleIDs = AppUpdatesSupport.excludedBundleIDs(in: rules)
        isChecking = true
        lastError = nil
        scanGeneration += 1
        let generation = scanGeneration
        let country = Locale.current.region?.identifier
        let mayQuery = preferences.requestGuard(in: .standard) { AppFeature.appUpdates.isAvailable }
        workQueue.async { [weak self] in
            guard let self else { return }
            let apps = Self.scanInstalledApps(includePublisherFeeds: preferences.online,
                                              excludedBundleIDs: excludedBundleIDs)
            let packageResult: PackageResult
            if (preferences.packages || preferences.online) && mayQuery() {
                packageResult = self.packageManagerFindings(apps: apps, includeUpdates: preferences.packages,
                                                            mayQuery: mayQuery)
            } else {
                packageResult = PackageResult(items: [], coveredPaths: [], available: true,
                                              onlineCoverageAvailable: true)
            }
            // Store offers yield to actual package updates. The online check
            // yields to every app with an identified package owner.
            let store = preferences.store ? AppUpdatesSupport.appStoreCandidates(
                apps: apps, coveredPaths: Set(packageResult.items.compactMap(\.bundlePath))) : []
            let onlineCandidates = preferences.online ? AppUpdatesSupport.onlineCatalogCandidates(
                apps: apps, coveredPaths: packageResult.coveredPaths) : []
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let system = [os.majorVersion, os.minorVersion, os.patchVersion].map(String.init).joined(separator: ".")
            let group = DispatchGroup()
            var storeResult = SourceResult(items: [], available: true)
            var feedResult = storeResult
            var onlineResult = storeResult
            group.enter()
            self.storeFindings(for: store, country: country, mayQuery: mayQuery,
                               operatingSystemVersion: system) { reply in
                storeResult = reply
                group.leave()
            }
            if preferences.online {
                if packageResult.onlineCoverageAvailable {
                    group.enter()
                    self.publisherFindings(for: onlineCandidates, mayQuery: mayQuery,
                                           operatingSystemVersion: system) { reply in
                        feedResult = reply
                        group.leave()
                    }
                    group.enter()
                    self.onlineCatalogFindings(for: onlineCandidates, mayQuery: mayQuery,
                                               operatingSystemVersion: system, forceRefresh: !automatic) { reply in
                        onlineResult = reply
                        group.leave()
                    }
                } else {
                    onlineResult = SourceResult(items: [], available: false, uncheckedApps: onlineCandidates)
                }
            }
            group.notify(queue: self.workQueue) {
                let resolvedFeed = feedResult.resolvingCatalogFallback(
                    answeredBy: onlineResult, candidates: onlineCandidates)
                let unchecked = storeResult.uncheckedApps + resolvedFeed.uncheckedApps + onlineResult.uncheckedApps
                let uncheckedApps = AppUpdatesSupport.ReportedApps(unchecked, checkedPaths: resolvedFeed.checkedPaths)
                let uncomparableApps = AppUpdatesSupport.ReportedApps(onlineResult.uncomparableApps,
                                                                      checkedPaths: resolvedFeed.checkedPaths)
                DispatchQueue.main.async {
                    guard generation == self.scanGeneration else { return }
                    if !mayQuery() { self.sourceRefreshPending = true }
                    self.finishCheck(items: AppUpdatesSupport.merged(packageResult.items,
                                                                     storeResult.items,
                                                                     resolvedFeed.items,
                                                                     onlineResult.items.filter {
                                                                         !resolvedFeed.checkedPaths.contains($0.bundlePath ?? "")
                                                                     }),
                                     packageManagerAvailable: packageResult.available,
                                     onlineCatalogAvailable: onlineResult.available && resolvedFeed.available,
                                     appStoreAvailable: storeResult.available,
                                     uncheckedAppNames: AppUpdatesSupport.uncheckedAppNames(
                                        unchecked, checkedPaths: resolvedFeed.checkedPaths),
                                     uncomparableAppNames: onlineResult.uncomparableAppNames(coveredBy: resolvedFeed),
                                     uncheckedApps: uncheckedApps, uncomparableApps: uncomparableApps,
                                     automatic: automatic)
                }
            }
        }
    }

    private func finishCheck(items scannedItems: [AppUpdatesSupport.Item],
                             packageManagerAvailable available: Bool,
                             onlineCatalogAvailable catalogAvailable: Bool,
                             appStoreAvailable storeAvailable: Bool,
                             uncheckedAppNames: [String],
                             uncomparableAppNames: [String],
                             uncheckedApps: AppUpdatesSupport.ReportedApps,
                             uncomparableApps: AppUpdatesSupport.ReportedApps,
                             automatic: Bool) {
        // The feature can be switched off in the hub while a scan is in
        // flight; its findings belong to a surface that no longer exists.
        guard AppFeature.appUpdates.isAvailable else {
            isChecking = false
            sourceRefreshPending = false
            automaticCheckPending = false
            return
        }
        let shouldFinishAutomatically = automatic || automaticCheckPending
        automaticCheckPending = false
        if sourceRefreshPending {
            sourceRefreshPending = false
            isChecking = false
            check(automatic: shouldFinishAutomatically)
            return
        }
        allItems = scannedItems
        let newItems = AppUpdatesSupport.visibleItems(scannedItems, rules: rules)
        // Preserve earlier announcements only for IDs still visible. Count
        // rows separately since a scan can contain more than one copy.
        let visibleIDs = Set(newItems.map(\.id))
        let announced = Self.announcedIDs().intersection(visibleIDs)
        selection = AppUpdatesSupport.reconciledSelection(previous: selection, knownIDs: knownIDs, items: newItems)
        knownIDs = visibleIDs
        items = newItems
        packageManagerAvailable = available
        onlineCatalogAvailable = catalogAvailable
        appStoreAvailable = storeAvailable
        self.uncheckedAppNames = uncheckedAppNames
        self.uncomparableAppNames = uncomparableAppNames
        self.uncheckedApps = uncheckedApps
        self.uncomparableApps = uncomparableApps
        hasCheckedThisSession = true
        isChecking = false
        let now = Date()
        lastCheck = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: DefaultsKey.appUpdatesLastCheck)
        UserDefaults.standard.set(newItems.count, forKey: DefaultsKey.appUpdatesLastCount)
        guard shouldFinishAutomatically else {
            Self.saveAnnouncedIDs(announced)
            return
        }
        let fresh = newItems.lazy.filter { !announced.contains($0.id) }.count
        let notified = notifyIfWanted(freshCount: fresh, total: newItems.count)
        scheduleNext()
        Self.saveAnnouncedIDs(notified ? visibleIDs : announced)
    }

    /// Only the background pass speaks up, and only about apps the person has
    /// not been told about yet, so a Mac with one stubborn pending update
    /// stays quiet after the first notice. True when a notice went out.
    private func notifyIfWanted(freshCount: Int, total: Int) -> Bool {
        guard freshCount > 0,
              UserDefaults.standard.bool(forKey: DefaultsKey.appUpdatesNotify) else { return false }
        let strings = FeatureStrings.appUpdates(L10n.shared.language)
        let body = total == 1
            ? strings.notificationBodyOne
            : String(format: strings.notificationBodyFormat, "\(total)")
        Notifier.post(title: strings.pageTitle, body: body)
        return true
    }

    private static func announcedIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: DefaultsKey.appUpdatesNotifiedIDs) ?? [])
    }

    private static func saveAnnouncedIDs(_ ids: Set<String>) {
        UserDefaults.standard.set(ids.sorted(), forKey: DefaultsKey.appUpdatesNotifiedIDs)
    }

    // MARK: - Package manager source

    private struct PackageResult {
        let items: [AppUpdatesSupport.Item]
        let coveredPaths: Set<String>
        let available: Bool
        let onlineCoverageAvailable: Bool
    }

    private func packageManagerFindings(apps: [AppUpdatesSupport.InstalledApp],
                                        includeUpdates: Bool, mayQuery: () -> Bool) -> PackageResult {
        let files = FileManager.default
        guard let brew = HomebrewCommandBuilder.candidatePaths.first(where: { files.isExecutableFile(atPath: $0) })
        else {
            return PackageResult(items: [], coveredPaths: [], available: !includeUpdates, onlineCoverageAvailable: true)
        }

        let listing = Self.runCommand(HomebrewCommandBuilder.installed(brewPath: brew),
                                      environment: HomebrewEnvironment.forBrew)
        let listed = listing.status == 0
        let records = listed ? (try? HomebrewParser.parseInstalledCaskRecords(listing.output)) ?? [] : []
        let inventory = AppUpdatesSupport.PackageInventory(installed: records, apps: apps)
        let paths = inventory.coveredPaths
        func result(_ offers: [AppUpdatesSupport.Item] = []) -> PackageResult {
            PackageResult(items: offers, coveredPaths: paths, available: true, onlineCoverageAvailable: listed)
        }
        guard includeUpdates && mayQuery() else { return result() }
        let report = Self.runCommand(HomebrewCommandBuilder.outdatedCasksIncludingSelfUpdating(brewPath: brew),
                                     environment: HomebrewEnvironment.forBrew)
        if let failure = [report, listing].first(where: { $0.status != 0 }) {
            let message = HomebrewProgressParser.visibleError(from: failure.output)
            DispatchQueue.main.async { [weak self] in self?.lastError = message.isEmpty ? nil : message }
            return result()
        }
        let outdated = (try? HomebrewParser.parseOutdatedCommandOutput(report.output)) ?? [:]
        return result(inventory.updates(outdated: Array(outdated.values), ignoredTokens: Self.ownPackageTokens))
    }

    // MARK: - App Store source

    private func storeFindings(for candidates: [AppUpdatesSupport.InstalledApp],
                               country: String?,
                               mayQuery: @escaping () -> Bool,
                               operatingSystemVersion: String,
                               completion: @escaping (SourceResult) -> Void) {
        func finish(_ entries: [String: AppUpdatesSupport.StoreEntry]) {
            let updates = AppUpdatesSupport.appStoreUpdates(apps: candidates, storeVersions: entries,
                                                           operatingSystemVersion: operatingSystemVersion)
            let complete = AppUpdatesSupport.hasStoreCoverage(bundleIDs: candidates.map(\.bundleID), entries: entries)
            let missing = complete ? [] : candidates.filter { entries[$0.bundleID] == nil }
            completion(SourceResult(items: updates, available: complete, uncheckedApps: missing))
        }

        storeEntries(for: candidates, country: country, preferStoreIDs: true, mayQuery: mayQuery) { primary in
            // Only apps looked up by store ID have a second route. Keep the
            // Mac-specific answer if a fallback reply also lists that bundle.
            let retry = candidates.filter { $0.storeID != nil && primary[$0.bundleID] == nil }
            guard !retry.isEmpty else { return finish(primary) }
            self.storeEntries(for: retry, country: country, preferStoreIDs: false, mayQuery: mayQuery) { other in
                finish(other.merging(primary) { _, mac in mac })
            }
        }
    }

    private func storeEntries(for candidates: [AppUpdatesSupport.InstalledApp],
                              country: String?, preferStoreIDs: Bool,
                              mayQuery: () -> Bool,
                              completion: @escaping ([String: AppUpdatesSupport.StoreEntry]) -> Void) {
        guard !candidates.isEmpty else { return completion([:]) }
        let pending = DispatchGroup()
        let replies = StoreReplies()
        let groups = Dictionary(grouping: candidates) { preferStoreIDs && $0.storeID != nil }
        for (byID, apps) in groups {
            var remaining = apps[...]
            while !remaining.isEmpty {
                let batch = remaining.prefix(AppUpdatesSupport.storeLookupBatchSize)
                remaining = remaining.dropFirst(batch.count)
                let address = byID
                    ? AppUpdatesSupport.storeIDLookupURL(ids: batch.compactMap(\.storeID), country: country)
                    : AppUpdatesSupport.storeLookupURL(bundleIDs: batch.map(\.bundleID), country: country)
                guard let address else { continue }
                guard mayQuery() else { break }
                pending.enter()
                lookupSession.dataTask(with: address) { data, response, error in
                    let status = (response as? HTTPURLResponse)?.statusCode
                    let parse = byID ? AppUpdatesSupport.storeMetadataResponse : AppUpdatesSupport.storeLookupResponse
                    replies.add(parse(error == nil ? data : nil, status))
                    pending.leave()
                }.resume()
            }
        }
        pending.notify(queue: workQueue) { completion(replies.entries) }
    }

    private final class StoreReplies {
        private let lock = NSLock()
        private(set) var entries: [String: AppUpdatesSupport.StoreEntry] = [:]

        func add(_ batch: [String: AppUpdatesSupport.StoreEntry]) {
            lock.withLock { entries.merge(batch) { _, latest in latest } }
        }
    }

    // MARK: - Online catalog source

    private struct SourceResult {
        let items: [AppUpdatesSupport.Item]
        let available: Bool
        var checkedPaths: Set<String> = []
        var uncheckedApps: [AppUpdatesSupport.InstalledApp] = []
        var catalogFallbackPaths: Set<String> = []
        var uncomparableApps: [AppUpdatesSupport.InstalledApp] = []

        /// A catalog match whose version cannot be compared still answers for
        /// a missing feed; that app is named for its version instead.
        var answeredPaths: Set<String> { checkedPaths.union(uncomparableApps.map(\.path)) }

        func resolvingCatalogFallback(checkedPaths catalogPaths: Set<String>,
                                      candidates: [AppUpdatesSupport.InstalledApp]) -> SourceResult {
            let missing = catalogFallbackPaths.subtracting(catalogPaths)
            return SourceResult(items: items, available: available && missing.isEmpty,
                                checkedPaths: checkedPaths,
                                uncheckedApps: uncheckedApps + candidates.filter { missing.contains($0.path) })
        }

        /// The feeds, with a missing one answered by whatever the catalog
        /// found for that app, compared or only named.
        func resolvingCatalogFallback(answeredBy catalog: SourceResult,
                                      candidates: [AppUpdatesSupport.InstalledApp]) -> SourceResult {
            resolvingCatalogFallback(checkedPaths: catalog.answeredPaths, candidates: candidates)
        }

        /// The catalog's uncompared apps, less those their own feed compared.
        func uncomparableAppNames(coveredBy feeds: SourceResult) -> [String] {
            AppUpdatesSupport.uncheckedAppNames(uncomparableApps, checkedPaths: feeds.checkedPaths)
        }
    }

    private static let onlineCatalogCacheLifetime: TimeInterval = 60 * 60

    private func publisherFindings(for candidates: [AppUpdatesSupport.InstalledApp],
                                   mayQuery: @escaping () -> Bool = { true },
                                   operatingSystemVersion: String,
                                   completion: @escaping (SourceResult) -> Void) {
        let feeds = Dictionary(grouping: candidates.compactMap { app in
            app.updateFeed.map { (feed: $0, app: app) }
        }, by: \.feed).map { (feed: $0.key, apps: $0.value.map(\.app)) }
        var accumulated = AppUpdateFeedSupport.Findings()
        let deadline = Date().addingTimeInterval(60)
        var kernelBytes = [CChar](repeating: 0, count: 256)
        var kernelSize = kernelBytes.count
        let kernelVersion = sysctlbyname("kern.osrelease", &kernelBytes, &kernelSize, nil, 0) == 0
            ? String(cString: kernelBytes) : ""
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif

        // Only the serial work queue advances a batch or merges a response.
        func checkBatch(_ remaining: ArraySlice<(feed: AppUpdateFeedSupport.Feed,
                                                  apps: [AppUpdatesSupport.InstalledApp])>) {
            guard !remaining.isEmpty, Date() < deadline, mayQuery() else {
                for group in remaining { accumulated.uncheckedPaths.formUnion(group.apps.map(\.path)) }
                completion(SourceResult(
                    items: accumulated.items, available: remaining.isEmpty && accumulated.complete,
                    checkedPaths: accumulated.checkedPaths,
                    uncheckedApps: candidates.filter { accumulated.uncheckedPaths.contains($0.path) },
                    catalogFallbackPaths: accumulated.catalogFallbackPaths))
                return
            }

            let batch = remaining.prefix(4)
            let waiting = DispatchGroup()
            for (feed, apps) in batch {
                guard mayQuery() else { break }
                waiting.enter()
                AppUpdateFeedLoader.load(feed.url) { response in
                    self.workQueue.async {
                        let answer = AppUpdateFeedSupport.findings(
                            loadResult: response, format: feed.format, apps: apps,
                            operatingSystemVersion: operatingSystemVersion,
                            kernelVersion: kernelVersion, architecture: architecture)
                        accumulated.items += answer.items
                        accumulated.checkedPaths.formUnion(answer.checkedPaths)
                        accumulated.uncheckedPaths.formUnion(answer.uncheckedPaths)
                        accumulated.catalogFallbackPaths.formUnion(answer.catalogFallbackPaths)
                        if !answer.complete { accumulated.complete = false }
                        waiting.leave()
                    }
                }
            }
            waiting.notify(queue: self.workQueue) { checkBatch(remaining.dropFirst(batch.count)) }
        }
        checkBatch(feeds[...])
    }

    private func onlineCatalogFindings(for candidates: [AppUpdatesSupport.InstalledApp],
                                       mayQuery: @escaping () -> Bool = { true },
                                       operatingSystemVersion: String,
                                       forceRefresh: Bool,
                                       completion: @escaping (SourceResult) -> Void) {
        guard !candidates.isEmpty, mayQuery() else {
            completion(SourceResult(items: [], available: true))
            return
        }

        let now = Date()
        if !forceRefresh, let saved = onlineCatalogCache,
           (0..<Self.onlineCatalogCacheLifetime).contains(now.timeIntervalSince(saved.loadedAt)) {
            return completion(onlineResult(candidates: candidates, catalog: saved.entries,
                                           operatingSystemVersion: operatingSystemVersion))
        }

        var request = URLRequest(url: AppUpdatesSupport.onlineCatalogURL)
        if forceRefresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        catalogSession.dataTask(with: request) { [weak self] bytes, response, _ in
            guard let self else { return }
            let status = (response as? HTTPURLResponse)?.statusCode
            self.workQueue.async {
                let catalog = mayQuery() ? AppUpdatesSupport.parseOnlineCatalogResponse(bytes, statusCode: status) : nil
                switch catalog {
                case nil:
                    completion(SourceResult(items: [], available: false, uncheckedApps: candidates))
                case let entries?:
                    self.onlineCatalogCache = (Date(), entries)
                    completion(self.onlineResult(candidates: candidates, catalog: entries,
                                                 operatingSystemVersion: operatingSystemVersion))
                }
            }
        }.resume()
    }

    private func onlineResult(candidates: [AppUpdatesSupport.InstalledApp],
                              catalog: [AppUpdatesSupport.CatalogEntry],
                              operatingSystemVersion: String) -> SourceResult {
        let findings = AppUpdatesSupport.onlineCatalogFindings(
            apps: candidates, catalog: catalog,
            operatingSystemVersion: operatingSystemVersion,
            ignoredTokens: Self.ownPackageTokens)
        return SourceResult(items: findings.items, available: true,
                            checkedPaths: findings.checkedPaths,
                            uncomparableApps: findings.uncomparableApps)
    }

    // MARK: - Update rules

    func skipVersion(_ item: AppUpdatesSupport.Item) {
        guard !AppUpdatesSupport.isUncomparable(item.latestVersion) else { return }
        setRule(for: item, version: item.latestVersion)
    }

    func excludeApp(_ item: AppUpdatesSupport.Item) {
        setRule(for: item, version: nil)
    }

    /// Excludes an app straight from its bundle, so one that is not in the list
    /// (up to date, or never matched by a source) can still be left out.
    func addExclusion(appAt url: URL) {
        guard !isChecking,
              let app = Self.scannedApp(at: url, includePublisherFeeds: false) else { return }
        storeRule(bundleID: app.bundleID, name: app.name, version: nil)
    }

    private func setRule(for item: AppUpdatesSupport.Item, version: String?) {
        guard !isChecking, let bundleID = item.bundleID, items.contains(item) else { return }
        storeRule(bundleID: bundleID, name: item.name, version: version)
    }

    private func storeRule(bundleID: String, name: String, version: String?) {
        // Same shape `decodedRules` accepts, so a rule saved now survives a reload.
        guard !bundleID.isEmpty, bundleID.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              !bundleID.contains("/"),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let rule = AppUpdatesSupport.UpdateRule(bundleID: bundleID, name: name, version: version)
        saveRules(rules.filter { $0.bundleID != bundleID } + [rule])
    }

    func removeRule(_ rule: AppUpdatesSupport.UpdateRule) {
        guard !isChecking, rules.contains(rule) else { return }
        saveRules(rules.filter { $0.id != rule.id })
        // An excluded app was not queried in later scans. Do not invent a current
        // result or launch a full scan just to remove its rule; Check now remains available.
        if rule.version == nil { hasCheckedThisSession = false }
    }

    private func saveRules(_ newRules: [AppUpdatesSupport.UpdateRule]) {
        guard let raw = AppUpdatesSupport.encodedRules(newRules) else { return }
        rules = newRules
        UserDefaults.standard.set(raw, forKey: DefaultsKey.appUpdatesRules)
        applyRules()
    }

    /// Settings restore and reset use the same preference as the panel.
    private func reloadRules(_ raw: String? = UserDefaults.standard.string(forKey: DefaultsKey.appUpdatesRules)) {
        let restored = AppUpdatesSupport.decodedRules(raw)
        guard restored != rules else { return }
        rules = restored
        hasCheckedThisSession = false
        if isChecking { sourceRefreshPending = true }
        applyRules()
    }

    private func applyRules() {
        let excluded = AppUpdatesSupport.excludedBundleIDs(in: rules)
        if !excluded.isEmpty {
            uncheckedAppNames = uncheckedApps.visible(uncheckedAppNames, excluding: excluded)
            uncomparableAppNames = uncomparableApps.visible(uncomparableAppNames, excluding: excluded)
        }
        let visible = AppUpdatesSupport.visibleItems(allItems, rules: rules)
        selection = AppUpdatesSupport.reconciledSelection(previous: selection,
                                                          knownIDs: knownIDs, items: visible)
        knownIDs = Set(visible.map(\.id))
        items = visible
        UserDefaults.standard.set(visible.count, forKey: DefaultsKey.appUpdatesLastCount)
        Self.saveAnnouncedIDs(Self.announcedIDs().intersection(knownIDs))
    }

    // MARK: - Acting on the list

    var selectedCount: Int { selection.count }
    var selectableCount: Int { items.filter(\.isSelectable).count }

    func selectAll() {
        selection = Set(items.filter(\.isSelectable).map(\.id))
    }

    func selectNone() {
        selection = []
    }

    func toggle(_ item: AppUpdatesSupport.Item) {
        guard item.isSelectable, items.contains(item) else { return }
        if selection.contains(item.id) {
            selection.remove(item.id)
        } else {
            selection.insert(item.id)
        }
    }

    /// Updates what the person ticked: the package manager installs its share
    /// in one command, and the store apps hand off to the App Store, which is
    /// as far as any app can go there.
    func updateSelected() {
        let tokens = AppUpdatesSupport.tokens(in: items, selection: selection)
        if !tokens.isEmpty {
            startUpgrade(tokens)
        }
        if let page = AppUpdatesSupport.singleStorePage(in: items, selection: selection),
           let url = URL(string: page) {
            handOff(url)
        } else if AppUpdatesSupport.hasStoreSelection(in: items, selection: selection) {
            openAppStoreUpdates()
        }
    }

    func update(_ item: AppUpdatesSupport.Item) {
        // Validate the complete row so a stale click cannot update a newer scan.
        guard items.contains(item) else { return }
        let destination: URL
        switch item.source {
        case .packageManager:
            guard let token = item.token else { return }
            return startUpgrade([token])
        case .appStore:
            guard let page = item.storePage.flatMap(URL.init(string:)) else { return openAppStoreUpdates() }
            destination = page
        case .onlineCatalog:
            guard let path = item.bundlePath else { return }
            destination = URL(fileURLWithPath: path)
        }
        handOff(destination)
    }

    func openAppStoreUpdates() {
        guard let url = URL(string: "macappstore://showUpdatesPage") else { return }
        handOff(url)
    }

    /// The destination installs its own update, so open it and tell the truth
    /// again the moment the person is back. Opening runs off the main thread,
    /// since launching a large app can take a while.
    private func handOff(_ url: URL) {
        let request = UUID()
        pendingUpdateHandoffs.insert(request)
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            guard error != nil else { return }
            DispatchQueue.main.async { self?.pendingUpdateHandoffs.remove(request) }
        }
    }

    /// Watches the upgrade to its end and re-reads the list, so a row leaves
    /// on its own instead of waiting for someone to press Check now. The
    /// observer lives only for that one operation.
    private func startUpgrade(_ tokens: [String]) {
        upgradeObserver = HomebrewManager.shared.$operationStatus
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let status, status.result != .running else { return }
                self?.upgradeObserver = nil
                guard status.result == .succeeded else { return }
                self?.check()
            }
        HomebrewManager.shared.upgradeCasks(tokens)
    }

    func reveal(_ item: AppUpdatesSupport.Item) {
        guard let path = item.bundlePath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// After a package upgrade finishes the list is stale, so it re-checks
    /// without touching the schedule.
    func refreshAfterUpgrade() {
        check()
    }

    /// What a surface calls when it appears. It scans again when the answer
    /// could have changed behind the app's back: nothing read yet in this
    /// process, an update just finished elsewhere, or the last answer is
    /// simply old. Otherwise reopening the panel costs nothing.
    func checkIfNeeded() {
        reloadRules()
        guard AppUpdatesSupport.shouldRecheck(hasCheckedThisSession: hasCheckedThisSession,
                                              handoffPending: updateHandoffPending,
                                              lastCheck: lastCheck,
                                              now: Date()) else { return }
        check()
    }

    /// Called when the app comes back to the front. Returning from an updater
    /// is the moment the list is most likely to be stale, and the window the
    /// person left behind is buried because this app has no Dock icon.
    func applicationBecameActive() {
        guard updateHandoffPending else { return }
        checkIfNeeded()
    }

    /// True while the app should reopen the window the update hand-off left
    /// behind. Reading it clears the flag, so the window is restored once.
    func consumeUpdateHandoffReturn() -> Bool {
        guard updateHandoffPending else { return false }
        pendingUpdateHandoffs.removeAll()
        return true
    }

    // MARK: - Scanning the Applications folders

    /// Reads the normal Applications folders plus shallow app results from
    /// Spotlight in the user's home, all off the main thread.
    private static func scanInstalledApps(includePublisherFeeds: Bool,
                                          excludedBundleIDs: Set<String>) -> [AppUpdatesSupport.InstalledApp] {
        InstalledApps.applicationScanPaths(
            folderPaths: folderApplicationPaths(),
            spotlightPaths: spotlightApplicationPaths(),
            homeDirectory: NSHomeDirectory()
        ).compactMap {
            scannedApp(at: URL(fileURLWithPath: $0), includePublisherFeeds: includePublisherFeeds,
                       excludedBundleIDs: excludedBundleIDs)
        }
    }

    private static func folderApplicationPaths() -> [String] {
        let system = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let user = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications", isDirectory: true)
        return applicationPaths(in: [system, user])
    }

    private static func applicationPaths(in roots: [URL]) -> [String] {
        let files = FileManager.default
        return roots.reduce(into: []) { paths, root in
            guard files.fileExists(atPath: root.path),
                  let entries = files.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsPackageDescendants]) else { return }
            // Keep the enumerator's order. Spotlight merging and deduplication happen later.
            paths.append(contentsOf: entries.lazy.compactMap { entry -> String? in
                guard let url = entry as? URL, url.pathExtension == "app" else { return nil }
                return url.path
            })
        }
    }

    private static func spotlightApplicationPaths() -> [String] {
        let command = HomebrewCommand(
            executable: "/usr/bin/mdfind",
            arguments: ["-onlyin", NSHomeDirectory(),
                        "kMDItemContentType == 'com.apple.application-bundle'"])
        let result = runCommand(command)
        guard result.status == 0 else { return [] }
        return result.output.split(separator: "\n").map(String.init)
    }

    private static func scannedApp(at url: URL, includePublisherFeeds: Bool,
                                   excludedBundleIDs: Set<String> = []) -> AppUpdatesSupport.InstalledApp? {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let files = FileManager.default
        guard let bytes = try? Data(contentsOf: contents.appendingPathComponent("Info.plist")),
              let attributes = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
              let bundleID = attributes["CFBundleIdentifier"] as? String, !isOwnBundle(bundleID)
        else { return nil }
        let version = (attributes["CFBundleShortVersionString"] as? String)
            ?? (attributes["CFBundleVersion"] as? String) ?? ""
        let title = attributes["CFBundleDisplayName"] as? String
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        let hasReceipt = files.fileExists(atPath: contents.appendingPathComponent("_MASReceipt/receipt").path)
        if excludedBundleIDs.contains(bundleID) {
            return .init(name: name, bundleID: bundleID, path: url.standardizedFileURL.path,
                         version: version, isFromAppStore: hasReceipt, isExcluded: true)
        }

        func resource(_ name: String, limit: Int) -> URL? {
            let file = contents.appendingPathComponent("Resources/" + name)
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= limit else { return nil }
            return file
        }
        var storeID: String?
        var updateFeed: AppUpdateFeedSupport.Feed?
        if hasReceipt {
            if let metadata = MDItemCreate(nil, url.path as CFString) {
                let number = MDItemCopyAttribute(metadata, "kMDItemAppStoreAdamID" as CFString) as? NSNumber
                storeID = number?.stringValue
            }
        } else if includePublisherFeeds {
            let text = resource("app-update.yml", limit: 65_536).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            updateFeed = AppUpdateFeedSupport.feed(info: attributes, configuration: text)
        }
        let file = resource("app/product.json", limit: 262_144).flatMap { try? Data(contentsOf: $0) }
        let product = AppUpdatesSupport.productRelease(file)
        return AppUpdatesSupport.InstalledApp(name: name,
                                              bundleID: bundleID,
                                              path: url.standardizedFileURL.path,
                                              version: product?.version ?? version,
                                              isFromAppStore: hasReceipt,
                                              buildVersion: product?.build ?? attributes["CFBundleVersion"] as? String ?? "",
                                              storeID: storeID,
                                              updateFeed: updateFeed)
    }

    /// This app never lists itself: it has its own updater, and letting the
    /// package manager replace a running bundle is exactly what that updater
    /// exists to do safely.
    private static func isOwnBundle(_ bundleID: String) -> Bool {
        bundleID == Bundle.main.bundleIdentifier || bundleID.hasPrefix("com.yqsoftware.utilities")
    }

    private static let ownPackageTokens: Set<String> = ["orbit", "orbitutilities", "orbit-utilities", "yqutilities", "yqutilities@beta", "yqutilities-beta"]

    /// The package manager refreshes its own catalog on the way, which can sit
    /// on a slow network. A ceiling keeps a stalled command from leaving the
    /// check spinning for the rest of the session; the next check simply tries
    /// again.
    private static let commandTimeout: TimeInterval = 120
    private static let commandOutputLimit = 32 * 1_024 * 1_024

    private static func runCommand(_ command: HomebrewCommand,
                                   environment: [String: String]? = nil) -> (status: Int32, output: String) {
        let result = BoundedProcessRunner.run(command.executable, command.arguments,
                                              timeout: commandTimeout,
                                              maxOutputBytes: commandOutputLimit,
                                              environment: environment)
        return (result.status, String(decoding: result.output, as: UTF8.self))
    }
}
