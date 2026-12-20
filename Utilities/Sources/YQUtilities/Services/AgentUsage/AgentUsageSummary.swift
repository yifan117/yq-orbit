// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Find the upper time boundary and index prior windows once per comparison.
// YQ modification 2026-12-20 — Share calendar aggregation and separate rolling usage and transcript coverage.

import Foundation

enum AgentPeriod: String, CaseIterable, Identifiable {
    case today, week, month

    var id: String { rawValue }
    var days: Int {
        switch self {
        case .today: return 1
        case .week: return 7
        case .month: return 30
        }
    }
}

struct AgentTotals: Equatable {
    var tokens = AgentTokens()
    var cost = 0.0
    var savings = 0.0
    var requests = 0
    /// Responses from a model without a known price, left out of `cost`.
    var unpriced = 0
    /// A Cursor reply in this total's scope had no usable counters.
    var includesUnmeteredCursorActivity = false

    var hasPartialCost: Bool { unpriced > 0 || includesUnmeteredCursorActivity }

    mutating func add(_ record: AgentUsageRecord) {
        tokens += record.tokens
        requests += max(0, record.requests)
        savings += record.savings
        if let price = record.cost { cost += price } else { unpriced += 1 }
    }

    static func += (lhs: inout AgentTotals, rhs: AgentTotals) {
        lhs.tokens += rhs.tokens
        lhs.cost += rhs.cost
        lhs.savings += rhs.savings
        lhs.requests += rhs.requests
        lhs.unpriced += rhs.unpriced
        lhs.includesUnmeteredCursorActivity = lhs.includesUnmeteredCursorActivity || rhs.includesUnmeteredCursorActivity
    }

    /// Cost when every response had a price, tokens otherwise, so shares
    /// and bars never compare dollars with token counts.
    func weight(byCost: Bool) -> Double { byCost ? cost : Double(tokens.total) }
}

/// One row of a breakdown: a model or a project.
struct AgentShare: Equatable, Identifiable {
    let id: String
    let name: String
    let provider: AgentProvider?
    var totals: AgentTotals
}

struct AgentPeriodUsage: Equatable {
    var total = AgentTotals()
    var byProvider: [AgentProvider: AgentTotals] = [:]
    var models: [AgentShare] = []
    var projects: [AgentShare] = []

    /// Whether every recorded usage entry in the period could be priced.
    var fullyPriced: Bool { total.unpriced == 0 }
}

/// A day or an hour of use.
struct AgentBucket: Equatable, Identifiable {
    let start: Date
    var byProvider: [AgentProvider: AgentTotals] = [:]
    var observedCursorActivity = false
    var id: Date { start }

    var total: AgentTotals {
        byProvider.values.reduce(into: AgentTotals(includesUnmeteredCursorActivity: observedCursorActivity)) { $0 += $1 }
    }
}

/// Claude's allowance renews five hours after the first request that
/// follows a renewal. Local activity alone places that window closely.
struct AgentBlock: Equatable {
    let start: Date
    let end: Date
    var totals: AgentTotals
}

struct CursorTranscriptActivity {
    let project: String
    var minutes = IndexSet()
    var modelMinutes: [String: Int] = [:]
    /// An undated replay supplies only an upper bound.
    var undatedThrough: Date?
}

struct AgentUsageSnapshot: Equatable {
    static let dayCount = 91
    static let historyDuration = TimeInterval(dayCount) * 86_400

    var loaded = false
    var now = Date.distantPast
    var periods: [AgentPeriod: AgentPeriodUsage] = [:]
    /// Oldest first, ending with today.
    var days: [AgentBucket] = []
    /// Today's hours, from midnight.
    var hours: [AgentBucket] = []
    var limits: [AgentProvider: AgentLimits] = [:]
    var plans: [AgentProvider: AgentPlan] = [:]
    var live: [AgentLiveSession] = []
    var claudeBlock: AgentBlock?
    /// The last half hour, scaled to an hour.
    var burnRate: [AgentProvider: AgentTotals] = [:]
    var lastActivity: [AgentProvider: Date] = [:]
    /// Providers with anything on disk: usage, limits or a turn.
    var seen: Set<AgentProvider> = []
    /// The enabled Cursor transcript root can exist before the first session.
    var cursorProjectsFound = false
    private(set) var hasUndatedCursorActivity = false

