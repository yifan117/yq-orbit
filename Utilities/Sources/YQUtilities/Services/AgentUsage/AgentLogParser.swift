// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Search ambiguous project slugs iteratively with longest existing components first.
// YQ modification 2026-12-20: Rework coverage tracking, allowance decoding and ISO date arithmetic.
// Modified by YQ Software Solutions on 2026-12-20.

import Darwin
import Foundation

/// What one log line says, reduced to the few facts the island keeps. Only
/// usage counters, model names, times and folder names leave a line, besides
/// the identifiers of Claude's shell commands still running, held in memory
/// only; prompts, replies and tool output are never decoded into anything
/// that is stored.
enum AgentLogEntry: Equatable {
    /// `key` identifies the response across duplicate lines and files.
    case usage(key: String, record: AgentUsageRecord, billable: AgentBillable)
    /// A later chunk can identify the model of an already-counted request.
    case usageModel(key: String, model: String)
    case limits(AgentLimits)
    case plan(String, observedAt: Date)
    case turnBegan(Date)
    /// Model and folder context known before usage is reported.
    case turnContext(model: String, project: String)
    /// Work continues; nil when the line was not worth decoding for its time.
    case turnActive(Date?)
    /// A step ended expecting the agent to go on; unless work follows soon,
    /// the agent stopped there and its turn is over.
    case turnSettled(Date)
    case turnEnded(Date?, completed: Bool, duration: TimeInterval?)
    case reset(Date)
}

/// A reply without usable counters, identified across stream updates and transcript copies.
struct CursorUnmeteredResponse: Equatable {
    var minute: Int?
    var model = ""
    var undatedThrough: Date?

    var observation: Date {
        minute.map { Date(timeIntervalSince1970: Double($0) * 60) } ?? undatedThrough ?? .distantPast
    }
}

/// Per-file context carried from line to line.
struct AgentLogState: Equatable {
    var session = ""
    var project = ""
    var model = ""
    var turnOpen = false
    /// Newer logs write one usage record per response; older ones only carry
    /// running totals, which are the fallback until a record appears.
    var sawUsageRecords = false
    var lastTotal: AgentTokens?
    /// The service tier from the latest Codex thread settings.
    var serviceTier: AgentServiceTier?
    /// A Codex subagent, review or memory task owns no turn. Only the log's
    /// metadata says so: a reverted thread goes on in a log named after both
    /// the thread and a new rollout.
    var codexSubagent = false
    /// The first Codex metadata line describes the log's own thread; a later
    /// one is history copied from the thread it came from.
    var codexHeaderRead = false
    /// The thread a person started that a Codex subagent works for, whose
    /// turn its responses count toward.
    var codexRoot = ""
    /// The thread whose running totals the lines read now report: history
    /// copied from another thread keeps that thread's, as in its own log.
    var codexTotalsSession = ""
    /// Copilot shutdown counters are cumulative for the life of a session.
    var copilotTotals: [String: AgentTokens] = [:]
    /// Counted requests by model; the empty key holds unresolved attribution.
    var copilotRequests: [String: Int] = [:]
    var copilotRequestModels: [String: String] = [:]
    var copilotReportedRequests: [String: Int] = [:]
    var copilotTurnID: String?
    var copilotFinalResponse = false
    /// The prompt ordinal and optional timestamp identify the turn when Cursor rewrites the file.
    var cursorPromptCount = 0
    var cursorPromptTimestamp: Date?
    var cursorLastActivity: Date?
    /// Absolute minutes with an explicitly dated reply that supplied no usable counters.
    var cursorUnmeteredMinutes = IndexSet()
    /// Latest dated gap for each model explicitly named by an unmetered reply.
    var cursorUnmeteredModelMinutes: [String: Int] = [:]
    /// A file observation only bounds an undated reply; it cannot place it in a chart cell.
    var cursorUndatedResponseThrough: Date?
    /// An identified reply can report counters in a later update or a second copy.
    private(set) var cursorUnmeteredResponses: [String: CursorUnmeteredResponse] = [:]
    /// Derived from the responses; a usual append need not inspect them all for expiry.
    private(set) var cursorEarliestUnmeteredResponse: Date?
    /// The parent session when a database row belongs to a subagent.
    var parentSession = ""
    /// OpenCode stores all sessions in one database, tracking per-session state.
    var openCodeSessions: [String: OpenCodeSessionState] = [:]
    /// Claude's shell commands still waiting for their result, by tool call.
    /// They run on the Mac, so the turn goes on without the network.
    var runningCommands: Set<String> = []

