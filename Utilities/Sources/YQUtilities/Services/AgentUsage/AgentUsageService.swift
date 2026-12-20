// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Unify log refresh decisions, watcher updates and queue teardown.
// YQ Software Solutions modification 2026-12-20 — Separate archive preparation, network transitions and alert decisions.

import Combine
import Foundation
import Network

/// Reads Claude Code, Codex and GitHub Copilot usage from local session logs, and
/// OpenCode usage from its database, while the AI section is on, along with
/// the plan limits the Claude app saves. The files are read where they are,
/// incrementally, and nothing is copied or sent: only counters are kept, in
/// memory and in the app's private folder so the next launch reads only what
/// the agents wrote meanwhile. OpenCode's stay in memory only, and its
/// database is read again at each launch. Claude Code checks account-wide
/// limits through its own CLI, including use on other machines. The public
/// price list is fetched only when the person keeps prices up to date.
///
/// Reading happens on a private queue; the main thread and that queue hand
/// work to each other asynchronously, except that a stop waits for progress
/// to be saved. The queue never waits for the main thread.
final class AgentUsageService: ObservableObject {
    static let shared = AgentUsageService()

    @Published private(set) var snapshot = AgentUsageSnapshot()
    /// When the Claude app last saved the plan's limits; nil when it never has.
    @Published private(set) var claudeAppChecked: Date?
    @Published private(set) var claudeAccountChecking = false
    @Published private(set) var claudeAccountFailure: AgentClaudeServer.Failure?
    @Published private(set) var claudeProfile = ClaudeAccountProfile()
    @Published private(set) var claudeAccountIdentity: ClaudeAccountProfile.Identity?
    /// The day of the price list in use.
    @Published private(set) var pricesUpdated: Date?
    let events = PassthroughSubject<AgentUsageEvent, Never>()

    /// The history the island can show: thirteen weeks for the activity map.
    static let horizon = AgentUsageSnapshot.historyDuration
    private static let tick: TimeInterval = 30
    /// File events report a written file only once it closes, and some
    /// agents keep their log open for the whole session: logs written in the
    /// last half hour, or holding a turn, are checked this often instead.
    private static let poll: TimeInterval = 2
    private static let pollWindow: TimeInterval = 30 * 60
    /// Coalesce a live log's bursts into one history and display update.
    private static let publishDelay: TimeInterval = 1
    /// How often progress is saved while agents write, besides on quit and
    /// pause; a launch after a crash reads again only what came after.
    private static let saveInterval: TimeInterval = 5 * 60

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.agent-usage", qos: .utility, autoreleaseFrequency: .workItem)
    private let home = FileManager.default.homeDirectoryForCurrentUser

    /// Lets a stop end a first read that is still going on the queue.
    private final class Cancellation {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    // Main thread.
    private var running = false
    /// Reading waits while the island is away; what was read stays.
    private var paused = false
    private var session = 0
    private var cancellation = Cancellation()
    private var timer: Timer?
    private var providers: [AgentProvider] = []
    private var pricesInFlight = false
    private var pricesAttempted = Date.distantPast
    private var pricesFailed = false
    /// When the list on disk was downloaded; nil until the queue has looked.
    private var pricesSaved: Date?
    private let claudeAccountQueue = DispatchQueue(label: "com.yqsoftware.utilities.claude-limits", qos: .utility)
    private var claudeAccountRequest: AgentClaudeServer.Request?
    private var claudeAccountAttempted = Date.distantPast
    /// Checks in a row that Claude Code did not answer, counted again from
    /// zero once the Mac is back online.
    private var claudeAccountUnreachable = 0
    /// Whether the Mac has a network, as the reading queue last heard.
    private var online = true
    /// The AI page is on the island, which asks Claude Code more often.
    private var pageVisible = false

    // Confined to `queue`.
    private var readerSession = -1
    private var readerCancellation: Cancellation?
    private var enabled: Set<AgentProvider> = []
    private var store = AgentUsageStore()
    private var cursors: [String: AgentLogCursor] = [:]
    private var watcher: AgentLogWatcher?
    private var watchedRoots: [AgentLogRoot] = []
    private var poller: DispatchSourceTimer?
    private var polling = false
    private var network: NWPathMonitor?
    /// When the Mac lost its network, and the uptime then, which leaves out
    /// sleep; nil while it has one.
    private var offlineSince: (date: Date, uptime: TimeInterval)?
    private var publishScheduled = false
    /// The last snapshot handed over, to tell when time alone changes it.
    private var published = AgentUsageSnapshot()
    private var claudePlan: AgentPlan? { claudeProfileReading.plan }
    /// The organization Claude Code signs in to, when its profile says.
    private var claudeOrganization: String? { claudeIdentity?.organization }
    private var claudeIdentity: ClaudeAccountProfile.Identity? { claudeProfileReading.identity }
    private var readerClaudeProfile = ClaudeAccountProfile()
    private var claudeProfileReading = ClaudeAccountProfile.Reading()
    private var claudeAppHistory: AgentClaudeAppUsage.History?
    private var claudeAppSamples: [AgentClaudeAppUsage.Sample] { claudeAppHistory?.samples ?? [] }
    private var claudeAccountLimits: AgentLimits?
    private var shippedPrices: AgentPriceList?
    private var previousLimits: [AgentProvider: AgentLimits] = [:]
    /// Warned windows, each waiting for its renewal.
    private var warned: [String: (provider: AgentProvider, window: AgentLimitWindow)] = [:]
    private var budgetDay: Date?
    private var lastRootCheck = Date.distantPast
    /// Tells whether reading moved on since progress was last saved.
    /// Nil until this reading saved or resumed progress: the first save
    /// always replaces what is on disk, which may hold agents now off.
    private var savedMark: Int?
    private var lastSave = Date.distantPast

