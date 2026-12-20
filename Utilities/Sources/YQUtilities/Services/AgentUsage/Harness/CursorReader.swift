// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Separate transcript turn transitions from prompt time bounds.
// YQ modification 2026-12-20: Distinguish dated and undated reply gaps and validate wall clock offsets.
// YQ Software Solutions modification 2026-12-20 — Decode bounded prompt metadata with its timestamp precision.

import Foundation

/// Cursor transcripts always supply turn activity. Some replies also identify and date their token usage.
struct CursorReader: AgentHarnessReader {
    var provider: AgentProvider { .cursor }
    var replaying = false
    var coverageWindow: (from: Date, through: Date)?

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        guard let envelope = AgentLogObject(line) else { return [] }
        if let type = envelope.string("type") {
            guard type == "turn_ended", state.turnOpen else { return [] }
            state.turnOpen = false
            state.cursorLastActivity = now
            return [.turnEnded(now, completed: envelope.string("status") == "success", duration: nil)]
        }

        guard let role = envelope.string("role"), role == "user" || role == "assistant" else { return [] }
        let context = AgentLogEntry.turnContext(model: state.model, project: state.project)
        let continuing = state.turnOpen
        state.turnOpen = true
        if role == "assistant" {
            state.cursorLastActivity = now
            var events: [AgentLogEntry] = [continuing ? .turnActive(now) : .turnBegan(now), context]
            if let record = response(envelope, state: &state, observedAt: now) { events.append(record) }
            return events
        }

        let prompt = Self.promptTimestamp(envelope)
        state.cursorPromptCount += 1
        state.cursorPromptTimestamp = prompt?.date
        // The observation starts live turns. Replayed minutes bound both duration and activity.
        let start: Date
        if replaying, let prompt {
            start = min(prompt.latest, now)
            state.cursorLastActivity = min(prompt.date, now)
        } else {
            start = now
            state.cursorLastActivity = now
        }
        if continuing {
            return [.turnEnded(start, completed: false, duration: nil), .turnBegan(start), context]
        }
        return [.turnBegan(start), context]
    }

    private func response(_ envelope: AgentLogObject, state: inout AgentLogState, observedAt now: Date) -> AgentLogEntry? {
        let message = envelope.object("message")
        let usage = message?.object("usage")
        let id = Self.responseID(message, usage: usage)
        let date = Self.responseDate(envelope)
        let model = message.flatMap(Self.model) ?? ""
        let window = coverageWindow ?? (from: now.addingTimeInterval(-AgentUsageSnapshot.historyDuration), through: now)
        if let id, let date, date < window.from, let previous = state.cursorUnmeteredResponses[id], previous.minute == nil {
            state.setUnmeteredResponse(nil, id: id)
        }
        if let date, let id, let usage {
            let knownModel = model.isEmpty ? state.cursorUnmeteredResponses[id]?.model ?? "" : model
            if let entry = Self.responseUsage(usage, state: state, date: date, id: id, model: knownModel) { return entry }
        }

        guard let observation = Observation(date: date, now: now, window: window) else { return nil }
        guard let id else {
            switch observation {
            case .minute(let index):
                state.cursorUnmeteredMinutes.insert(index)
                if !model.isEmpty {
                    let previous = state.cursorUnmeteredModelMinutes[model] ?? index
                    state.cursorUnmeteredModelMinutes[model] = max(previous, index)
                }
            case .bound(let limit):
                state.cursorUndatedResponseThrough = max(state.cursorUndatedResponseThrough ?? .distantPast, limit)
            }
            return nil
        }
        var pending = state.cursorUnmeteredResponses[id] ?? CursorUnmeteredResponse()
        if pending.model.isEmpty { pending.model = model }
        if pending.minute == nil {
            switch observation {
            case .minute(let value):
                pending.minute = value
                pending.undatedThrough = nil
            case .bound(let limit):
                pending.undatedThrough = min(limit, pending.undatedThrough ?? limit)
            }
        } else {
            pending.undatedThrough = nil
        }
        state.setUnmeteredResponse(pending, id: id)
        guard !model.isEmpty else { return nil }
        return .usageModel(key: Self.usageKey(session: state.session, id: id), model: model)
    }

    /// An undated observation can bound a gap but cannot assign it to a minute.
    private enum Observation {
        case minute(Int)
        case bound(Date)

        init?(date: Date?, now: Date, window: (from: Date, through: Date)) {
            guard let date else {
                guard now >= window.from else { return nil }
                self = .bound(now)
                return
            }
            guard window.from <= date, date <= window.through,
                  let cell = Int(exactly: floor(date.timeIntervalSince1970 / 60)),
                  (0..<Int.max).contains(cell) else { return nil }
            self = .minute(cell)
        }
    }

    static func responseID(_ message: AgentLogObject?, usage: AgentLogObject?) -> String? {
        let ids = [usage?.string("message_id", maxBytes: 256), message?.string("id", maxBytes: 256)]
        return ids.compactMap { $0 }.first { !$0.isEmpty }
    }

    static func usageKey(session: String, id: String) -> String {
        "cursor-transcript:\(session.utf8.count):\(session):\(id)"
    }

    /// The file's last write cannot date older replies.
    private static func responseDate(_ envelope: AgentLogObject) -> Date? {
        if let timestamp = envelope.string("timestamp", maxBytes: 64) { return AgentTimestamp.parseCursor(timestamp) }
        return envelope.unsignedInteger("timestamp").flatMap { AgentLogParser.seconds($0) }
    }

    private static func model(_ message: AgentLogObject) -> String? {
        let candidates = [message.string("model", maxBytes: 256),
                          message.object("modelInfo")?.string("modelId", maxBytes: 256)]
        return candidates.compactMap { $0 }.first { !$0.isEmpty && !$0.hasPrefix("<") }
    }

    /// Replays, streamed updates and multiple replies in the same second need an explicit message ID.
    private static func responseUsage(_ usage: AgentLogObject, state: AgentLogState, date: Date, id: String, model: String) -> AgentLogEntry? {
        guard !state.session.isEmpty else { return nil }
        func count(_ field: String, in object: AgentLogObject) -> Int {
            min(object.unsignedInteger(field) ?? 0, 1_000_000_000_000)
        }
        let output = count("output_tokens", in: usage)
        let reasoning = usage.object("output_tokens_details").map { count("thinking_tokens", in: $0) } ?? 0
        let tokens = AgentTokens(input: count("input_tokens", in: usage),
                                 cacheWrite: count("cache_creation_input_tokens", in: usage),
                                 cacheRead: count("cache_read_input_tokens", in: usage),
                                 output: output, reasoning: min(reasoning, output))
        guard tokens.total > 0 else { return nil }
        let billable = AgentBillable(tokens: tokens)
        let priced = AgentPricing.cost(billable, model: model)
        let record = AgentUsageRecord(provider: .cursor, date: date, model: model, project: state.project,
                                      session: state.session, tokens: tokens, cost: priced.cost, savings: priced.savings)
        return .usage(key: usageKey(session: state.session, id: id), record: record, billable: billable)
    }

    /// Session id and project folder taken from the transcript path, so the
    /// live strip has a name before any line is decoded.
    static func adopt(path: String, into state: inout AgentLogState) {
        if state.session.isEmpty {
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if !name.isEmpty { state.session = AgentLogParser.native(name) }
        }
        if state.project.isEmpty {
            let project = AgentLogParser.cursorProject(from: path)
            if !project.isEmpty { state.project = project }
        }
    }

    /// Compared only within this process when a transcript is rewritten.
    static func promptFingerprint(_ line: Data) -> UInt64 {
        var hasher = Hasher()
        line.withUnsafeBytes { hasher.combine(bytes: $0) }
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }

    private static let tag = Data("<timestamp>".utf8)
    private static let endTag = Data("</timestamp>".utf8)
    private static let escapedEndTag = Data(#"<\/timestamp>"#.utf8)

    /// Cursor prefixes the first user text block with metadata. Tags quoted
    /// in the query, replies and tool inputs do not describe the turn.
    private static func promptTimestamp(_ envelope: AgentLogObject) -> (date: Date, latest: Date)? {
        guard let block = envelope.object("message")?.firstObject(inArray: "content"),
              block.string("type") == "text",
              let bytes = block.stringPrefix("text", maxBytes: 160), bytes.starts(with: tag) else { return nil }

        // Stop at the first markup even if a later closing tag would match.
        let body = bytes.dropFirst(tag.count)
        let value = body.prefix { $0 != UInt8(ascii: "<") }
        let closing = body.dropFirst(value.count)
        guard closing.starts(with: endTag) || closing.starts(with: escapedEndTag) else { return nil }
        return AgentTimestamp.cursorTime(String(decoding: value, as: UTF8.self))
    }
}

