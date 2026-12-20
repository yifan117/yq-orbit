// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Separate log validation from bounded streaming and batch turn expiry.
// YQ modification 2026-12-20 — Reconcile streamed readings and isolate log and turn transitions.

import CoreServices
import Darwin
import Foundation

/// Everything read so far, one record per response. Not thread-safe: the
/// usage service confines it to its own queue.
final class AgentUsageStore {
    private(set) var records: [AgentUsageRecord] = []
    private var billables: [AgentBillable] = []
    /// The logs each response was read from: most in one, a resumed or
    /// archived session's again in another.
    private var sources: [[String]] = []
    private var index: [String: Int] = [:]
    /// Only responses present in multiple Cursor transcripts need per-file readings.
    private var cursorCopies: [Int: [String: AgentUsageRecord]] = [:]
    private var cursorUsageRevisions: [String: (count: Int, revision: UInt64)] = [:]
    private var cursorUsageGeneration: UInt64 = 0
    private let summary = AgentUsageSummaryCache()
    private(set) var limits: [AgentProvider: AgentLimits] = [:]
    private(set) var codexPlan: String?
    private var codexPlanObserved = Date.distantPast
    /// Open turns by log file.
    private(set) var turns: [String: AgentLiveSession] = [:]
    /// Turns gone quiet, by log file: not shown as working, but work that
    /// resumes after an approval or a long command goes on with them.
    private(set) var waiting: [String: AgentLiveSession] = [:]
    /// Claude turns whose process was seen running, by log file.
    private var registered: Set<String> = []
    /// Turns whose last step ended expecting more, by log file, with when.
    private var settled: [String: Date] = [:]
    /// When a model last replied, by the log of the turn it counts toward.
    private var replies: [String: Date] = [:]
    /// Off while the logs are first read, so history never replays as news.
    var reportsTransitions = false
    /// A turn that ended longer ago than this is history found late, like a
    /// session an agent moved to its archive, not news.
    static let lateEnd: TimeInterval = 5 * 60
    /// How long the Mac stays offline, awake, before Claude's turns end:
    /// after a short drop, as when it changes networks, Claude goes on.
    static let offlineGrace: TimeInterval = 20
    /// How long a quiet turn waits for its work to resume before it is over.
    /// A new Codex task always opens a turn of its own, but a Claude session
    /// resumed after its process was killed reads like work going on, so a
    /// Claude turn waits only an hour.
    static func resumeWindow(for provider: AgentProvider) -> TimeInterval {
        provider == .claude ? 3600 : 6 * 3600
    }

    var live: [AgentLiveSession] { Array(turns.values) }

    /// Any copy with counters resolves the missing usage for that response ID.
    func transcriptActivity(for state: AgentLogState) -> CursorTranscriptActivity {
        var activity = CursorTranscriptActivity(project: state.project, minutes: state.cursorUnmeteredMinutes,
                                               modelMinutes: state.cursorUnmeteredModelMinutes,
                                               undatedThrough: state.cursorUndatedResponseThrough)
        for (id, response) in state.cursorUnmeteredResponses {
            guard index[CursorReader.usageKey(session: state.session, id: id)] == nil else { continue }
            if let minute = response.minute {
                activity.minutes.insert(minute)
                if !response.model.isEmpty {
                    activity.modelMinutes[response.model] = max(activity.modelMinutes[response.model] ?? minute, minute)
                }
            } else if let through = response.undatedThrough {
                activity.undatedThrough = max(activity.undatedThrough ?? .distantPast, through)
            }
        }
        return activity
    }

    func cursorUsageRevision(for session: String) -> UInt64 { cursorUsageRevisions[session]?.revision ?? 0 }

    private func cursorKeyCountChanged(for session: String, by delta: Int) {
        let count = (cursorUsageRevisions[session]?.count ?? 0) + delta
        cursorUsageGeneration &+= 1
        cursorUsageRevisions[session] = count == 0 ? nil : (count, cursorUsageGeneration)
    }

    func snapshot(plans: [AgentProvider: AgentPlan], providers: Set<AgentProvider>, now: Date,
                  calendar: Calendar = .current, cursorProjectsFound: Bool = false,
                  cursorActivity: [CursorTranscriptActivity] = [], cursorLastActivity: Date? = nil) -> AgentUsageSnapshot {
        var result = summary.snapshot(records: records, limits: limits, live: live, plans: plans,
                                      providers: providers, now: now, calendar: calendar)
        if providers.contains(.cursor) {
            result.cursorProjectsFound = cursorProjectsFound
            result.includeCursorActivity(cursorActivity)
            if let cursorLastActivity {
                result.seen.insert(.cursor)
                result.lastActivity[.cursor] = max(result.lastActivity[.cursor] ?? .distantPast, cursorLastActivity)
            }
        }
        return result
    }

    /// Applies one file's entries and returns the turns they finished.
    /// `parent` is the log whose turn a subagent's responses count toward.
    @discardableResult
    func apply(_ entries: [AgentLogEntry], file: String, provider: AgentProvider,
               tracksTurns: Bool, parent: String? = nil, modified: Date, now: Date = Date()) -> [AgentUsageEvent] {
        var events: [AgentUsageEvent] = []
        let owner = tracksTurns ? file : parent
        for entry in entries {
            switch entry {
            case let .usage(key, record, bill):
                let historical = provider == .copilot || (provider == .cursor && key.hasPrefix("cursor-transcript:"))
                let change = ingest(record, bill: bill, key: key, source: file)
                if !historical, let owner, let change {
                    credit(change, for: record, to: owner, useContext: tracksTurns)
                }
            case let .usageModel(key, model):
                attribute(model, to: key, file: file, provider: provider)
            case let .limits(reading):
                updateLimits(reading)
            case let .plan(name, observed):
                if observed >= codexPlanObserved {
                    (codexPlan, codexPlanObserved) = (name, observed)
                }
            case .reset:
                forget(file: String(file.prefix { $0 != "#" }))
            default:
                if tracksTurns, let notice = transition(entry, file: file, provider: provider, modified: modified, now: now) {
                    events.append(notice)
                }
            }
        }
        return events
    }

    private func attribute(_ model: String, to key: String, file: String, provider: AgentProvider) {
        guard let position = index[key] else { return }
        if provider != .cursor {
            if records[position].model.isEmpty {
                records[position].model = model
                summary.invalidate()
            }
            return
        }
        guard sources[position].contains(file) else { return }
        var copy = cursorCopies[position]?[file] ?? records[position]
        guard copy.model.isEmpty else { return }
        copy.model = model
        updateCursorResponse(copy, at: position, from: file)
    }