    private init() {}

    func syncWithPreferences() {
        CodexProfileLimitsService.shared.synchronize()
        guard NotchAgentSupport.isEnabled() else {
            stop()
            return
        }

        let requested = NotchAgentSupport.providers()
        let profile = ClaudeAccountProfile.selected()
        let showingPage = pageVisible
        if running && (providers != requested || claudeProfile != profile) {
            // The archive belongs to the old log selection. Independent Codex
            // checks and the page's refresh cadence survive the restart.
            stop(keepingProgress: false, pausingAccounts: false)
        }
        if claudeProfile != profile { claudeProfile = profile }
        pageVisible = showingPage

        if running {
            if paused { resume() }
        } else {
            beginReading(requested, profile: profile)
        }
        syncPrices()
        refreshClaudeLimits()
    }

    private func beginReading(_ selection: [AgentProvider], profile: ClaudeAccountProfile) {
        running = true
        session += 1
        cancellation = Cancellation()
        providers = selection
        start(session: session, providers: Set(selection), cancellation: cancellation, claudeProfile: profile)
    }

    /// Stops reading while the island is away, as with the display asleep or
    /// the Mac locked, and keeps what was read: reading every log again on the
    /// way back costs far more than the pause saves.
    func pause() {
        CodexProfileLimitsService.shared.pause()
        // A page torn down with the island never reports leaving, so the
        // minute cadence would outlive it.
        pageVisible = false
        guard running, !paused else { return }
        paused = true
        cancelClaudeLimits()
        stopTimer()
        queue.async { [self] in
            stopReading()
            saveProgress()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // Only the serial reader owns the watcher and fast timer.
    private func stopReading() {
        poller?.cancel()
        poller = nil
        watcher?.stop()
    }

    /// Reads what the agents wrote meanwhile, from where each log stopped.
    private func resume() {
        paused = false
        startTimer()
        queue.async { [self] in
            guard readerSession >= 0 else { return }
            readClaudePlan()
            readClaudeApp(now: Date())
            watch(AgentLogRoot.all(home: home, claudeProfile: readerClaudeProfile, providers: enabled))
            filesChanged([], rescan: true)
            startPolling()
            // Time went by meanwhile: a window or the day may have moved on.
            schedulePublish()
        }
    }

    func stop(keepingProgress keeps: Bool = true, pausingAccounts: Bool = true) {
        if pausingAccounts { CodexProfileLimitsService.shared.pause() }
        pageVisible = false
        // A first read still going stops at its next chunk, so the wait
        // below is short.
        if running { cancellation.cancel() }
        settleArchive(keeping: keeps && NotchAgentSupport.isEnabled())
        guard running else { return }
        running = false
        cancelClaudeLimits()
        claudeAccountAttempted = .distantPast
        claudeAccountFailure = nil
        claudeAccountUnreachable = 0
        online = true
        paused = false
        session += 1
        stopTimer()
        providers = []
        pricesInFlight = false
        pricesSaved = nil
        snapshot = AgentUsageSnapshot()
        claudeAppChecked = nil
        claudeAccountIdentity = nil
        queue.async { [self] in
            readerSession = -1
            readerCancellation = nil
            stopReading()
            watcher = nil
            watchedRoots = []
            network?.cancel()
            network = nil
            offlineSince = nil
            store = AgentUsageStore()
            cursors.removeAll()
            published = AgentUsageSnapshot()
            previousLimits.removeAll()
            warned.removeAll()
            budgetDay = nil
            claudeProfileReading = ClaudeAccountProfile.Reading()
            claudeAppHistory = nil
            claudeAccountLimits = nil
            savedMark = nil
            lastSave = .distantPast
        }
    }

    /// Limits an agent read from the account on request, newer than its
    /// logs until it writes again: after a banked reset, right away.
    func noteLimits(_ reading: AgentLimits) {
        guard running else { return }
        queue.async { [self] in
            guard readerSession >= 0, enabled.contains(reading.provider) else { return }
            store.updateLimits(reading)
            checkLimits()
            schedulePublish()
        }
    }

    /// Reads local fallbacks immediately and asks Claude for fresh account
    /// limits. A Settings preview reads too, without counting as the page.
    func pageDidAppear(preview: Bool = false) {
        if !preview { pageVisible = true }
        guard running else { return }
        refreshClaudeLimits(pageShows: true)
        queue.async { [self] in
            guard readerSession >= 0 else { return }
            readClaudePlan()
            readClaudeApp(now: Date())
            checkLimits()
            publish()
        }
    }

    func pageDidDisappear() {
        pageVisible = false
    }

    /// A deliberate retry after choosing or signing in to an account.
    func checkClaudeAccount() {
        guard running, !paused, claudeAccountRequest == nil else { return }
        claudeAccountAttempted = .distantPast
        refreshClaudeLimits(pageShows: true)
    }

    // MARK: Reading

    private func startTimer() {
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in self?.tickTimer() }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func start(session: Int, providers: Set<AgentProvider>, cancellation: Cancellation,
                       claudeProfile: ClaudeAccountProfile = ClaudeAccountProfile()) {
        startTimer()
        queue.async { [self] in
            readerSession = session
            readerCancellation = cancellation
            enabled = providers
            readerClaudeProfile = claudeProfile
            store = AgentUsageStore()
            cursors.removeAll()
            // Prices first, so the first read is already priced.
            loadPrices()
            // Keep the loading state until all initial history has been read.
            let horizon = Date().addingTimeInterval(-Self.horizon)
            let roots = AgentLogRoot.all(home: home, claudeProfile: claudeProfile, providers: providers)
            let files = AgentLogReader.discover(roots, since: horizon)
            let cursorRoot = roots.first(where: { $0.provider == .cursor })?.url
            let active = { !cancellation.isCancelled }
            if let archive = AgentUsageArchive.load(), archive.providers == providers {
                let paths = Set(files.lazy.map(\.path))
                guard let checkpoint = AgentUsageArchive.resume(archive, logs: paths, since: horizon,
                                                               cursorRoot: cursorRoot, shouldContinue: active) else {
                    // Cancellation during restore must leave the complete checkpoint intact.
                    readerSession = -1
                    return
                }
                store = checkpoint.store
                cursors = checkpoint.cursors
                if checkpoint.unchanged { savedMark = progressMark }
            }
            for (path, provider) in files {
                guard active() else { return }
                read(path, provider: provider, cursorRoot: cursorRoot)
            }
            guard active() else { return }
            let now = Date()
            // A turn left open by a crash would otherwise stay working.
            store.closeIdleTurns(now: now, after: NotchAgentSupport.idleTurn)
            closeEndedTurns(roots, atLaunch: true)
            // The account Claude Code uses picks the Claude app's readings.
            readClaudePlan()
            readClaudeApp(now: now)
            store.reportsTransitions = true
            previousLimits = store.limits
            // A budget already passed before launch is history, not news.
            if let threshold = NotchAgentSupport.dailyBudget() {
                let today = Calendar.autoupdatingCurrent.startOfDay(for: now)
                var total = 0.0
                for record in store.records where record.date >= today { total += record.cost ?? 0 }
                if total >= threshold { budgetDay = today }
            }
            watch(roots)
            startPolling()
            watchNetwork()
            publish()
            saveProgress()
        }
    }

    /// Saves progress, or removes it once the section is off, even what an
    /// earlier launch saved. Quitting stops the service too and ends the
    /// process right after, so this returns only once the file is settled.
    /// Main thread.
    private func settleArchive(keeping keeps: Bool) {
        queue.sync {
            if keeps { saveProgress() } else { AgentUsageArchive.remove() }
        }
    }

    /// Saves what was read, when reading moved on since the last save. Runs
    /// on `queue`.
    private func saveProgress(now: Date = Date()) {
        // Until every restored copy is replayed the previous archive owns its totals.
        guard readerSession >= 0, !cursors.values.contains(where: \.needsUsageReplay) else { return }

        func archiveContents() -> AgentUsageArchive.Contents {
            // Cursor can retract old readings on replay. Other restarted logs
            // must be recognised as rewrites, and OpenCode stays in memory.
            let kept = cursors.values.filter { $0.provider == .cursor || (!$0.restarted && $0.provider != .opencode) }
            return AgentUsageArchive.Contents(providers: enabled, store: store.saved, cursors: kept.map(\.saved))
        }

        // Expiry alone can change the mark, even for a quiet transcript.
        let cutoff = now.addingTimeInterval(-AgentUsageSnapshot.historyDuration)
        for log in cursors.values where log.provider == .cursor {
            log.dropCursorCoverage(before: cutoff)
        }
        let mark = progressMark
        lastSave = now
        guard savedMark != mark, AgentUsageArchive.save(archiveContents()) else { return }
        savedMark = mark
    }

    /// Changes whenever a log is read further, replaced or let go. OpenCode,
    /// which is never saved, leaves it alone.
    private var progressMark: Int {
        var mark = 0
        for record in store.records where record.provider != .opencode { mark += 1 }
        for cursor in cursors.values where cursor.provider != .opencode {
            var hasher = Hasher()
            hasher.combine(cursor.path)
            hasher.combine(cursor.offset)
            hasher.combine(cursor.identity)
            if cursor.provider == .cursor {
                hasher.combine(cursor.modified)
                hasher.combine(cursor.cursorPrefix.boundaryChecksum)
                hasher.combine(cursor.cursorPrefix.needsVerification)
                hasher.combine(cursor.state.cursorUnmeteredMinutes.count)
                hasher.combine(cursor.state.cursorUnmeteredResponses.count)
                hasher.combine(cursor.state.cursorUndatedResponseThrough)
            }
            mark &+= hasher.finalize()
        }
        return mark
    }

    /// Runs on `queue`.
    private func startPolling() {
        poller?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .distantFuture)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.pollForTransitions()
        }
        poller = timer
        polling = false
        syncPolling()
        timer.resume()
    }