    func usage(_ period: AgentPeriod) -> AgentPeriodUsage { periods[period] ?? AgentPeriodUsage() }
    func working(_ provider: AgentProvider) -> [AgentLiveSession] { live.filter { $0.provider == provider } }

    var historyTotal: AgentTotals {
        days.reduce(into: AgentTotals(includesUnmeteredCursorActivity: hasUndatedCursorActivity)) { $0 += $1.total }
    }

    func hasPartialCost(_ period: AgentPeriod) -> Bool {
        let usage = usage(period)
        return hasPartialCost(usage.total, byProvider: usage.byProvider)
    }

    func hasPartialCost(_ total: AgentTotals, byProvider: [AgentProvider: AgentTotals]) -> Bool {
        total.hasPartialCost || (seen == [.cursor] && byProvider[.cursor] == nil)
    }

    /// Apply gaps to a copy of published totals. A gap can flag a row but
    /// cannot create a measured provider, project or model.
    mutating func includeCursorActivity(_ activity: [CursorTranscriptActivity]) {
        guard !activity.isEmpty, !days.isEmpty else { return }
        let calendarDays = days.map(\.start)
        let clockHours = hours.map(\.start)
        let cutoff = Int(floor(now.timeIntervalSince1970 / 60))
        var gaps = CursorGaps()
        for log in activity {
            if let bound = log.undatedThrough, bound <= now,
               let day = AgentUsageSummary.index(of: bound, in: calendarDays) {
                hasUndatedCursorActivity = true
                gaps.latest = max(gaps.latest, day)
            }
            guard let day = gaps.collect(log.minutes, through: cutoff, starts: calendarDays, hourly: false) else {
                continue
            }
            if day == calendarDays.count - 1 {
                _ = gaps.collect(log.minutes, through: cutoff, starts: clockHours, hourly: true)
            }
            gaps.latest = max(gaps.latest, day)
            if !log.project.isEmpty {
                gaps.projects[log.project] = max(day, gaps.projects[log.project] ?? -1)
            }
            for (model, minute) in log.modelMinutes where minute <= cutoff {
                let time = Date(timeIntervalSince1970: 60 * Double(minute))
                guard let observed = AgentUsageSummary.index(of: time, in: calendarDays) else { continue }
                let name = AgentPricing.displayName(model)
                gaps.models[name] = max(observed, gaps.models[name] ?? -1)
            }
        }
        guard gaps.latest >= 0 else { return }
        seen.insert(.cursor)
        for day in gaps.days { days[day].markGap() }
        for hour in gaps.hours { hours[hour].markGap() }
        for period in AgentPeriod.allCases {
            let first = max(0, days.count - period.days)
            if gaps.latest >= first { gaps.apply(to: &periods[period], since: first) }
        }
    }

    private struct CursorGaps {
        var latest = -1
        var projects: [String: Int] = [:]
        var models: [String: Int] = [:]
        var days = IndexSet()
        var hours = IndexSet()

        /// Walk backwards by occupied bucket. Even a continuous range of
        /// minutes needs only one lookup per day or hour.
        mutating func collect(_ minutes: IndexSet, through end: Int, starts: [Date], hourly: Bool) -> Int? {
            guard end >= 0, !minutes.isEmpty else { return nil }
            var minute = minutes.integerLessThanOrEqualTo(end)
            var newest: Int?
            while let value = minute {
                let time = Date(timeIntervalSince1970: Double(value) * 60)
                guard let slot = AgentUsageSummary.index(of: time, in: starts) else { break }
                if newest == nil { newest = slot }
                if hourly { hours.insert(slot) } else { days.insert(slot) }
                guard slot > 0 else { break }
                let start = Int(ceil(starts[slot].timeIntervalSince1970 / 60))
                guard start > 0 else { break }
                minute = minutes.integerLessThan(min(start, value))
            }
            return newest
        }