    private func transition(_ entry: AgentLogEntry, file: String, provider: AgentProvider,
                            modified: Date, now: Date) -> AgentUsageEvent? {
        let current = turns[file] ?? waiting[file]
        func start(_ date: Date) -> AgentLiveSession {
            AgentLiveSession(id: file, provider: provider, started: date, lastActivity: date,
                             model: "", project: "", tokens: AgentTokens(), cost: 0)
        }
        switch entry {
        case let .turnContext(model, project):
            if turns[file] != nil { turns[file]?.identify(model, project) }
            else { waiting[file]?.identify(model, project) }
        case let .turnBegan(date):
            settled[file] = nil
            // Replaying the original start must not clear streamed totals.
            if let current, abs(date.timeIntervalSince(current.started)) < 1 { break }
            var next = start(date)
            if let active = turns[file] { next.lastActivity = max(date, active.lastActivity) }
            waiting[file] = nil
            turns[file] = next
        case let .turnActive(date):
            let time = date ?? modified
            resume(current ?? start(time), file: file, time: time, settledAt: nil)
        case let .turnSettled(date):
            if let current { resume(current, file: file, time: date, settledAt: date) }
        case let .turnEnded(date, completed, duration):
            waiting[file] = nil
            turns[file] = nil
            settled[file] = nil
            let end = date ?? modified
            guard let current, completed, reportsTransitions, now.timeIntervalSince(end) <= Self.lateEnd else { break }
            let elapsed = duration ?? end.timeIntervalSince(current.started)
            return .finished(provider: provider, duration: max(0, elapsed), cost: current.cost,
                             tokens: current.tokens.total, project: current.project)
        default: break
        }
        return nil
    }

    private func resume(_ session: AgentLiveSession, file: String, time: Date, settledAt: Date?) {
        var active = session
        active.lastActivity = max(active.lastActivity, time)
        waiting[file] = nil
        settled[file] = settledAt
        turns[file] = active
    }

    /// A single database can own several turns, keyed by file#session.
    @discardableResult
    func forget(file: String) -> Bool {
        removeTurns(for: [file])
    }

    /// A provider can correct the price without reporting fresh activity.
    private enum Credit {
        case response(AgentTokens, Double)
        case adjustment(Double)
    }

    private func credit(_ credit: Credit, for record: AgentUsageRecord, to file: String, useContext: Bool) {
        if case .response = credit {
            replies[file] = max(record.date, replies[file] ?? record.date)
        }
        guard var active = turns[file] ?? waiting[file],
              record.date >= active.started.addingTimeInterval(-1) else { return }
        switch credit {
        case let .adjustment(amount):
            active.cost += amount
        case let .response(tokens, amount):
            active.tokens += tokens
            active.cost += amount
            active.lastActivity = max(record.date, active.lastActivity)
            if useContext { active.identify(record.model, record.project) }
        }
        waiting[file] = nil
        turns[file] = active
    }

    /// Keep the first reading's attribution. Only additions to an existing
    /// response can be credited to a turn, even when another file supplied them.
    private func ingest(_ record: AgentUsageRecord, bill: AgentBillable, key: String, source: String) -> Credit? {
        guard let slot = index[key] else {
            let slot = records.count
            summary.recordChanged(at: slot, previous: nil)
            index[key] = slot
            records.append(record)
            billables.append(bill)
            sources.append([source])
            if record.provider == .cursor { cursorKeyCountChanged(for: record.session, by: 1) }
            return .response(record.tokens, record.cost ?? 0)
        }
        if record.provider == .cursor && key.hasPrefix("cursor-transcript:") {
            updateCursorResponse(record, at: slot, from: source)
            return nil
        }
        if !sources[slot].contains(source) { sources[slot].append(source) }

        let old = records[slot]
        let previous = billables[slot]
        var next = old
        var terms = previous
        next.tokens = old.tokens.merged(with: record.tokens)
        terms.serviceTier = mergedServiceTier(previous, bill, provider: record.provider)
        terms.assumesStandardTier = previous.assumesStandardTier && bill.assumesStandardTier
        terms.hasEventTimestamp = previous.hasEventTimestamp || bill.hasEventTimestamp

        // File modification times are provisional. Copies of a scheduled
        // model can straddle a rate change, so use the earliest real time.
        let codex = record.provider == .codex
        if codex && bill.hasEventTimestamp {
            if !previous.hasEventTimestamp || (record.date < old.date &&
                (terms.serviceTier == .ultrafast || AgentPricing.price(for: old.model)?.ultrafast != nil)) {
                next.date = record.date
            }
        }
        let revised = codex && (terms != previous || old.date != next.date)
        let repricing = revised || old.tokens != next.tokens
        if repricing {
            terms.tokens = next.tokens
            terms.longCacheWrite = max(bill.longCacheWrite, previous.longCacheWrite)
            terms.webSearches = max(bill.webSearches, previous.webSearches)
            terms.domestic = bill.domestic || previous.domestic
            terms.isAggregate = bill.isAggregate || previous.isAggregate
            let quote = AgentPricing.cost(terms, model: old.model, at: terms.hasEventTimestamp ? next.date : nil)
            next.cost = quote.cost
            next.savings = quote.savings
            next.reportedCost = false
        }
        if record.provider == .opencode {
            let reported = record.reportedCost ? record : (old.reportedCost ? old : nil)
            if let reported {
                next.cost = reported.cost
                next.reportedCost = true
            } else {
                let estimate = repricing ? next.cost : nil
                next.cost = estimate ?? record.cost ?? old.cost
            }
        }
        guard repricing || old.cost != next.cost || old.reportedCost != next.reportedCost else { return nil }
        replace(slot, with: next, bill: repricing ? terms : previous)
        let amount = (next.cost ?? 0) - (old.cost ?? 0)
        return repricing ? .response(next.tokens - old.tokens, amount) : .adjustment(amount)
    }

    private func replace(_ position: Int, with record: AgentUsageRecord, bill: AgentBillable) {
        let old = records[position]
        if old.date != record.date || old.project != record.project || old.model != record.model {
            summary.invalidate()
        } else {
            summary.recordChanged(at: position, previous: old)
        }
        records[position] = record
        billables[position] = bill
    }

    /// A copied Codex response may be missing the settings that selected its tier.
    private func mergedServiceTier(_ previous: AgentBillable, _ incoming: AgentBillable, provider: AgentProvider) -> AgentServiceTier {
        guard provider == .codex else { return previous.serviceTier == .fast ? .fast : incoming.serviceTier }
        if previous.assumesStandardTier { return incoming.serviceTier }
        if incoming.assumesStandardTier || previous.serviceTier == incoming.serviceTier { return previous.serviceTier }
        return .unknown
    }

    private func updateCursorResponse(_ incoming: AgentUsageRecord, at position: Int, from file: String) {
        guard let original = sources[position].first else { return }
        let only = sources[position].count == 1 && original == file
        let prior = only ? records[position] : cursorCopies[position]?[file]
        var next = incoming
        if let prior {
            next = AgentUsageRecord(provider: .cursor, date: prior.date,
                                    model: prior.model.isEmpty ? incoming.model : prior.model,
                                    project: prior.project, session: prior.session,
                                    tokens: prior.tokens.merged(with: incoming.tokens), cost: nil, savings: 0)
            if next.tokens == prior.tokens && next.model == prior.model { return }
        }
        if only {
            selectCursorReading(next, at: position)
            return
        }

        // Start retaining individual readings only when another file appears.
        cursorCopies[position, default: [original: records[position]]][file] = next
        if !sources[position].contains(file) { sources[position].append(file) }
        selectCursorCopy(at: position)
    }