    private func pollForTransitions() {
        defer { syncPolling() }
        let activity = pollOpenLogs(within: Self.pollWindow)
        let settled = store.closeSettledTurns(now: Date())
        // Read commands before applying the offline timeout.
        let expired = offlineSince.map { loss in
            store.closeOfflineTurns(since: loss.date, lasting: ProcessInfo.processInfo.systemUptime - loss.uptime,
                                    keeping: runningCommands)
        } ?? false
        let ended = closeEndedTurns(watchedRoots)
        if activity || settled || expired || ended {
            checkLimits()
            schedulePublish()
        }
    }

    /// The fast timer has no work once recent logs and active turns are gone.
    /// File events and the existing thirty-second sweep can arm it again.
    /// Never create a timer here: late work after pause or stop must stay idle.
    private func syncPolling(now: Date = Date()) {
        guard let poller else { return }
        var needsPolling: Bool {
            if !store.turns.isEmpty || !store.waiting.isEmpty { return true }
            return cursors.values.contains { log in
                log.cursorPrefix.needsVerification || now.timeIntervalSince(log.modified) < Self.pollWindow
            }
        }
        // Re-arming an active timer on each write would starve the next tick.
        switch (polling, needsPolling) {
        case (false, true):
            polling = true
            poller.schedule(deadline: .now() + Self.poll, repeating: Self.poll, leeway: .milliseconds(500))
        case (true, false):
            polling = false
            poller.schedule(deadline: .distantFuture)
        default:
            break
        }
    }