        func apply(to usage: inout AgentPeriodUsage?, since first: Int) {
            guard var result = usage else { return }
            result.total.includesUnmeteredCursorActivity = true
            result.byProvider[.cursor]?.includesUnmeteredCursorActivity = true
            for i in result.models.indices {
                let row = result.models[i]
                if row.provider == .cursor, (models[row.name] ?? -1) >= first {
                    result.models[i].totals.includesUnmeteredCursorActivity = true
                }
            }
            for i in result.projects.indices where (projects[result.projects[i].id] ?? -1) >= first {
                result.projects[i].totals.includesUnmeteredCursorActivity = true
            }
            usage = result
        }
    }
}

private extension AgentBucket {
    mutating func markGap() {
        observedCursorActivity = true
        byProvider[.cursor]?.includesUnmeteredCursorActivity = true
    }
}

enum AgentUsageSummary {
    static let blockLength: TimeInterval = 5 * 3600
    /// Each window starts where the one before it ended, so a chain cut
    /// short lands on other hours; a day of history covers any real stretch.
    static let blockHistory: TimeInterval = 24 * 3600
    static let burnWindow: TimeInterval = 30 * 60

    static func snapshot(records: [AgentUsageRecord], limits: [AgentProvider: AgentLimits],
                         live: [AgentLiveSession], plans: [AgentProvider: AgentPlan],
                         providers: Set<AgentProvider>, now: Date,
                         calendar: Calendar = .autoupdatingCurrent) -> AgentUsageSnapshot {
        var history = UsageHistory(calendar: calendar, providers: providers, now: now)
        var windows = UsageWindows(now, fullScan: true)
        for record in records where providers.contains(record.provider) {
            history.post(record)
            windows.include(record)
        }
        return history.publish(windows, limits: limits, live: live, plans: plans)
    }

    /// Whether a snapshot reads differently at `now` with nothing new read:
    /// the last half hour slides, a Claude window can end and a new day
    /// moves every total. The rest changes only with what the logs say.
    static func movesWithClock(_ snapshot: AgentUsageSnapshot, now: Date,
                               calendar: Calendar = .autoupdatingCurrent) -> Bool {
        !snapshot.burnRate.isEmpty || snapshot.claudeBlock != nil || !calendar.isDate(snapshot.now, inSameDayAs: now)
    }

    static func sorted(_ shares: [AgentShare], byCost: Bool) -> [AgentShare] {
        shares.sorted {
            let left = $0.totals.weight(byCost: byCost), right = $1.totals.weight(byCost: byCost)
            return left != right ? left > right : $0.name < $1.name
        }
    }

    /// The last start at or before `date`, by bisection.
    static func index(of date: Date, in starts: [Date]) -> Int? {
        var range = starts.indices
        while !range.isEmpty {
            let pivot = range.lowerBound + range.count / 2
            if starts[pivot] <= date {
                range = (pivot + 1)..<range.upperBound
            } else {
                range = range.lowerBound..<pivot
            }
        }
        return range.lowerBound == 0 ? nil : range.lowerBound - 1
    }

    /// Only the final chain of requests can still be active. Locate its
    /// starting index before adding any counters.
    static func currentBlock(_ records: [AgentUsageRecord], now: Date) -> AgentBlock? {
        let ordered = records.indices.sorted { records[$0].date < records[$1].date }
        guard let first = ordered.first else { return nil }
        var start = records[first].date
        var lower = 0
        for i in ordered.indices.dropFirst() {
            let date = records[ordered[i]].date
            if date >= start.addingTimeInterval(blockLength) {
                lower = i
                start = date
            }
        }
        let end = start.addingTimeInterval(blockLength)
        guard now < end else { return nil }
        let totals = ordered[lower...].reduce(into: AgentTotals()) { $0.add(records[$1]) }
        return AgentBlock(start: start, end: end, totals: totals)
    }
}