    /// A transcript is indivisible. Select the greatest total and resolve
    /// ties by path, independent of log enumeration and dictionary order.
    @discardableResult
    private func selectCursorCopy(at position: Int) -> Bool {
        guard let copies = cursorCopies[position] else { return false }
        var best: String?
        var largest = Int.min
        for (file, copy) in copies {
            let count = copy.tokens.total
            if count > largest || (count == largest && (best.map { file < $0 } ?? true)) {
                best = file
                largest = count
            }
        }
        guard let best, let selected = copies[best] else { return false }
        return selectCursorReading(selected, at: position)
    }

    @discardableResult
    private func selectCursorReading(_ reading: AgentUsageRecord, at position: Int) -> Bool {
        let current = records[position]
        guard current.tokens != reading.tokens || current.date != reading.date
                || current.project != reading.project || current.model != reading.model else { return false }
        let terms = AgentBillable(tokens: reading.tokens)
        var result = reading
        (result.cost, result.savings) = AgentPricing.cost(terms, model: reading.model, at: reading.date)
        replace(position, with: result, bill: terms)
        return true
    }

    /// Prices every response again, after a newer list arrives. List-derived
    /// rows recalculate against the new prices, while reported provider charges stay intact.
    func reprice() {
        summary.invalidate()
        for position in records.indices {
            guard !records[position].reportedCost else { continue }
            let billable = billables[position]
            let date = billable.hasEventTimestamp ? records[position].date : nil
            let priced = AgentPricing.cost(billable, model: records[position].model, at: date)
            // A zero OpenCode recorded for a model the list still does not
            // know stays that reply's cost.
            let recordedZero = records[position].provider == .opencode && records[position].cost == 0
            records[position].cost = priced.cost ?? (recordedZero ? 0 : nil)
            records[position].savings = priced.savings
        }
    }

    func setLimits(_ reading: AgentLimits) {
        limits[reading.provider] = reading
    }

    /// Keeps the newer of two readings of an account, whichever way each
    /// one arrived.
    func updateLimits(_ reading: AgentLimits) {
        if (limits[reading.provider]?.observedAt ?? .distantPast) <= reading.observedAt {
            limits[reading.provider] = reading
        }
    }

    func clearLimits(_ provider: AgentProvider) {
        limits[provider] = nil
    }

    /// A turn that has written nothing for this long is not being worked on:
    /// its process ended without a word, or it waits on something outside.
    /// It waits aside for a while, since work can resume after an approval
    /// or a long command.
    func closeIdleTurns(now: Date, after idle: TimeInterval) {
        let idleFiles = turns.compactMap { file, session in
            now.timeIntervalSince(session.lastActivity) >= idle ? file : nil
        }
        for file in idleFiles { waiting[file] = turns.removeValue(forKey: file) }
        waiting = waiting.filter { _, session in
            now.timeIntervalSince(session.lastActivity) < Self.resumeWindow(for: session.provider)
        }
        replies = replies.filter { file, _ in turns[file] != nil || waiting[file] != nil }
    }

    /// A turn whose last step ended expecting more, with nothing after it
    /// for a while, stopped there, as when OpenCode's loop stops on a
    /// rejected tool call: it ends without a notice, since nothing finished.
    /// True when one was showing.
    @discardableResult
    func closeSettledTurns(now: Date) -> Bool {
        let expired = settled.compactMap { key, stamp in
            now.timeIntervalSince(stamp) >= AgentLogParser.openCodeSettle ? key : nil
        }
        let count = turns.count
        for key in expired {
            turns.removeValue(forKey: key)
            waiting.removeValue(forKey: key)
            settled.removeValue(forKey: key)
        }
        return turns.count != count
    }

    /// A Claude session quit or killed in the middle of a turn, as when its
    /// terminal closes, writes nothing that ends the turn. Its process
    /// record says so sooner than the quiet wait: the record names a process
    /// that no longer runs, or a record seen running is gone. A session that
    /// keeps no record waits as before. At launch, a turn the logs left open
    /// without a record is over too, once the records could be read. True
    /// when a turn was showing.
    @discardableResult
    func closeEndedTurns(_ processes: AgentSessionRegistry, atLaunch: Bool = false) -> Bool {
        registered.formIntersection(turns.keys)
        let inferAtLaunch = atLaunch && processes.listed
        var expired = Set<String>()
        for (file, turn) in turns where turn.provider == .claude {
            let name = (file as NSString).lastPathComponent
            let session = (name as NSString).deletingPathExtension
            if processes.running.contains(session) {
                registered.insert(file)
                continue
            }
            let missing = processes.complete && (inferAtLaunch || registered.contains(file))
            if missing || processes.ended.contains(session) { expired.insert(file) }
        }
        guard !expired.isEmpty else { return false }
        registered.subtract(expired)
        return removeTurns(for: expired)
    }

    /// Claude Code retries for minutes without a word while the Mac is
    /// offline, then gives up; until it does, its turn would count on. Once
    /// the Mac, offline since `offline`, has been awake that way for
    /// `offlineGrace`, Claude's turns end without a notice, quiet ones too,
    /// so a retry that gets through opens a turn of its own. A turn whose
    /// model replied since then runs on a model on the Mac, and a turn in
    /// `running` waits on a command that runs here. A Codex turn opens only
    /// when its task starts, so it could not come back while the task goes
    /// on, and nothing shows that Copilot retries without a word: both are
    /// left alone. True when a turn was showing.
    @discardableResult
    func closeOfflineTurns(since offline: Date, lasting elapsed: TimeInterval,
                           keeping running: @autoclosure () -> Set<String> = []) -> Bool {
        guard elapsed >= Self.offlineGrace else { return false }
        let commands = running()
        func ends(_ entry: (key: String, value: AgentLiveSession)) -> Bool {
            entry.value.provider == .claude && !commands.contains(entry.key)
                && (replies[entry.key] ?? .distantPast) < offline
        }
        let visible = turns.count
        turns = turns.filter { !ends($0) }
        waiting = waiting.filter { !ends($0) }
        settled = settled.filter { turns[$0.key] != nil || waiting[$0.key] != nil }
        return turns.count != visible
    }

    var showsClaudeTurn: Bool { turns.values.contains { $0.provider == .claude } }

    /// What is kept between launches: every counter the logs gave, and none
    /// of their text. OpenCode's database is read again at each launch, so
    /// nothing it gave is kept.
    struct Saved: Equatable {
        struct Record: Equatable {
            let key: String
            let record: AgentUsageRecord
            let billable: AgentBillable
            let sources: [String]
        }

        var records: [Record] = []
        var limits: [AgentLimits] = []
        var codexPlan: String?
        var codexPlanObserved = Date.distantPast
        var turns: [AgentLiveSession] = []
        var waiting: [AgentLiveSession] = []
    }

    var saved: Saved {
        func persistent(_ sessions: [String: AgentLiveSession]) -> [AgentLiveSession] {
            sessions.values.filter { $0.provider != .opencode }.sorted { $0.id < $1.id }
        }

        var keys = Array(repeating: "", count: records.count)
        for (key, slot) in index { keys[slot] = key }
        var result = Saved()
        for (slot, record) in records.enumerated() where record.provider != .opencode {
            result.records.append(.init(key: keys[slot], record: record,
                                        billable: billables[slot], sources: sources[slot]))
        }
        result.codexPlan = codexPlan
        result.codexPlanObserved = codexPlanObserved
        result.limits = limits.values.sorted { $0.provider.rawValue < $1.provider.rawValue }
        result.turns = persistent(turns)
        result.waiting = persistent(waiting)
        return result
    }