    /// Reads the logs that grew, were replaced or disappeared since the last
    /// look, among those an agent may still be writing. True when that
    /// changed what is stored.
    private func pollOpenLogs(within window: TimeInterval) -> Bool {
        guard readerSession >= 0 else { return false }
        let now = Date()
        // Keep waiting sessions eligible. Database turn keys also name a session after '#'.
        let turns = Set(store.turns.keys).union(store.waiting.keys)
        let databases = Set(turns.compactMap { key in
            key.firstIndex(of: "#").map { String(key[..<$0]) }
        })
        func needsRead(_ path: String, _ log: AgentLogCursor) -> Bool {
            if log.cursorPrefix.needsVerification { return true }
            guard turns.contains(path) || databases.contains(path) || now.timeIntervalSince(log.modified) < window
            else { return false }
            var info = stat()
            switch log.provider {
            case .opencode:
                guard let stamp = AgentOpenCodeReader.modified(path) else { return true }
                return !(stamp <= log.modified)
            case .cursor:
                guard let verified = log.cursorAccess?.info(at: path),
                      AgentLogCursor.modificationDate(verified) == log.modified else { return true }
                info = verified
            default:
                guard stat(path, &info) == 0 else { return true }
            }
            return UInt64(info.st_ino) != log.identity || UInt64(max(0, info.st_size)) != log.offset
        }

        let root = watchedRoots.first(where: { $0.provider == .cursor })?.url.path
        var changed = false
        for (path, log) in cursors {
            if log.provider == .cursor && (root == nil || log.cursorAccess?.root.path != root) {
                cursors.removeValue(forKey: path)
                store.forget(files: [path])
                changed = true
            } else if needsRead(path, log), read(path, provider: log.provider) {
                changed = true
            }
        }
        return changed
    }

    /// Claude Code retries for minutes without a word while the Mac is
    /// offline, then gives up; until it does, its turn would count on.
    /// Only notes when the network went: the poller, which reads the logs
    /// first and waits while the island is away, ends the turns once the
    /// Mac stays offline. The main thread hears it too, and starts no limits
    /// check meanwhile. Runs on `queue`.
    private func watchNetwork() {
        guard network == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            self?.recordConnectivity(online: path.status == .satisfied)
        }
        monitor.start(queue: queue)
        network = monitor
    }