extension AgentTimestamp {
    private static let cursorWallClock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEEE, MMM d, yyyy, h:mm a"
        return formatter
    }()

    /// Cursor writes local time like `Wednesday, Nov 18, 2026, 6:09 PM (UTC+8)`.
    static func parseCursor(_ text: String) -> Date? {
        cursorTime(text)?.date
    }

    /// ISO values are exact. A displayed wall time identifies a whole minute.
    fileprivate static func cursorTime(_ text: String) -> (date: Date, latest: Date)? {
        let stamp = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if stamp.first?.isNumber == true {
            guard validCursorISODay(stamp) else { return nil }
            if !stamp.hasSuffix("Z") {
                guard stamp.count >= 6, cursorOffset(stamp.suffix(6)) != nil else { return nil }
            }
            guard let instant = parse(stamp) else { return nil }
            return (instant, instant)
        }

        guard stamp.hasSuffix(")"), let marker = stamp.range(of: " (UTC", options: .backwards),
              let east = cursorOffset(stamp[marker.upperBound...].dropLast()),
              let local = cursorWallClock.date(from: String(stamp[..<marker.lowerBound])) else { return nil }
        let start = local.addingTimeInterval(-TimeInterval(east))
        return (start, start.addingTimeInterval(60))
    }

    /// The shared ISO reader converts days arithmetically, so an impossible
    /// day would otherwise roll into the following month.
    private static func validCursorISODay(_ text: String) -> Bool {
        let fields = text.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0].utf8.count == 4, fields[1].utf8.count == 2, fields[2].utf8.count == 2,
              fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let year = Int(fields[0]), let month = Int(fields[1]), let day = Int(fields[2]),
              (1...12).contains(month) else { return false }
        let lengths = [31, leapYear(year) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...lengths[month - 1]).contains(day)
    }

    private static func cursorOffset(_ zone: Substring) -> Int? {
        guard !zone.isEmpty else { return 0 }
        guard let sign = zone.first, sign == "-" || sign == "+" else { return nil }
        var value = 0
        var digits = 0
        var hours: Int?
        for byte in zone.dropFirst().utf8 {
            if byte == 58 {
                guard hours == nil, digits > 0 else { return nil }
                hours = value
                digits = 0
                value = 0
                continue
            }
            guard digits < 2, byte >= 48, byte <= 57 else { return nil }
            digits += 1
            value = value * 10 + Int(byte - 48)
        }
        let h = hours ?? value
        let m = hours == nil ? 0 : value
        guard digits > 0, hours == nil || digits == 2, h < 24, m < 60 else { return nil }
        return (h * 60 + m) * (sign == "-" ? -60 : 60)
    }
}