    convenience init(saved: Saved) {
        self.init()
        let size = saved.records.count
        records.reserveCapacity(size)
        sources.reserveCapacity(size)
        billables.reserveCapacity(size)
        index.reserveCapacity(size)
        for row in saved.records {
            index[row.key] = records.count
            records.append(row.record)
            billables.append(row.billable)
            sources.append(row.sources)
            if row.record.provider == .cursor { cursorKeyCountChanged(for: row.record.session, by: 1) }
        }
        for item in saved.limits { setLimits(item) }
        (codexPlan, codexPlanObserved) = (saved.codexPlan, saved.codexPlanObserved)
        for session in saved.turns { turns[session.id] = session }
        for session in saved.waiting { waiting[session.id] = session }
    }

    /// Keeps memory bounded to the history the island can show.
    func dropRecords(before date: Date) {
        guard records.contains(where: { $0.date < date }) else { return }
        keepRecords { records[$0].date >= date }
    }

    /// Takes back what logs gone or rewritten since they were read gave, as
    /// reading every log from its start would: a response only they held
    /// goes, one another log also holds stays. Their turns end without a
    /// notice.
    @discardableResult
    func forget(files: Set<String>) -> Bool {
        guard !files.isEmpty else { return false }
        let removed = removeTurns(for: files)
        return forgetUsage(files: files) || removed
    }

    private func removeTurns(for files: Set<String>) -> Bool {
        func belongs(_ key: String) -> Bool {
            if files.contains(key) { return true }
            for i in key.indices where key[i] == "#" {
                if files.contains(String(key[..<i])) { return true }
            }
            return false
        }
        let count = turns.count
        turns = turns.filter { !belongs($0.key) }
        waiting = waiting.filter { !belongs($0.key) }
        settled = settled.filter { !belongs($0.key) }
        return turns.count != count
    }

    /// Rebuild a rewritten transcript's counters without losing its observed turn.
    @discardableResult
    func forgetUsage(files: Set<String>) -> Bool {
        guard !files.isEmpty else { return false }
        var compact = false
        var updated = false
        for slot in sources.indices where sources[slot].contains(where: files.contains) {
            sources[slot].removeAll(where: files.contains)
            if sources[slot].isEmpty { compact = true }
            guard var copies = cursorCopies[slot] else { continue }
            for path in copies.keys where files.contains(path) { copies.removeValue(forKey: path) }
            cursorCopies[slot] = copies
            if selectCursorCopy(at: slot) { updated = true }
            if sources[slot].count < 2 { cursorCopies.removeValue(forKey: slot) }
        }
        if compact { keepRecords { !sources[$0].isEmpty } }
        return compact || updated
    }

    /// The logs holding a response that one of `files` also holds.
    func files(sharingWith files: Set<String>) -> Set<String> {
        var sharing = Set<String>()
        for list in sources where list.contains(where: files.contains) { sharing.formUnion(list) }
        return sharing
    }

    /// Every log that gave a response or holds a turn.
    var files: Set<String> {
        Set(sources.joined()).union(turns.keys).union(waiting.keys)
    }

    /// Compact all columns in source order. Until the last read finishes
    /// the write position can only trail the position being examined.
    private func keepRecords(where keep: (Int) -> Bool) {
        summary.invalidate()
        var destination = 0
        var mapping = Array(repeating: -1, count: records.count)
        for source in records.indices {
            if !keep(source) {
                if records[source].provider == .cursor {
                    cursorKeyCountChanged(for: records[source].session, by: -1)
                }
                cursorCopies[source] = nil
                continue
            }
            if source != destination {
                records[destination] = records[source]
                billables[destination] = billables[source]
                sources[destination] = sources[source]
                cursorCopies[destination] = cursorCopies.removeValue(forKey: source)
            }
            mapping[source] = destination
            destination += 1
        }
        let removed = records.count - destination
        records.removeLast(removed)
        billables.removeLast(removed)
        sources.removeLast(removed)
        index = index.compactMapValues { mapping[$0] < 0 ? nil : mapping[$0] }
    }
}

private extension AgentLiveSession {
    mutating func identify(_ name: String, _ workspace: String) {
        if !name.isEmpty { model = name }
        if !workspace.isEmpty { project = workspace }
    }
}

/// Where each agent keeps its session logs.
struct AgentLogRoot: Equatable {
    let provider: AgentProvider
    let url: URL

    /// Canonical, because file events report real paths: a folder kept as a
    /// link elsewhere, as dotfile setups do, would otherwise never match.
    static func all(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                    claudeProfile: ClaudeAccountProfile = ClaudeAccountProfile(),
                    providers: Set<AgentProvider> = Set(AgentProvider.allCases)) -> [AgentLogRoot] {
        let claude = providers.contains(.claude) ? claudeProfile.logURLs(home: home).map {
            AgentLogRoot(provider: .claude, url: canonical($0))
        } : []
        return claude + [(AgentProvider.codex, ".codex/sessions"), (.codex, ".codex/archived_sessions"),
         (.opencode, ".local/share/opencode"), (.copilot, ".copilot/session-state"),
         (.cursor, ".cursor/projects")].compactMap { provider, path in
            guard providers.contains(provider) else { return nil }
            return AgentLogRoot(provider: provider, url: canonical(home.appending(path: path, directoryHint: .isDirectory)))
        }
    }