    mutating func setUnmeteredResponse(_ response: CursorUnmeteredResponse?, id: String) {
        guard response != cursorUnmeteredResponses[id] else { return }
        let old = cursorUnmeteredResponses[id]?.observation
        cursorUnmeteredResponses[id] = response
        if let instant = response?.observation, instant <= (cursorEarliestUnmeteredResponse ?? instant) {
            cursorEarliestUnmeteredResponse = instant
        } else if let old, old == cursorEarliestUnmeteredResponse {
            cursorEarliestUnmeteredResponse = cursorUnmeteredResponses.values.lazy.map(\.observation).min()
        }
    }

    mutating func restoreUnmeteredResponses(_ responses: [String: CursorUnmeteredResponse]) {
        cursorUnmeteredResponses = responses
        cursorEarliestUnmeteredResponse = responses.values.lazy.map(\.observation).min()
    }

    @discardableResult
    mutating func dropCursorCoverage(before horizon: Date) -> Bool {
        // Keep the whole chart minute containing the horizon. Only an undated
        // bound outside the chart can expire at the exact instant.
        let minute = Int(floor(horizon.timeIntervalSince1970 / 60))
        let boundary = Date(timeIntervalSince1970: Double(minute) * 60)
        let trimMinutes = cursorUnmeteredMinutes.first.map { $0 < minute } ?? false
        let trimResponses = cursorEarliestUnmeteredResponse.map { $0 < boundary } ?? false
        let clearBound = cursorUndatedResponseThrough.map { $0 < horizon } ?? false

        if trimMinutes {
            cursorUnmeteredMinutes.remove(integersIn: 0..<minute)
            cursorUnmeteredModelMinutes = cursorUnmeteredModelMinutes.filter { $0.value >= minute }
        }
        if trimResponses {
            let retained = cursorUnmeteredResponses.filter { $0.value.observation >= boundary }
            restoreUnmeteredResponses(retained)
        }
        if clearBound { cursorUndatedResponseThrough = nil }
        return trimMinutes || trimResponses || clearBound
    }
}

/// Per-session turn and model tracking for OpenCode databases.
struct OpenCodeSessionState: Equatable {
    var project = ""
    var model = ""
    var turnOpen = false
    var turnStarted: Date?
    var activeUserMessageID = ""
    /// The newest moment the session's rows tell of.
    var lastActivity: Date?
    /// When a step ended expecting the loop to go on, until a row follows.
    var settledAt: Date?
    /// The reply being written, until it completes.
    var writingReplyID = ""
    /// When the prompt the session answers now was written.
    var activePromptDate: Date?
    var seenUserMessageIDs: Set<String> = []
    var completedAssistantMessageIDs: Set<String> = []
    var completedUserMessageIDs: Set<String> = []
}

extension AgentTokens {
    /// Providers may move counts between categories. Never subtract usage
    /// that was already attributed to another response.
    func increase(since baseline: AgentTokens) -> AgentTokens {
        var change = self
        for field in [\AgentTokens.input, \.cacheWrite, \.cacheRead, \.output, \.reasoning] {
            change[keyPath: field] = max(0, self[keyPath: field] - baseline[keyPath: field])
        }
        return change
    }
}

enum AgentLogParser {
    // MARK: Byte tests

    /// Structural keys are written without spaces and never appear unescaped
    /// inside a string value, so a byte match is a safe first filter.
    static func contains(_ line: Data, _ needle: StaticString) -> Bool {
        line.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, bytes.count >= needle.utf8CodeUnitCount else { return false }
            return memmem(base, bytes.count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
        }
    }