    private func recordConnectivity(online: Bool) {
        let reading = readerSession
        guard reading >= 0 else { return }
        // Repeated loss reports must not restart the offline grace period.
        offlineSince = online ? nil : offlineSince ?? (Date(), ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.async {
            guard self.running, self.session == reading else { return }
            self.networkChanged(online: online)
        }
    }

    /// The logs whose turn waits on a shell command of its own; a subagent's
    /// commands are not counted. Runs on `queue`.
    private var runningCommands: Set<String> {
        Set(cursors.filter { !$0.value.state.runningCommands.isEmpty }.keys)
    }

    /// Ends the Claude turns whose process is gone. True when one was showing.
    @discardableResult
    private func closeEndedTurns(_ roots: [AgentLogRoot], atLaunch: Bool = false) -> Bool {
        guard store.showsClaudeTurn else { return false }
        let folders = roots.filter { $0.provider == .claude }
            .map { $0.url.deletingLastPathComponent().appending(path: "sessions", directoryHint: .isDirectory) }
        return store.closeEndedTurns(AgentSessionRegistry.read(folders), atLaunch: atLaunch)
    }

    /// True when the log had entries to apply, or was gone and took a
    /// working turn with it.
    @discardableResult
    private func read(_ changedPath: String, provider: AgentProvider, cursorRoot: URL? = nil) -> Bool {
        guard let cancellation = readerCancellation, !cancellation.isCancelled else { return false }
        let path: String
        let root: URL?
        var changedSelection = false
        if provider == .cursor {
            guard let folder = cursorRoot ?? watchedRoots.first(where: { $0.provider == .cursor })?.url,
                  AgentLogRoot(provider: .cursor, url: folder).accepts(changedPath) else { return false }
            let choice = CursorTranscriptFiles(path: changedPath).select(root: folder, cursors: &cursors, store: store)
            guard let selected = choice.path else { return choice.changed }
            changedSelection = choice.changed
            path = selected
            root = folder
        } else {
            path = changedPath
            root = nil
            guard FileManager.default.fileExists(atPath: path) else {
                cursors.removeValue(forKey: path)
                return store.forget(file: path)
            }
        }
        let cursor = cursors[path] ?? AgentLogCursor(path: path, provider: provider, cursorRoot: root)
        cursors[path] = cursor
        let now = Date()
        let since = now.addingTimeInterval(-Self.horizon)
        let active = { !cancellation.isCancelled }
        if provider == .cursor {
            let read = AgentLogReader.readCursor(cursor, into: store, now: now, since: since,
                                                  shouldContinue: active, report: report)
            return read || changedSelection
        }
        // One parser handles both the initial scan and the remainder of this read.
        let reader = provider.reader
        var changed = false
        let consume: (Data) -> Void = { [self] line in
            // Apply in log order while the chunk is alive instead of retaining
            // every parsed entry until a potentially multi-gigabyte file ends.
            let entries = reader.parse(line, state: &cursor.state, now: now)
            guard !entries.isEmpty else { return }
            changed = true
            let isSubagent = provider == .opencode && !cursor.state.parentSession.isEmpty
            let turnFile = provider == .opencode && !cursor.state.session.isEmpty ? "\(path)#\(cursor.state.session)" : path
            let tracksTurns = isSubagent ? false : cursor.tracksTurns
            let parent = isSubagent ? "\(path)#\(cursor.state.parentSession)"
                : cursor.parent ?? cursor.codexParent(among: cursors)
            let finished = store.apply(entries, file: turnFile, provider: provider, tracksTurns: tracksTurns,
                                       parent: parent, modified: cursor.modified, now: now)
            finished.forEach(report)
        }
        if reader.needsHistory(at: cursor.offset) {
            AgentLogReader.readCopilotHistory(cursor, shouldContinue: active, line: consume)
        } else {
            AgentLogReader.readAppended(cursor, since: since, shouldContinue: active, line: consume)
        }
        return changed
    }

    private func watch(_ roots: [AgentLogRoot]) {
        let available = roots.filter(\.exists)
        let cursorPath = available.first { $0.provider == .cursor }?.url.path
        // Remove every obsolete copy together so the store scans its records
        // only once and selects surviving copies from the final set.
        var obsolete = Set<String>()
        for (path, log) in cursors where log.provider == .cursor && log.cursorAccess?.root.path != cursorPath {
            obsolete.insert(path)
        }
        if !obsolete.isEmpty {
            for path in obsolete { cursors.removeValue(forKey: path) }
            store.forget(files: obsolete)
        }

        watchedRoots = available
        lastRootCheck = Date()
        let active = watcher ?? AgentLogWatcher(queue: queue) { [weak self] paths, rescan in
            self?.filesChanged(paths, rescan: rescan)
        }
        watcher = active
        guard !available.isEmpty else { active.stop(); return }
        active.start(available.map(\.url.path))
    }

    private func filesChanged(_ paths: [String], rescan: Bool) {
        guard readerSession >= 0, !watchedRoots.isEmpty else { return }
        defer { syncPolling() }
        var changed = false
        let pending: [(path: String, provider: AgentProvider)]
        if rescan {
            pending = AgentLogReader.discover(watchedRoots, since: Date().addingTimeInterval(-Self.horizon))
            let retained = Set(pending.compactMap { $0.provider == .cursor ? $0.path : nil })
            for (path, log) in cursors where log.provider == .cursor && !retained.contains(path) {
                cursors.removeValue(forKey: path)
                store.forget(files: [path])
                changed = true
            }
        } else {
            pending = Set(paths).compactMap { path in
                guard AgentLogReader.isLog(path) else { return nil }
                let file = path.hasSuffix("-wal") ? String(path.dropLast(4)) : path
                guard let root = watchedRoots.first(where: { $0.accepts(file) }) else { return nil }
                return (file, root.provider)
            }
        }
        for file in pending {
            if read(file.path, provider: file.provider) { changed = true }
        }
        // Saved tool output and lines with nothing to keep do not change the
        // summary or require a display update.
        guard changed else { return }
        checkLimits()
        schedulePublish()
    }

    /// Bursts of writes publish once.
    private func schedulePublish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        queue.asyncAfter(deadline: .now() + Self.publishDelay) { [self] in
            publishScheduled = false
            publish()
        }
    }