/// Keep the grouping dictionaries private. Sort only the periods that received
/// a contribution, and never apply a coverage flag to the cached values.
private struct UsageBreakdown {
    var totals = AgentPeriodUsage()
    var models: [String: AgentShare] = [:]
    var projects: [String: AgentShare] = [:]

    mutating func post(_ change: AgentTotals, record: AgentUsageRecord, name: String) {
        let provider = record.provider
        totals.total += change
        totals.byProvider[provider, default: AgentTotals()] += change
        let id = provider.rawValue + ":" + name
        models[id, default: AgentShare(id: id, name: name.isEmpty ? "?" : name,
                                       provider: provider, totals: AgentTotals())].totals += change
        let project = record.project
        if !project.isEmpty {
            projects[project, default: AgentShare(id: project, name: project,
                                                 provider: nil, totals: AgentTotals())].totals += change
        }
    }

    var ranked: AgentPeriodUsage {
        var output = totals
        output.models = AgentUsageSummary.sorted(Array(models.values), byCost: totals.fullyPriced)
        output.projects = AgentUsageSummary.sorted(Array(projects.values), byCost: totals.fullyPriced)
        return output
    }
}

private struct UsageHistory {
    let calendar: Calendar
    let providers: Set<AgentProvider>
    let days: [Date]
    let hours: [Date]
    let tomorrow: Date
    private var names: [String: String] = [:]
    private var groups: [AgentPeriod: UsageBreakdown] = [:]
    private var dirty: Set<AgentPeriod> = []
    private var base = AgentUsageSnapshot(loaded: true)

    init(calendar: Calendar, providers: Set<AgentProvider>, now: Date) {
        self.calendar = calendar
        self.providers = providers
        let start = calendar.startOfDay(for: now)
        days = (1 - AgentUsageSnapshot.dayCount...0).compactMap {
            calendar.date(byAdding: .day, value: $0, to: start)
        }
        hours = (0..<24).compactMap { calendar.date(byAdding: .hour, value: $0, to: start) }
        tomorrow = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        base.days = days.map { AgentBucket(start: $0) }
        base.hours = hours.map { AgentBucket(start: $0) }
        for period in AgentPeriod.allCases { base.periods[period] = AgentPeriodUsage() }
    }

    /// Changes of date, project or model require invalidation by the store.
    /// An ordinary stream update affects only the amounts at the original keys.
    mutating func post(_ record: AgentUsageRecord, replacing old: AgentUsageRecord? = nil) {
        let provider = record.provider
        base.seen.insert(provider)
        let date = record.date
        base.lastActivity[provider] = max(date, base.lastActivity[provider] ?? .distantPast)
        guard date < tomorrow, let day = AgentUsageSummary.index(of: date, in: days) else { return }
        var change = AgentTotals()
        change.add(record)
        if let old {
            change.tokens = change.tokens - old.tokens
            change.requests -= old.requests
            change.cost -= old.cost ?? 0
            change.savings -= old.savings
            if old.cost == nil { change.unpriced -= 1 }
        }
        base.days[day].byProvider[provider, default: AgentTotals()] += change
        let age = days.count - day
        if age == 1, let hour = AgentUsageSummary.index(of: date, in: hours) {
            base.hours[hour].byProvider[provider, default: AgentTotals()] += change
        }
        guard age <= AgentPeriod.month.days else { return }
        let name = names[record.model] ?? AgentPricing.displayName(record.model)
        names[record.model] = name
        for period in AgentPeriod.allCases where age <= period.days {
            groups[period, default: UsageBreakdown()].post(change, record: record, name: name)
            dirty.insert(period)
        }
    }

    mutating func publish(_ windows: UsageWindows, limits: [AgentProvider: AgentLimits],
                          live: [AgentLiveSession], plans: [AgentProvider: AgentPlan]) -> AgentUsageSnapshot {
        for period in dirty { base.periods[period] = groups[period]?.ranked }
        dirty.removeAll(keepingCapacity: true)
        var output = base
        output.now = windows.now
        output.burnRate = windows.hourly
        output.claudeBlock = AgentUsageSummary.currentBlock(windows.claude, now: windows.now)
        output.limits = limits.filter { providers.contains($0.key) }
        output.plans = plans.filter { providers.contains($0.key) }
        output.live = live.filter { providers.contains($0.provider) }.sorted { $0.started < $1.started }
        output.seen.formUnion(output.limits.keys)
        output.seen.formUnion(output.live.map(\.provider))
        return output
    }
}