    /// The first `"type":"…"` value at or after `start`, and where it ends.
    /// A Codex rollout line writes its own type before its payload, and an
    /// event's payload opens with the event's type, so the search stops
    /// within the first hundred bytes instead of crossing tool output or
    /// compacted history that can run to tens of megabytes per line.
    static func firstType(_ line: Data, from start: Int = 0) -> (name: String, end: Int)? {
        let key: StaticString = #""type":""#
        return line.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, start < bytes.count,
                  let found = memmem(base + start, bytes.count - start, key.utf8Start, key.utf8CodeUnitCount)
            else { return nil }
            let value = base.distance(to: found) + key.utf8CodeUnitCount
            // Type names are short identifiers.
            let limit = min(bytes.count, value + 64)
            guard value < limit, let quote = memchr(base + value, 0x22, limit - value) else { return nil }
            let end = base.distance(to: UnsafeRawPointer(quote))
            return (String(decoding: UnsafeRawBufferPointer(rebasing: bytes[value..<end]), as: UTF8.self), end + 1)
        }
    }

    static let codexEvents: Set<String> = [
        "token_count", "task_started", "task_complete", "turn_aborted", "thread_settings_applied",
    ]

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    // MARK: Claude Code

    static func parseClaude(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        ClaudeReader().parse(line, state: &state, now: now)
    }

    // MARK: Codex

    static func parseCodex(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        CodexReader().parse(line, state: &state, now: now)
    }

    /// Input counts include what came from the cache.
    static func codexTokens(_ usage: [String: Any]) -> AgentTokens {
        let input = int(usage["input_tokens"])
        let cached = min(input, int(usage["cached_input_tokens"]))
        let written = min(input - cached, int(usage["cache_write_input_tokens"]))
        return AgentTokens(input: input - cached - written, cacheWrite: written, cacheRead: cached,
                           output: int(usage["output_tokens"]), reasoning: int(usage["reasoning_output_tokens"]))
    }

    static func serviceTier(_ tier: String) -> AgentServiceTier {
        switch tier.lowercased() {
        case "default", "standard": return .standard
        case "fast", "priority": return .fast
        case "ultrafast": return .ultrafast
        default: return .unknown
        }
    }

    // MARK: OpenCode

    /// OpenCode starts the next step the moment a step's tools return, so
    /// a turn that goes this long without one after a step ended has stopped,
    /// as when a permission was rejected or a question dismissed.
    static let openCodeSettle: TimeInterval = 30

    static func parseOpenCode(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        OpenCodeReader().parse(line, state: &state, now: now)
    }

    // MARK: GitHub Copilot

    /// Copilot CLI and the GitHub Copilot app share an append-only event log.
    /// Only session context, turn boundaries and cumulative model counters are
    /// decoded; prompts, replies, reasoning and tool arguments are ignored.
    static func parseCopilot(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        CopilotReader().parse(line, state: &state, now: now)
    }

    // MARK: Cursor

    /// Cursor agent transcripts under `~/.cursor/projects`. Only turn edges
    /// and the project folder name are taken; prompts and replies are not.
    static func parseCursor(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        CursorReader().parse(line, state: &state, now: now)
    }

    /// The workspace folder Cursor encodes in
    /// `~/.cursor/projects/<slug>/agent-transcripts/…`.
    static func cursorProject(from path: String) -> String {
        let folder = CursorTranscriptFiles(path: path).flat.deletingLastPathComponent()
        guard folder.lastPathComponent == "agent-transcripts" else { return "" }
        let project = folder.deletingLastPathComponent()
        let slug = project.lastPathComponent
        guard let home = cursorHome(containing: project) else { return native(slug) }

        let prefix = home.split(separator: "/").joined(separator: "-")
        if slug == prefix { return projectName(home) }
        guard !prefix.isEmpty, slug.hasPrefix(prefix + "-") else { return native(slug) }

        // If a copied workspace no longer exists, keep its entire relative slug.
        let relative = String(slug.dropFirst(prefix.count + 1))
        return resolveHyphenatedPath(base: home, encoded: relative).map(projectName) ?? native(relative)
    }

    /// Derive the home from the transcript tree, including copied logs.
    private static func cursorHome(containing project: URL) -> String? {
        let projects = project.deletingLastPathComponent()
        guard projects.lastPathComponent == "projects" else { return nil }
        let cursor = projects.deletingLastPathComponent()
        guard cursor.lastPathComponent == ".cursor" else { return nil }
        return cursor.deletingLastPathComponent().path
    }

    /// Cursor replaces both separators and literal hyphens with the same
    /// character. Only accept a reconstruction when the full directory exists.
    private static func resolveHyphenatedPath(base: String, encoded: String) -> String? {
        // Each frame records the next shorter component to try if a directory dead-ends.
        let pieces = encoded.split(separator: "-", omittingEmptySubsequences: false)
        var stack = [(folder: base, start: 0, end: pieces.count)]
        while let frame = stack.popLast() {
            if frame.start == pieces.count { return frame.folder }
            guard frame.end > frame.start else { continue }
            stack.append((frame.folder, frame.start, frame.end - 1))
            let component = pieces[frame.start..<frame.end].joined(separator: "-")
            guard !component.isEmpty, component != ".", component != ".." else { continue }
            let path = (frame.folder as NSString).appendingPathComponent(component)
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue {
                stack.append((path, frame.end, pieces.count))
            }
        }
        return nil
    }

    static func copilotEvent(_ type: String) -> Bool {
        ["user.message", "assistant.turn_start", "assistant.message", "assistant.turn_end",
         "session.start", "session.context_changed", "session.model_change", "session.shutdown", "abort"].contains(type)
    }

    /// Codex logs a reading for each allowance: the main one under "codex",
    /// which older logs leave unnamed, and one for each model that has its
    /// own. Only the main one is kept, so a model's windows never replace it
    /// or warn again.
    static func isMainBucket(_ limits: [String: Any]) -> Bool {
        let id = (limits["limit_id"] as? String ?? "").lowercased()
        return id.isEmpty || id == "codex"
    }

    /// The names a log gives a window's figures; Codex's server spells the
    /// same ones in camel case.
    typealias WindowKeys = (used: String, minutes: String, resets: String, individual: String, remaining: String)
    static let logWindowKeys: WindowKeys = ("used_percent", "window_minutes", "resets_at",
                                            "individual_limit", "remaining_percent")

    /// Windows are told apart by their length, never by their slot: an
    /// account can report only its weekly window, and in either slot. A
    /// Business account can leave both slots empty and report its allowance
    /// as the share left of its own limit instead.
    static func codexWindows(_ limits: [String: Any], observed: Date,
                             keys: WindowKeys = logWindowKeys) -> [AgentLimitWindow]? {
        func percentage(_ value: Any?) -> Double? {
            guard let amount = (value as? NSNumber)?.doubleValue, amount.isFinite else { return nil }
            return min(max(amount, 0), 100)
        }
        func read(_ slot: String) -> AgentLimitWindow? {
            guard let data = limits[slot] as? [String: Any], let used = percentage(data[keys.used]) else { return nil }
            let length = (data[keys.minutes] as? NSNumber)?.intValue
            let relative = (data["resets_in_seconds"] as? NSNumber)?.doubleValue
            let expiry = seconds(data[keys.resets]) ?? relative.flatMap {
                $0.isFinite ? observed.addingTimeInterval(max($0, 0)) : nil
            }
            return AgentLimitWindow(id: "codex." + (length.map(String.init) ?? slot), kind: kind(minutes: length),
                                    minutes: length, scope: nil, usedPercent: used, resetsAt: expiry)
        }
        let slots = ["primary", "secondary"].compactMap(read)
        guard slots.isEmpty else {
            return slots.sorted { ($0.minutes ?? Int.max) < ($1.minutes ?? Int.max) }
        }
        guard let data = limits[keys.individual] as? [String: Any],
              let remaining = percentage(data[keys.remaining]) else { return [] }
        return [AgentLimitWindow(id: "codex.individual", kind: .other, minutes: nil, scope: nil,
                                 usedPercent: 100 - remaining, resetsAt: seconds(data[keys.resets]))]
    }

    static func kind(minutes: Int?) -> AgentLimitWindow.Kind {
        guard let minutes, minutes > 0 else { return .other }
        if minutes <= 12 * 60 { return .session }
        if (6 * 1440...8 * 1440).contains(minutes) { return .weekly }
        return .other
    }

    // MARK: Shared values

    /// The folder an agent ran in names the project. A worktree kept inside
    /// the repository still belongs to that repository.
    static func projectName(_ path: String) -> String {
        var path = path
        if let range = path.range(of: "/.claude/worktrees/") { path = String(path[..<range.lowerBound]) }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return native((path as NSString).lastPathComponent)
    }

    /// Text decoded from a line arrives bridged from Foundation, and every
    /// record keeps it. The summary hashes and compares these per response on
    /// each refresh, which bridged text does through Unicode normalization,
    /// many times slower than with Swift's own UTF-8 storage.
    static func native(_ text: String) -> String {
        String(decoding: text.utf8, as: UTF8.self)
    }

    static func int(_ value: Any?) -> Int {
        guard let number = value as? NSNumber else { return 0 }
        let double = number.doubleValue
        guard double.isFinite, double > 0 else { return 0 }
        // A damaged line must not overflow the sums it joins.
        return Int(min(double, 1e12))
    }

    /// Unix seconds, or milliseconds from agents that write those.
    static func seconds(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber else { return nil }
        let raw = number.doubleValue
        guard raw.isFinite, raw > 0 else { return nil }
        return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
    }

    static func timestamp(_ value: Any?) -> Date? {
        guard let text = value as? String else { return seconds(value) }
        return AgentTimestamp.parse(text)
    }
}