    private func tickTimer() {
        guard running else { return }
        syncPrices()
        refreshClaudeLimits()
        queue.async { [self] in
            guard readerSession >= 0 else { return }
            let now = Date()
            defer { syncPolling(now: now) }
            let before = inputs
            store.closeIdleTurns(now: now, after: NotchAgentSupport.idleTurn)
            store.dropRecords(before: now.addingTimeInterval(-Self.horizon))
            // A log kept open through a long pause reports nothing when work
            // resumes; every log is looked at less often than recent ones.
            let logsChanged = pollOpenLogs(within: AgentLogReader.sweepWindow)
            let rootsChanged = refreshRoots(now: now)
            readClaudePlan()
            readClaudeApp(now: now)
            checkLimits()
            reportRenewals(now: now)
            if now.timeIntervalSince(lastSave) >= Self.saveInterval { saveProgress(now: now) }
            // Publish only when stored values or sliding time windows change.
            if logsChanged || rootsChanged || inputs != before || AgentUsageSummary.movesWithClock(published, now: now) {
                schedulePublish()
            }
        }
    }

    private func refreshRoots(now: Date) -> Bool {
        guard now.timeIntervalSince(lastRootCheck) > 300 else { return false }
        defer { lastRootCheck = now }
        let roots = AgentLogRoot.all(home: home, claudeProfile: readerClaudeProfile, providers: enabled)
        guard roots.filter(\.exists) != watchedRoots else { return false }
        let cursorRoot = roots.first(where: { $0.provider == .cursor })?.url
        let since = now.addingTimeInterval(-Self.horizon)
        for (path, provider) in AgentLogReader.discover(roots, since: since) {
            read(path, provider: provider, cursorRoot: cursorRoot)
        }
        watch(roots)
        return true
    }

    /// The stored state a snapshot is made from, compared across a tick.
    private struct Inputs: Equatable {
        let records: Int
        let turns: [String: AgentLiveSession]
        let limits: [AgentProvider: AgentLimits]
        let codexPlan: String?
        let claudePlan: AgentPlan?
        let claudeOrganization: String?
        let claudeIdentity: ClaudeAccountProfile.Identity?
        let claudeApp: [AgentClaudeAppUsage.Sample]
    }

    /// Runs on `queue`.
    private var inputs: Inputs {
        Inputs(records: store.records.count, turns: store.turns, limits: store.limits, codexPlan: store.codexPlan,
               claudePlan: claudePlan, claudeOrganization: claudeOrganization, claudeIdentity: claudeIdentity,
               claudeApp: claudeAppSamples)
    }