private struct UsageWindows {
    let now: Date
    private let burnStart: Date
    private let blockStart: Date
    private var recent: [AgentProvider: AgentTotals] = [:]
    private(set) var claude: [AgentUsageRecord] = []

    private let fullScan: Bool

    init(_ now: Date, fullScan: Bool = false) {
        self.fullScan = fullScan
        self.now = now
        burnStart = now.addingTimeInterval(-AgentUsageSummary.burnWindow)
        blockStart = now.addingTimeInterval(-AgentUsageSummary.blockHistory)
    }

    func eligible(_ record: AgentUsageRecord) -> Bool {
        record.provider == .claude ? record.date > blockStart : record.date >= burnStart
    }

    mutating func include(_ record: AgentUsageRecord) {
        guard record.date <= now else { return }
        if record.provider == .claude && record.date > blockStart { claude.append(record) }
        if record.date >= burnStart { recent[record.provider, default: AgentTotals()].add(record) }
    }

    /// The window spans half an hour. Counts of requests and unknown
    /// prices refer to actual observations, even in the hourly projection.
    var hourly: [AgentProvider: AgentTotals] {
        recent.mapValues { observed in
            var rate = observed
            if fullScan {
                // Preserve the full report’s floating-point scaling for
                // counts beyond the exact integer range of Double.
                let tokens = observed.tokens
                func hourly(_ count: Int) -> Int { Int(Double(count) * 2) }
                rate.tokens = AgentTokens(input: hourly(tokens.input), cacheWrite: hourly(tokens.cacheWrite),
                                          cacheRead: hourly(tokens.cacheRead), output: hourly(tokens.output),
                                          reasoning: hourly(tokens.reasoning))
            } else {
                rate.tokens += observed.tokens
            }
            rate.cost *= 2
            rate.savings *= 2
            return rate
        }
    }
}

final class AgentUsageSummaryCache {
    private var history: UsageHistory?
    private var published = Date.distantPast
    private var candidates = IndexSet()
    private enum Pending {
        case insertion
        case replacement(AgentUsageRecord)

        var previous: AgentUsageRecord? {
            if case .replacement(let record) = self { return record }
            return nil
        }
    }
    private var pending: [Int: Pending] = [:]
    private(set) var accumulatedRecords = 0

    func invalidate() {
        history = nil
        pending.removeAll(keepingCapacity: true)
        candidates = IndexSet()
    }

    func recordChanged(at position: Int, previous: AgentUsageRecord?) {
        guard history != nil, pending[position] == nil else { return }
        pending[position] = previous.map(Pending.replacement) ?? .insertion
    }

    func snapshot(records: [AgentUsageRecord], limits: [AgentProvider: AgentLimits],
                  live: [AgentLiveSession], plans: [AgentProvider: AgentPlan],
                  providers: Set<AgentProvider>, now: Date,
                  calendar: Calendar = .current) -> AgentUsageSnapshot {
        let reuse = history?.calendar == calendar && history?.providers == providers
            && now >= published && calendar.isDate(published, inSameDayAs: now)
        if !reuse { invalidate() }
        var current = history ?? UsageHistory(calendar: calendar, providers: providers, now: now)
        history = nil
        var windows = UsageWindows(now)
        accumulatedRecords = 0
        func post(_ position: Int, previous: AgentUsageRecord?) {
            let record = records[position]
            guard providers.contains(record.provider) else { return }
            accumulatedRecords += 1
            current.post(record, replacing: previous)
            if windows.eligible(record) { candidates.insert(position) }
        }
        if reuse {
            for position in pending.keys.sorted() { post(position, previous: pending[position]?.previous) }
        } else {
            for position in records.indices { post(position, previous: nil) }
        }
        pending.removeAll(keepingCapacity: true)
        // IndexSet preserves insertion positions even for late arrivals.
        // Keep future records until the clock catches up.
        var expired = IndexSet()
        for position in candidates {
            let record = records[position]
            if windows.eligible(record) { windows.include(record) } else { expired.insert(position) }
        }
        candidates.subtract(expired)
        let output = current.publish(windows, limits: limits, live: live, plans: plans)
        history = current
        published = now
        return output
    }
}