/// ISO 8601 times as both agents write them, "2026-09-21T23:42:45.078Z",
/// read without a formatter; anything else goes through one.
enum AgentTimestamp {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let whole = ISO8601DateFormatter()
    private static let lock = NSLock()

    static func parse(_ text: String) -> Date? {
        if let date = fast(Array(text.utf8)) { return date }
        return lock.withLock { fractional.date(from: text) ?? whole.date(from: text) }
    }

    // Days before each month of an ordinary year. Count leap days separately so
    // the ISO fast path and Cursor can use the same Gregorian calendar rules.
    private static let monthStarts = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
    static func leapYear(_ year: Int) -> Bool {
        year.isMultiple(of: 400) || (year.isMultiple(of: 4) && !year.isMultiple(of: 100))
    }

    private static func fast(_ bytes: [UInt8]) -> Date? {
        guard bytes.count >= 20 else { return nil }
        var position = 0
        func consume(_ expected: UInt8) -> Bool {
            guard position < bytes.count, bytes[position] == expected else { return false }
            position += 1
            return true
        }
        func digits(_ count: Int) -> Int? {
            var result = 0
            for _ in 0..<count {
                guard position < bytes.count else { return nil }
                let digit = bytes[position] &- 48
                guard digit < 10 else { return nil }
                result = 10 * result + Int(digit)
                position += 1
            }
            return result
        }
        guard let year = digits(4), consume(UInt8(ascii: "-")), let month = digits(2), consume(UInt8(ascii: "-")),
              let day = digits(2), consume(UInt8(ascii: "T")), let hour = digits(2), consume(UInt8(ascii: ":")),
              let minute = digits(2), consume(UInt8(ascii: ":")), let second = digits(2),
              (1...12).contains(month), (1...31).contains(day), hour <= 23, minute <= 59, second <= 60
        else { return nil }

        var fraction = 0.0
        if consume(UInt8(ascii: ".")) {
            var weight = 0.1
            while let digit = digits(1) {
                fraction += Double(digit) * weight
                weight /= 10
            }
        }
        var localMinutes = hour * 60 + minute
        if !consume(UInt8(ascii: "Z")) {
            let east = consume(UInt8(ascii: "+"))
            guard east || consume(UInt8(ascii: "-")), let hours = digits(2), consume(UInt8(ascii: ":")), let minutes = digits(2) else { return nil }
            localMinutes += (east ? -1 : 1) * (60 * hours + minutes)
        }
        guard position == bytes.count else { return nil }

        // Count from 1 Jan 0001. The proleptic year 0000 contributes 366 days.
        func daysBefore(_ year: Int) -> Int {
            if year == 0 { return -366 }
            let n = year - 1
            return n * 365 + n / 4 - n / 100 + n / 400
        }
        let adjustment = month > 2 && leapYear(year) ? 1 : 0
        let ordinal = monthStarts[month - 1] + adjustment + day - 1
        let days = daysBefore(year) - daysBefore(1970) + ordinal
        let unix = (days * 1440 + localMinutes) * 60 + second
        return Date(timeIntervalSince1970: Double(unix) + fraction)
    }
}