    /// Runs on `queue` and hands the finished snapshot to the main thread.
    private func publish() {
        let session = readerSession
        guard session >= 0 else { return }
        var plans: [AgentProvider: AgentPlan] = [:]
        plans[.claude] = claudePlan
        plans[.codex] = AgentPlans.codex(planType: store.codexPlan)
        let hasCursor = watchedRoots.contains { $0.provider == .cursor }
        let now = Date()
        var activity: [CursorTranscriptActivity] = []
        var latest: Date?
        if hasCursor {
            for log in cursors.values where log.provider == .cursor {
                activity.append(log.transcriptActivity(in: store))
                if let date = log.state.cursorLastActivity, latest.map({ date > $0 }) ?? true { latest = date }
            }
        }
        let next = store.snapshot(plans: plans, providers: enabled, now: now, cursorProjectsFound: hasCursor,
                                  cursorActivity: activity, cursorLastActivity: latest)
        published = next
        checkBudget(next)
        let checked = enabled.contains(.claude) ? claudeAppSamples.last?.date : nil
        let listed = AgentPricing.list.updated
        let prices = listed == AgentPriceList.empty.updated ? nil : listed
        let identity = claudeIdentity
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running, self.session == session else { return }
            if self.claudeAppChecked != checked { self.claudeAppChecked = checked }
            if self.claudeAccountIdentity != identity { self.claudeAccountIdentity = identity }
            if self.pricesUpdated != prices { self.pricesUpdated = prices }
            if self.snapshot != next { self.snapshot = next }
        }
    }

    // MARK: Alerts

    /// Filters by the person's choices on the main thread, where they live.
    private func report(_ event: AgentUsageEvent) {
        let reading = readerSession
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running, self.session == reading else { return }
            // Preferences can change while an event is waiting for the main thread.
            let enabled: Bool
            switch event {
            case .budgetReached:
                enabled = NotchAgentSupport.dailyBudget() != nil
            case .limitReset(let provider, _), .limitWarning(let provider, _):
                enabled = self.providers.contains(provider) && NotchAgentSupport.limitThreshold() != nil
            case .finished(let provider, let duration, _, _, _):
                enabled = self.providers.contains(provider)
                    && (NotchAgentSupport.finishMinimum().map { duration >= $0 } ?? false)
            }
            if enabled { self.events.send(event) }
        }
    }

    /// Runs on `queue` whenever limits may have changed.
    private func checkLimits() {
        guard store.reportsTransitions else { return }
        let threshold = NotchAgentSupport.limitThreshold() ?? NotchAgentSupport.defaultLimitThreshold
        let readings = store.limits
        for (provider, reading) in readings {
            let crossings = AgentLimitSupport.crossings(previous: previousLimits[provider], current: reading,
                                                        threshold: threshold)
            for window in crossings {
                warned[window.id] = (provider, window)
                report(.limitWarning(provider: provider, window: window))
            }
        }

        // A banked reset can restore a warned allowance before its scheduled renewal.
        func renewal(of previous: AgentLimitWindow, id: String, in reading: AgentLimits) -> AgentLimitWindow? {
            guard let current = reading.windows.first(where: { $0.id == id }),
                  current.usedPercent < threshold,
                  AgentLimitSupport.renewed(previous, to: current, observedAt: reading.observedAt) else { return nil }
            return current
        }
        for (id, entry) in warned {
            guard let reading = readings[entry.provider],
                  let restored = renewal(of: entry.window, id: id, in: reading) else { continue }
            warned.removeValue(forKey: id)
            report(.limitReset(provider: entry.provider, window: restored))
        }
        previousLimits = readings
    }

    /// A warned window that renews brings its agent back: worth a word.
    private func reportRenewals(now: Date) {
        for (id, entry) in warned {
            guard let resets = entry.window.resetsAt, resets <= now else { continue }
            warned[id] = nil
            report(.limitReset(provider: entry.provider, window: entry.window))
        }
    }

    private func checkBudget(_ snapshot: AgentUsageSnapshot) {
        guard store.reportsTransitions, let budget = NotchAgentSupport.dailyBudget() else { return }
        let today = Calendar.autoupdatingCurrent.startOfDay(for: snapshot.now)
        let spent = snapshot.usage(.today).total.cost
        guard spent >= budget, budgetDay != today else { return }
        budgetDay = today
        report(.budgetReached(spent: spent, budget: budget, partial: snapshot.hasPartialCost(.today)))
    }

    // MARK: Plans and limits

    /// The plan and visible identity come from Claude Code's profile. Other
    /// fields are discarded, and the identity stays out of the usage archive.
    private func readClaudePlan() {
        guard enabled.contains(.claude) else { return }
        let previous = claudeProfileReading
        let next = readerClaudeProfile.read(home: home, reusing: previous)
        guard next != previous else { return }

        // Desktop history may remain anonymous. Account limits require a
        // positively identified, unchanged account even on a plan-only edit.
        let sameIdentity = previous.identity == next.identity
        let keepHistory = sameIdentity && !next.rejected
        let keepAccount = sameIdentity && next.identity != nil
        if !keepHistory {
            claudeAppHistory = nil
            previousLimits.removeValue(forKey: .claude)
            warned = warned.filter { $0.value.provider != .claude }
        }
        if !keepAccount {
            claudeAccountLimits = nil
            store.clearLimits(.claude)
        }
        claudeProfileReading = next
    }

    /// Reads the limits the Claude app saved when the file changes, and
    /// places them at `now` on every call, since a session ages out between
    /// saves. Runs on `queue`.
    private func readClaudeApp(now: Date) {
        // A refused profile cannot authorize an unfiltered Desktop fallback.
        guard enabled.contains(.claude), !claudeProfileReading.rejected else {
            store.clearLimits(.claude)
            claudeAccountLimits = nil
            claudeAppHistory = nil
            return
        }
        // Only the default profile can use Desktop observations. All profiles share
        // the same final selection and expiry checks for an account answer.
        let desktop: AgentLimits?
        if readerClaudeProfile.isDefault {
            let prior = claudeAppSamples.last
            claudeAppHistory = AgentClaudeAppUsage.history(home: home, profile: claudeProfileReading, reusing: claudeAppHistory)
            let samples = claudeAppSamples
            if let prior, claudeIdentity == nil, previousLimits[.claude]?.source == .claudeApp,
               prior.organization != samples.last?.organization {
                previousLimits[.claude] = nil
                warned = warned.filter { $0.value.provider != .claude }
            }
            let start = AgentClaudeAppUsage.sessionStart(store.records, samples: samples)
            desktop = AgentClaudeAppUsage.limits(from: samples, now: now, sessionStart: start)
        } else {
            claudeAppHistory = nil
            desktop = nil
        }
        let account = AgentClaudeServer.current(claudeAccountLimits, now: now)
        // One source while the account answers. The app's session renewal is
        // the latest the session can end, so trading places with the exact
        // one at each save the app makes would read as a new window and warn
        // again; newer wins once the account reading is old.
        let recent = account.flatMap { now.timeIntervalSince($0.observedAt) < AgentClaudeAppUsage.freshness ? $0 : nil }
        if let latest = recent ?? [desktop, account].compactMap({ $0 }).max(by: { $0.observedAt < $1.observedAt }) {
            store.setLimits(latest)
        } else {
            store.clearLimits(.claude)
        }
    }

    // Main thread. Every minute only while the page shows; failures back
    // off, and looking at the page does not bypass that.
    func refreshClaudeLimits(now: Date = Date(), pageShows: Bool = false) {
        guard claudeLimitsDue(at: now, pageShows: pageShows) else { return }
        claudeAccountAttempted = now
        claudeAccountChecking = true
        let request = AgentClaudeServer.Request()
        claudeAccountRequest = request
        let session = self.session
        let home = self.home
        let profile = claudeProfile
        claudeAccountQueue.async { [weak self] in
            let answer = Self.requestLimits(request, home: home, profile: profile)
            DispatchQueue.main.async {
                guard let self, self.session == session, self.running, !self.paused,
                      self.claudeAccountRequest === request else { return }
                self.claudeAccountRequest = nil
                self.claudeAccountChecking = false
                switch answer {
                case .failure(let reason): self.noteClaudeCheck(reason)
                case .success(let summary):
                    self.noteClaudeCheck(nil)
                    self.queue.async { self.applyLimits(summary, session: session, profile: profile) }
                }
            }
        }
    }

    private static func requestLimits(_ request: AgentClaudeServer.Request, home: URL, profile: ClaudeAccountProfile)
        -> Result<AgentClaudeServer.Summary, AgentClaudeServer.Failure> {
        let path = ProcessInfo.processInfo.environment["PATH"]
        guard let tool = AgentClaudeServer.executable(home: home, searchPath: path) else { return .failure(.missing) }
        var environment = AgentCodexServer.environment(for: tool, searchPath: nil)
        environment["PATH"] = AgentClaudeServer.searchPath(after: environment["PATH"] ?? "", home: home)
        return request.run(tool, home: home, environment: environment, profile: profile)
    }

    private func applyLimits(_ summary: AgentClaudeServer.Summary, session: Int, profile: ClaudeAccountProfile) {
        guard readerSession == session, enabled.contains(.claude), readerClaudeProfile == profile else { return }
        readClaudePlan()
        // Even an invalidated answer can reveal a change of profile.
        if !claudeProfileReading.rejected, claudeIdentity == summary.identity { claudeAccountLimits = summary.limits }
        readClaudeApp(now: Date())
        checkLimits()
        schedulePublish()
    }

    private func cancelClaudeLimits() {
        guard let request = claudeAccountRequest else { return }
        request.cancel()
        claudeAccountRequest = nil
        claudeAccountChecking = false
        // Resume asks again instead of waiting out a cancelled check; with
        // none in flight, the wait after a failure still holds.
        claudeAccountAttempted = .distantPast
    }

    /// Never while the feature is off, asleep, offline or already checking,
    /// nor while nothing shows or alerts on the limits. Main thread.
    private func claudeLimitsDue(at now: Date, pageShows: Bool) -> Bool {
        guard running, !paused, online, providers.contains(.claude), claudeAccountRequest == nil,
              NotchAgentSupport.limitsInUse(pageShown: pageVisible || pageShows) else { return false }
        return now.timeIntervalSince(claudeAccountAttempted) >= AgentClaudeServer.interval(
            after: claudeAccountFailure, repeated: claudeAccountUnreachable, pageVisible: pageVisible)
    }

    /// Main thread.
    private func noteClaudeCheck(_ failure: AgentClaudeServer.Failure?) {
        claudeAccountFailure = failure
        claudeAccountUnreachable = failure == .unreachable ? claudeAccountUnreachable + 1 : 0
    }

    /// Back online, the checks start over from the shortest wait: those the
    /// network failed say nothing about how Claude Code is set up. Main thread.
    private func networkChanged(online: Bool) {
        guard online != self.online else { return }
        self.online = online
        if online { claudeAccountUnreachable = 0 }
    }

    // MARK: Prices

    /// The newer of the list inside the app and the last one downloaded.
    /// Runs on `queue`.
    private func loadPrices() {
        if shippedPrices == nil { shippedPrices = AgentPriceSource.bundled() }
        let cached = AgentPriceSource.cached()
        AgentPricing.install(AgentPriceList.newer(shippedPrices, cached?.list) ?? .empty)
        let saved = cached?.saved ?? .distantPast
        let session = readerSession
        DispatchQueue.main.async { [weak self] in
            guard let self, self.running, self.session == session else { return }
            self.pricesSaved = saved
            self.syncPrices()
        }
    }

    /// Looks for a newer price list at most once a day, and again a few hours
    /// after a failure. The last good list stays in use meanwhile.
    private func syncPrices() {
        guard running, NotchAgentSupport.updatesPrices(), !pricesInFlight, let saved = pricesSaved else { return }
        let now = Date()
        let wait = pricesFailed ? AgentPriceSource.retryInterval : AgentPriceSource.refreshInterval
        guard now.timeIntervalSince(saved) >= AgentPriceSource.refreshInterval,
              now.timeIntervalSince(pricesAttempted) >= wait else { return }
        pricesInFlight = true
        pricesAttempted = now
        let session = self.session
        AgentPriceSource.download { [weak self] response in
            DispatchQueue.main.async {
                guard let self, self.session == session else { return }
                self.pricesInFlight = false
                self.pricesFailed = response == nil
                guard let response else { return }
                self.pricesSaved = Date()
                self.queue.async { self.acceptPrices(response, session: session) }
            }
        }
    }

    private func acceptPrices(_ response: (data: Data, list: AgentPriceList), session: Int) {
        AgentPriceSource.save(response.data)
        guard readerSession == session else { return }
        let next = AgentPriceList.newer(shippedPrices, response.list) ?? response.list
        if AgentPricing.install(next) {
            store.reprice()
            publish()
        }
    }
}