/// How spending compares with the time a window has left.
struct AgentPace: Equatable {
    /// How much of the window's time has passed, from 0 to 1.
    let elapsed: Double
}

enum AgentLimitSupport {
    /// A window that renewed since it was read has nothing spent on it yet.
    static func current(_ window: AgentLimitWindow, at now: Date) -> AgentLimitWindow {
        guard let resets = window.resetsAt, resets <= now else { return window }
        return AgentLimitWindow(id: window.id, kind: window.kind, minutes: window.minutes,
                                scope: window.scope, usedPercent: 0, resetsAt: nil)
    }

    /// Once an estimate has passed, the countdown is unknown until another
    /// reading places it. That does not mean the allowance has renewed.
    static func displayedReset(_ window: AgentLimitWindow, now: Date) -> Date? {
        guard let reset = window.estimatedResetsAt ?? window.resetsAt, reset > now else { return nil }
        return reset
    }

    static func pace(for window: AgentLimitWindow, now: Date) -> AgentPace? {
        guard let minutes = window.minutes, minutes > 0,
              let resets = displayedReset(window, now: now) else { return nil }
        let length = TimeInterval(minutes) * 60
        let elapsed = now.timeIntervalSince(resets.addingTimeInterval(-length))
        guard elapsed > 0 else { return nil }
        return AgentPace(elapsed: min(1, elapsed / length))
    }

    /// The window that will stop work first: the most spent, and on a tie the
    /// one renewing last.
    static func binding(_ limits: AgentLimits?, now: Date) -> AgentLimitWindow? {
        limits?.windows.map { current($0, at: now) }.max {
            $0.usedPercent != $1.usedPercent ? $0.usedPercent < $1.usedPercent
                : ($0.resetsAt ?? .distantPast) < ($1.resetsAt ?? .distantPast)
        }
    }

    /// Windows that reached `threshold` percent between two readings of the
    /// same account. A renewed window starts again from zero.
    static func crossings(previous: AgentLimits?, current: AgentLimits, threshold: Double) -> [AgentLimitWindow] {
        guard threshold > 0, let previous else { return [] }
        let readings = Dictionary(previous.windows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return current.windows.filter { window in
            guard window.usedPercent >= threshold, let before = readings[window.id] else { return false }
            return before.usedPercent < threshold || renewed(before, to: window, observedAt: current.observedAt)
                || current.source == .account && began(window, after: previous.observedAt)
        }
    }

    /// Whether the account's exact renewal places the start of `window`
    /// after `time`. Read after a gap, a session the reading before never saw
    /// is a new one, however late that reading placed the old one's end.
    private static func began(_ window: AgentLimitWindow, after time: Date) -> Bool {
        guard let minutes = window.minutes, let resets = window.resetsAt else { return false }
        return resets.addingTimeInterval(-TimeInterval(minutes) * 60) > time
    }

    /// Whether `window`, read at `observedAt`, comes after the one `before`
    /// saw: its usage fell, as a renewal or a reset used early leaves it, or
    /// its renewal moved on once the old one went by. A renewal that only
    /// moves before then is the same window read another way, as the Claude
    /// app's latest possible end is the account's exact one minutes later.
    static func renewed(_ before: AgentLimitWindow, to window: AgentLimitWindow, observedAt: Date) -> Bool {
        if window.usedPercent + 1 < before.usedPercent { return true }
        guard let was = before.resetsAt, let resets = window.resetsAt else { return false }
        return resets.timeIntervalSince(was) > 60 && observedAt >= was
    }
}