    /// The path the file system reports for `url`; the path as given while
    /// nothing exists there yet.
    static func canonical(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    var exists: Bool {
        if provider == .cursor { return CursorTranscriptAccess(root: url).exists }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    /// Discovery and live file events admit the same provider-specific logs.
    func accepts(_ path: String) -> Bool {
        let root = url.path + "/"
        guard path.hasPrefix(root) else { return false }
        if provider == .opencode { return path == url.appending(path: AgentOpenCodeReader.database).path }
        guard path.hasSuffix(".jsonl") else { return false }
        guard provider == .cursor || provider == .copilot else { return true }
        let parts = path.dropFirst(root.count).split(separator: "/", omittingEmptySubsequences: false)
        func visible(_ component: Substring) -> Bool { !component.isEmpty && component.first != "." }
        guard let folder = parts.first, visible(folder) else { return false }
        switch (provider, parts.count) {
        case (.copilot, 2): return parts[1] == "events.jsonl"
        case (.cursor, 3), (.cursor, 4):
            guard parts[1] == "agent-transcripts", visible(parts[2]) else { return false }
            return parts.count == 3 || parts[3] == parts[2] + ".jsonl"
        default: return false
        }
    }
}

/// The two on-disk layouts for one Cursor session. Newer versions may leave
/// the old flat copy in place after moving a conversation into its own folder.
struct CursorTranscriptFiles {
    let flat: URL
    let nested: URL

    init(directory: URL, session: String) {
        let filename = session + ".jsonl"
        flat = directory.appending(path: filename, directoryHint: .notDirectory)
        nested = directory.appending(path: session, directoryHint: .isDirectory)
            .appending(path: filename, directoryHint: .notDirectory)
    }

    /// `path` has already been admitted by the Cursor log root.
    init(path: String) {
        let file = URL(fileURLWithPath: path, isDirectory: false)
        let parent = file.deletingLastPathComponent()
        let session = file.deletingPathExtension().lastPathComponent
        let nested = parent.lastPathComponent == session && parent.deletingLastPathComponent().lastPathComponent == "agent-transcripts"
        self.init(directory: nested ? parent.deletingLastPathComponent() : parent, session: session)
    }

    func preferred(in access: CursorTranscriptAccess) -> (path: String, modified: Date)? {
        for file in [nested, flat] {
            if let info = access.info(at: file.path) {
                return (file.path, AgentLogCursor.modificationDate(info))
            }
        }
        return nil
    }

    /// On a move or deletion, remove the old cursor, turn and activity
    /// together before reading the selected copy. A change to either filename
    /// can be the first event macOS delivers.
    func select(root: URL, cursors: inout [String: AgentLogCursor], store: AgentUsageStore) -> (path: String?, changed: Bool) {
        let selected = preferred(in: CursorTranscriptAccess(root: root))?.path
        var removed = false
        for path in [flat.path, nested.path] where path != selected {
            if cursors.removeValue(forKey: path) != nil {
                store.forget(files: [path])
                removed = true
            }
        }
        return (selected, removed)
    }
}

/// The Claude sessions with a process, from the `sessions/<pid>.json` record
/// Claude Code keeps beside its logs while it runs. A process that exits
/// removes its record; one that is killed leaves it behind.
struct AgentSessionRegistry: Equatable {
    /// Session ids, which name their log files, with a running process.
    var running: Set<String> = []
    /// Session ids whose recorded process no longer runs.
    var ended: Set<String> = []
    /// False when a record could not be read, as while it is being written,
    /// so a missing session proves nothing.
    var complete = true
    /// A sessions folder could be listed, so this Claude Code keeps records.
    var listed = false

    /// `folders` are the `sessions` folders beside each Claude log root.
    static func read(_ folders: [URL], isRunning: (Int32) -> Bool = AgentSessionRegistry.isRunning) -> AgentSessionRegistry {
        var registry = AgentSessionRegistry()
        for folder in folders {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            registry.listed = true
            for item in items where item.hasSuffix(".json") && Int32(item.dropLast(5)) != nil {
                registry.observe(folder.appending(path: item), running: isRunning)
            }
        }
        return registry
    }

    /// A session may have moved to another process while the stale record
    /// still exists. Once a live PID is observed it wins for this scan.
    private mutating func observe(_ file: URL, running check: (Int32) -> Bool) {
        guard let data = try? Data(contentsOf: file), data.count < 65_536,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["sessionId"] as? String, !id.isEmpty,
              let pid = object["pid"] as? Int else {
            complete = false
            return
        }
        if let domain = object["pidDomain"] as? String, domain != "darwin" { return }
        if check(Int32(clamping: pid)) {
            running.insert(id)
            ended.remove(id)
        } else if !running.contains(id) {
            ended.insert(id)
        }
    }

    static func isRunning(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }
}

/// How far into one log file reading has got.
final class AgentLogCursor {
    let path: String
    let provider: AgentProvider
    let cursorAccess: CursorTranscriptAccess?
    /// Subagents report to a turn another file tracks.
    var tracksTurns: Bool {
        provider == .claude ? parent == nil : (provider == .codex ? !state.codexSubagent : true)
    }
    /// The session log a Claude subagent works for.
    let parent: String?
    /// Replies still being written and the rows read last, for a database.
    var openCode = AgentOpenCodeProgress()
    var offset: UInt64 = 0
    var identity: UInt64 = 0
    var pending = Data()
    var discarding = false
    var state = AgentLogState()
    /// Matches an open prompt across rewrites in this process. Never archived.
    var cursorPromptFingerprint: UInt64?
    var cursorPrefix = CursorTranscriptPrefix()
    private weak var coverageStore: AgentUsageStore?
    fileprivate var cachedCoverage: (revision: UInt64, activity: CursorTranscriptActivity)?
    /// Restored copies share one archived total. Replay to recover each file's own contribution.
    var needsUsageReplay = false
    var modified = Date.distantPast
    /// Set when the log turned out replaced, cut short or written again after
    /// part of it was read. What its old contents gave is still counted, so
    /// its progress is not saved: the next launch reads it as rewritten.
    private(set) var restarted = false
    /// The log of the thread a Codex subagent works for, and how many logs
    /// there were when it was looked for. Not saved: a relaunch looks again.
    private var codexParentLog: String?
    private var codexParentSearch = -1

    init(path: String, provider: AgentProvider, cursorRoot: URL? = nil) {
        self.path = path
        self.provider = provider
        cursorAccess = provider == .cursor ? cursorRoot.map { CursorTranscriptAccess(root: $0) } : nil
        let parent = provider == .claude ? AgentLogCursor.parent(of: path) : nil
        self.parent = parent
        if provider == .cursor { CursorReader.adopt(path: path, into: &state) }
    }

    /// The log whose turn a Codex subagent's responses count toward. It can
    /// be read after the subagent's or move, and a reverted thread goes on in
    /// a new log, so it is looked for again when a log turns up or the one
    /// found goes away; the one written last is the thread's current log.
    func codexParent(among cursors: [String: AgentLogCursor]) -> String? {
        guard provider == .codex, !state.codexRoot.isEmpty, !tracksTurns else { return nil }
        if codexParentSearch != cursors.count || codexParentLog.map({ cursors[$0] == nil }) == true {
            codexParentSearch = cursors.count
            codexParentLog = cursors.values
                .filter { $0.provider == .codex && $0.tracksTurns && $0.state.session == state.codexRoot }
                .max { $0.modified < $1.modified }?.path
        }
        return codexParentLog
    }

    /// Resolving missing response IDs against other copies is necessary only after a change.
    func transcriptActivity(in store: AgentUsageStore) -> CursorTranscriptActivity {
        guard !state.cursorUnmeteredResponses.isEmpty else { return store.transcriptActivity(for: state) }
        let revision = store.cursorUsageRevision(for: state.session)
        if coverageStore === store, let cachedCoverage, cachedCoverage.revision == revision { return cachedCoverage.activity }
        let activity = store.transcriptActivity(for: state)
        coverageStore = store
        cachedCoverage = (revision, activity)
        return activity
    }

    @discardableResult
    func dropCursorCoverage(before horizon: Date) -> Bool {
        guard state.dropCursorCoverage(before: horizon) else { return false }
        cachedCoverage = nil
        return true
    }

    /// Where reading stopped, at a line boundary: a line still being written
    /// is read again whole from the file.
    struct Saved: Equatable {
        let path: String
        let provider: AgentProvider
        let offset: UInt64
        let identity: UInt64
        let discarding: Bool
        let modified: Date
        let state: AgentLogState
        /// Tells the log that was read from one rewritten in place, which
        /// keeps its inode.
        let fingerprint: UInt64
        /// Cursor's fingerprint covers every committed byte. Its edge sample
        /// is a shortcut for an unchanged file with no outstanding checks.
        let cursorSample: UInt64?
    }

    /// The fingerprint taken right after reading, so saved progress
    /// describes the bytes as they were read, not as they are when saving.
    private var fingerprinted: (offset: UInt64, identity: UInt64, value: UInt64)?

    /// Where a resumed read picks up: the start of a line still being
    /// written, or past a line too long to keep.
    fileprivate var boundary: UInt64 { discarding ? offset : offset - UInt64(pending.count) }

    /// Reads the log again from its start.
    func startOver(identity: UInt64) {
        if offset > 0 { restarted = true }
        self.identity = identity
        offset = 0
        pending = Data()
        discarding = false
        state = AgentLogState()
        cursorPromptFingerprint = nil
        cursorPrefix = CursorTranscriptPrefix()
        cachedCoverage = nil
        if provider == .cursor { CursorReader.adopt(path: path, into: &state) }
        fingerprinted = nil
        codexParentSearch = -1
    }

    private func fingerprint(upTo end: UInt64, descriptor: Int32? = nil) -> UInt64? {
        if let descriptor { return AgentLogReader.fingerprint(descriptor, upTo: end) }
        if provider == .cursor {
            guard let file = cursorAccess?.openFile(at: path) else { return nil }
            return file.fingerprint(upTo: end)
        }
        return AgentLogReader.fingerprint(path, upTo: end)
    }

    func fingerprintRead(descriptor: Int32? = nil) {
        let end = boundary
        if let taken = fingerprinted, taken.offset == end, taken.identity == identity { return }
        fingerprinted = fingerprint(upTo: end, descriptor: descriptor).map { (end, identity, $0) }
    }

    static func modificationDate(_ file: stat) -> Date {
        Date(timeIntervalSince1970: TimeInterval(file.st_mtimespec.tv_sec)
             + TimeInterval(file.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    /// False once the log no longer holds what was read: written again in
    /// place, perhaps past where reading stopped, which its size and inode
    /// alone do not show.
    func holdsWhatWasRead(descriptor: Int32?) -> Bool {
        guard let taken = fingerprinted, taken.identity == identity else { return true }
        return fingerprint(upTo: taken.offset, descriptor: descriptor) == taken.value
    }

    var saved: Saved {
        let end = boundary
        let sample: UInt64
        if let taken = fingerprinted, taken.offset == end, taken.identity == identity {
            sample = taken.value
        } else {
            sample = self.fingerprint(upTo: end) ?? 0
            fingerprinted = (end, identity, sample)
        }
        return Saved(path: path, provider: provider, offset: end, identity: identity, discarding: discarding,
                     modified: modified, state: state, fingerprint: provider == .cursor ? cursorPrefix.boundaryChecksum : sample,
                     cursorSample: provider == .cursor && !cursorPrefix.needsVerification ? sample : nil)
    }

    /// Nil when the path no longer holds the log that was read up to the
    /// saved offset: replaced by another file, or cut short and written
    /// again in place.
    convenience init?(saved: Saved, cursorRoot: URL? = nil, shouldContinue: () -> Bool = { true }) {
        guard let sample = Self.verifiedSample(saved, root: cursorRoot, shouldContinue: shouldContinue) else { return nil }
        self.init(path: saved.path, provider: saved.provider, cursorRoot: cursorRoot)
        offset = saved.offset
        identity = saved.identity
        discarding = saved.discarding
        modified = saved.modified
        state = saved.state
        fingerprinted = (saved.offset, saved.identity, sample)
        if provider == .cursor { cursorPrefix = CursorTranscriptPrefix(restoring: saved.fingerprint) }
    }

    private static func verifiedSample(_ checkpoint: Saved, root: URL?, shouldContinue: () -> Bool) -> UInt64? {
        guard checkpoint.provider == .cursor else {
            var metadata = stat()
            guard stat(checkpoint.path, &metadata) == 0, UInt64(metadata.st_ino) == checkpoint.identity,
                  let digest = AgentLogReader.fingerprint(checkpoint.path, upTo: checkpoint.offset),
                  digest == checkpoint.fingerprint else { return nil }
            return digest
        }
        guard let root, let log = CursorTranscriptAccess(root: root).openFile(at: checkpoint.path),
              UInt64(log.info.st_ino) == checkpoint.identity,
              let sampled = log.fingerprint(upTo: checkpoint.offset) else { return nil }
        if checkpoint.cursorSample == sampled, checkpoint.offset == UInt64(max(0, log.info.st_size)),
           checkpoint.modified == modificationDate(log.info) { return sampled }
        let matches = CursorTranscriptPrefix.matches(log, upTo: checkpoint.offset, checksum: checkpoint.fingerprint,
                                                     shouldContinue: shouldContinue)
        return matches == true ? sampled : nil
    }

    /// Claude Code keeps a session's subagents in `<session>/subagents/`,
    /// beside the session's own `<session>.jsonl`.
    static func parent(of path: String) -> String? {
        guard let range = path.range(of: "/subagents/", options: .backwards) else { return nil }
        return String(path[..<range.lowerBound]) + ".jsonl"
    }
}

enum AgentLogReader {
    static let chunkSize = 4 << 20
    /// A line longer than this is a pasted file or a tool's output, never a
    /// usage record; it is skipped rather than held in memory.
    static let maximumLine = 32 << 20

    /// How far back the slow sweep looks: at every log, however long it was
    /// quiet. An agent that keeps its log open, as Codex does, can write for
    /// hours without a file event, and a conversation resumed after days of
    /// silence was otherwise never read again. A log that has not grown costs
    /// a `stat`.
    static let sweepWindow: TimeInterval = .infinity

    static func isLog(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name == AgentOpenCodeReader.database || name == AgentOpenCodeReader.database + "-wal" { return true }
        return path.hasSuffix(".jsonl")
    }

    /// Cursor can replace a transcript at the end of a turn. During a replay,
    /// keep only the final turn. Only a turn that was already open can finish
    /// with a notice, using the start observed before the rewrite.
    static func readCursor(_ cursor: AgentLogCursor, into store: AgentUsageStore, now: Date,
                           since horizon: Date = .distantPast, shouldContinue: () -> Bool = { true }, report: (AgentUsageEvent) -> Void) -> Bool {
        guard shouldContinue() else { return false }
        let path = cursor.path
        guard let file = cursor.cursorAccess?.openFile(at: path) else {
            let visible = cursor.state.cursorLastActivity != nil
            cursor.startOver(identity: 0)
            return store.forget(files: [path]) || visible
        }
        let oldest = max(now.addingTimeInterval(-AgentUsageSnapshot.historyDuration), horizon)
        var changed = cursor.dropCursorCoverage(before: oldest)
        var replay = TranscriptReplay(cursor)
        defer {
            if !cursor.state.turnOpen { cursor.cursorPromptFingerprint = nil }
        }
        func deliver(_ entries: [AgentLogEntry]) {
            let notices = store.apply(entries, file: path, provider: .cursor, tracksTurns: true,
                                      modified: cursor.modified, now: now)
            notices.forEach(report)
        }
        readRegularFile(cursor, secured: file, shouldContinue: shouldContinue, onRestart: {
            guard replay.restart(cursor, file: file, shouldContinue: shouldContinue) else { return false }
            if cursor.offset > 0 && store.forgetUsage(files: [path]) { changed = true }
            return true
        }) { line in
            cursor.cachedCoverage = nil
            let ordinal = cursor.state.cursorPromptCount
            let reader = CursorReader(replaying: replay.active, coverageWindow: (oldest, now))
            let entries = reader.parse(line, state: &cursor.state, now: min(now, cursor.modified))
            guard !entries.isEmpty else { return }
            changed = true
            if ordinal != cursor.state.cursorPromptCount {
                cursor.cursorPromptFingerprint = CursorReader.promptFingerprint(line)
            }
            for event in entries {
                switch event {
                case .usage(_, let response, _):
                    // Sparse metering belongs in history only.
                    if response.date >= horizon && response.date <= now {
                        store.apply([event], file: path, provider: .cursor, tracksTurns: false,
                                    modified: cursor.modified, now: now)
                    }
                case .usageModel: deliver([event])
                default:
                    if replay.active { replay.observe(event) }
                    else { deliver([event]) }
                }
            }
        }
        guard replay.active else { return changed }
        guard shouldContinue(), UInt64(max(0, file.info.st_size)) == cursor.offset else {
            cursor.startOver(identity: cursor.identity)
            return store.forget(files: [path]) || changed
        }
        let updates = replay.resolve(cursor, store: store, observed: min(cursor.modified, now))
        for update in updates {
            if case .turnEnded = update { changed = true }
            deliver([update])
        }
        return changed || replay.lastActivity != cursor.state.cursorLastActivity
    }

    /// Replaying a replacement file can describe several past turns. Hold
    /// their transitions until the whole transcript is available, and compare
    /// only the last prompt with the one that was open before the read.
    private struct TranscriptReplay {
        let lastActivity: Date?
        let open: Bool
        let ordinal: Int
        let time: Date?
        let fingerprint: UInt64?
        var active: Bool
        private var samePrefix = false
        private var began: Date?
        private var success = false

        init(_ log: AgentLogCursor) {
            active = log.offset == 0
            lastActivity = log.state.cursorLastActivity
            open = log.state.turnOpen
            ordinal = log.state.cursorPromptCount
            time = log.state.cursorPromptTimestamp
            fingerprint = log.cursorPromptFingerprint
        }

        mutating func restart(_ log: AgentLogCursor, file: CursorTranscriptAccess.File,
                              shouldContinue: () -> Bool) -> Bool {
            // A restored archive has no prompt fingerprint. Verify the
            // committed prefix before clearing any cached usage.
            if open && fingerprint == nil && log.offset > 0 {
                let checksum = log.cursorPrefix.boundaryChecksum
                guard let intact = CursorTranscriptPrefix.matches(file, upTo: log.boundary,
                    checksum: checksum, shouldContinue: shouldContinue) else { return false }
                samePrefix = intact
            }
            active = true
            return true
        }

        mutating func observe(_ event: AgentLogEntry) {
            switch event {
            case let .turnBegan(start):
                began = start
                success = false
            case let .turnEnded(_, completed, _):
                success = completed
            default: break
            }
        }

        func resolve(_ log: AgentLogCursor, store: AgentUsageStore, observed: Date) -> [AgentLogEntry] {
            let state = log.state
            let matches = fingerprint.map { $0 == log.cursorPromptFingerprint } ?? samePrefix
            let same = open && matches && ordinal > 0 && ordinal == state.cursorPromptCount
                && time == state.cursorPromptTimestamp
            guard state.turnOpen, let began, let last = state.cursorLastActivity else {
                return open ? [.turnEnded(observed, completed: same && success, duration: nil)] : []
            }
            var updates: [AgentLogEntry] = []
            let tracked = store.turns[log.path] != nil || store.waiting[log.path] != nil
            if !same || !tracked {
                store.forget(file: log.path)
                updates.append(.turnBegan(store.reportsTransitions ? observed : began))
            }
            updates.append(.turnActive(last))
            updates.append(.turnContext(model: "", project: state.project))
            return updates
        }
    }

    /// A hash of the log's first and last few kilobytes before `offset`, and
    /// of the offset itself. A log rewritten with a different start, or
    /// different lines just before where reading stopped, no longer matches.
    /// Nil when the file cannot be read that far.
    static func fingerprint(_ path: String, upTo offset: UInt64) -> UInt64? {
        // Without O_NONBLOCK a FIFO named like a log would block the open,
        // and a stop waiting for the usage queue with it.
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return fingerprint(descriptor, upTo: offset)
    }

    static func fingerprint(_ descriptor: Int32, upTo offset: UInt64) -> UInt64? {
        guard offset <= UInt64(Int64.max) else { return nil }
        let span: UInt64 = 4096
        // FNV-1a: stable across launches, unlike `Hasher`.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ bytes: UnsafeRawBufferPointer) {
            for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        }
        withUnsafeBytes(of: offset.littleEndian, mix)
        var buffer = [UInt8](repeating: 0, count: Int(span))
        for start in [0, offset - min(span, offset)] {
            let length = Int(min(span, offset - start))
            let read = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, length, off_t(start)) }
            guard read == length else { return nil }
            buffer.withUnsafeBytes { mix(UnsafeRawBufferPointer(rebasing: $0[..<length])) }
        }
        return hash
    }

    /// Log files changed since `horizon`, newest last so live turns settle
    /// on the most recent state. Claude subagents come after every session,
    /// so the turn each one works for already stands when its responses are
    /// read.
    static func discover(_ roots: [AgentLogRoot], since horizon: Date) -> [(path: String, provider: AgentProvider)] {
        typealias Log = (path: String, provider: AgentProvider, date: Date)
        var main: [Log] = []
        var children: [Log] = []
        let metadata: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]

        func consider(_ url: URL, in root: AgentLogRoot) {
            guard root.accepts(url.path), let info = try? url.resourceValues(forKeys: metadata),
                  info.isRegularFile == true, let time = info.contentModificationDate, time >= horizon else { return }
            let log: Log = (url.path, root.provider, time)
            if root.provider == .claude && AgentLogCursor.parent(of: log.path) != nil {
                children.append(log)
            } else {
                main.append(log)
            }
        }

        let manager = FileManager.default
        for root in roots {
            switch root.provider {
            case .cursor:
                visitTranscripts(root.url) { path, date in
                    if date >= horizon { main.append((path, .cursor, date)) }
                }
            case .opencode:
                guard root.exists else { continue }
                let db = root.url.appending(path: AgentOpenCodeReader.database).path
                if let date = AgentOpenCodeReader.modified(db), date >= horizon { main.append((db, .opencode, date)) }
            case .copilot:
                // Session folders may also contain an entire checkout.
                guard root.exists, let folders = try? manager.contentsOfDirectory(at: root.url,
                    includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { continue }
                for folder in folders { consider(folder.appending(path: "events.jsonl"), in: root) }
            case .claude, .codex:
                guard root.exists, let walk = manager.enumerator(at: root.url, includingPropertiesForKeys: Array(metadata),
                                                               options: .skipsPackageDescendants) else { continue }
                for case let path as URL in walk where path.path.hasSuffix(".jsonl") {
                    consider(path, in: root)
                }
            }
        }
        main.sort { $0.date < $1.date }
        children.sort { $0.date < $1.date }
        var logs = main.map { ($0.path, $0.provider) }
        logs.append(contentsOf: children.lazy.map { ($0.path, $0.provider) })
        return logs
    }

    private static func visitTranscripts(_ root: URL, visit: (String, Date) -> Void) {
        let access = CursorTranscriptAccess(root: root)
        for project in access.entries(at: []) {
            let components = [project, "agent-transcripts"]
            let folder = components.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
            var checked = Set<String>()
            for item in access.entries(at: components) {
                let session = item.hasSuffix(".jsonl") ? String(item.dropLast(6)) : item
                guard checked.insert(session).inserted else { continue }
                let paths = CursorTranscriptFiles(directory: folder, session: session)
                if let selected = paths.preferred(in: access) { visit(selected.path, selected.modified) }
            }
        }
    }

    /// Reads what was appended since the last call and hands over each
    /// complete line. A replaced or truncated file starts over.
    /// A database has no files to leave out, so its first read starts at
    /// `horizon` instead.
    static func readAppended(_ cursor: AgentLogCursor, since horizon: Date = .distantPast,
                             shouldContinue: () -> Bool = { true },
                             including: ((Data, Range<Int>) -> Bool)? = nil, line: (Data) -> Void) {
        guard shouldContinue() else { return }
        let secured: CursorTranscriptAccess.File?
        switch cursor.provider {
        case .opencode:
            AgentOpenCodeReader.readAppended(cursor, since: horizon, shouldContinue: shouldContinue, line: line)
            return
        case .cursor:
            guard let file = cursor.cursorAccess?.openFile(at: cursor.path) else { return }
            secured = file
        default: secured = nil
        }
        readRegularFile(cursor, secured: secured, shouldContinue: shouldContinue, including: including, line: line)
    }

    private static func readRegularFile(_ cursor: AgentLogCursor, secured: CursorTranscriptAccess.File?,
                                        shouldContinue: () -> Bool, onRestart: () -> Bool = { true },
                                        including: ((Data, Range<Int>) -> Bool)? = nil, line: (Data) -> Void) {
        guard let info = metadata(for: cursor, secured: secured) else { return }
        let size = UInt64(max(0, info.st_size))
        let identity = UInt64(info.st_ino)
        let modified = AgentLogCursor.modificationDate(info)
        let sameSizeRewrite = cursor.provider == .cursor && size == cursor.offset && cursor.modified != modified
        func cursorPrefixChanged() -> Bool {
            guard let secured else { return false }
            return !cursor.cursorPrefix.matches(secured, offset: cursor.offset, grew: size > cursor.offset)
        }
        // A same-length edit can change counters in the unsampled middle.
        if cursor.needsUsageReplay || identity != cursor.identity || size < cursor.offset || sameSizeRewrite
            || (size > cursor.offset && !cursor.holdsWhatWasRead(descriptor: secured?.handle.fileDescriptor))
            || cursorPrefixChanged() {
            guard onRestart() else { return }
            cursor.needsUsageReplay = false
            cursor.startOver(identity: identity)
        }
        cursor.modified = modified
        defer { cursor.fingerprintRead(descriptor: secured?.handle.fileDescriptor) }
        guard size > cursor.offset, let handle = secured?.handle ?? FileHandle(forReadingAtPath: cursor.path) else { return }
        defer { if secured == nil { try? handle.close() } }
        do {
            try handle.seek(toOffset: cursor.offset)
            while cursor.offset < size, shouldContinue() {
                let limit = Int(min(size - cursor.offset, UInt64(chunkSize)))
                let consumed = try autoreleasepool { () throws -> Int in
                    guard let bytes = try handle.read(upToCount: limit), !bytes.isEmpty else { return 0 }
                    cursor.offset += UInt64(bytes.count)
                    split(bytes, cursor: cursor, including: including, line: line)
                    if secured != nil { cursor.cursorPrefix.append(bytes, pending: cursor.pending.count) }
                    return bytes.count
                }
                if consumed == 0 { return }
            }
        } catch {
            // Preserve the last consumed offset for the next poll.
            return
        }
    }

    private static func metadata(for log: AgentLogCursor, secured: CursorTranscriptAccess.File?) -> stat? {
        if let secured { return secured.info }
        var result = stat()
        guard log.provider != .cursor, stat(log.path, &result) == 0,
              result.st_mode & S_IFMT == S_IFREG else { return nil }
        return result
    }

    /// Skip unrelated payloads before copying a line. Only top-level event
    /// types count, including in whitespace-formatted logs or nested results.
    static func copilotHistoryLine(_ buffer: Data, range: Range<Int>) -> Bool {
        guard let type = AgentLogObject(buffer, range: range)?.string("type") else { return false }
        return AgentLogParser.copilotEvent(type)
    }

    /// Streams every structural event so responses keep their original date
    /// and model, and the final turn state is restored. The line filter keeps
    /// unrelated workspace output from being copied or decoded.
    static func readCopilotHistory(_ cursor: AgentLogCursor, shouldContinue: () -> Bool = { true },
                                   line: (Data) -> Void) {
        readAppended(cursor, shouldContinue: shouldContinue, including: copilotHistoryLine, line: line)
    }

    private static func split(_ chunk: Data, cursor: AgentLogCursor,
                              including: ((Data, Range<Int>) -> Bool)?, line: (Data) -> Void) {
        let carried = cursor.pending.count
        var buffer = cursor.pending
        if carried == 0 { buffer = chunk } else { buffer.append(chunk) }
        var start = 0
        // Scan only new bytes. Emit each complete line immediately so
        // memory stays bounded even for chunks full of tiny events.
        chunk.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count, let lf = memchr(base + offset, 10, bytes.count - offset) {
                let end = base.distance(to: UnsafeRawPointer(lf))
                let range = start..<(carried + end)
                offset = end + 1
                start = carried + offset
                if cursor.discarding {
                    cursor.discarding = false
                } else if (1...maximumLine).contains(range.count), including?(buffer, range) != false {
                    line(buffer.subdata(in: range))
                }
            }
        }
        let remaining = buffer.count - start
        cursor.discarding = cursor.discarding || remaining > maximumLine
        if cursor.discarding || remaining == 0 {
            cursor.pending = Data()
        } else if start == 0 {
            cursor.pending = buffer
        } else {
            cursor.pending = buffer.subdata(in: start..<buffer.count)
        }
    }
}

/// File-level change notifications for the log folders, delivered on the
/// usage queue. The system coalesces bursts, so a busy agent costs one
/// callback a second at most.
final class AgentLogWatcher {
    private var stream: FSEventStreamRef?
    private let queue: DispatchQueue
    private let handler: ([String], Bool) -> Void

    init(queue: DispatchQueue, handler: @escaping (_ paths: [String], _ rescan: Bool) -> Void) {
        self.queue = queue
        self.handler = handler
    }

    deinit { stop() }

    @discardableResult
    func start(_ paths: [String]) -> Bool {
        stop()
        guard !paths.isEmpty else { return false }
        // The stream holds the watcher until it is released, so a callback
        // already queued can never outlive it.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<AgentLogWatcher>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<AgentLogWatcher>.fromOpaque(info).release()
            },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<AgentLogWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                                                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            let rescan = (0..<count).contains { flags[$0] & lost != 0 }
            watcher.handler(changed, rescan)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagWatchRoot)
        guard let created = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, paths as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else {
            return false
        }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        return true
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
