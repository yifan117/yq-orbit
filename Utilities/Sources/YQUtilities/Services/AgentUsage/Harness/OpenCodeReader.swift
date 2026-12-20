// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Model OpenCode rows and apply session transitions independently of usage.

import Foundation

/// Reads OpenCode database rows as handed over by `AgentOpenCodeReader`.
/// Every session keeps its own turn and model tracking inside the shared
/// state, and a row that arrives after its session went quiet starts a
/// task of its own.
struct OpenCodeReader: AgentHarnessReader {
    var provider: AgentProvider { .opencode }

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        guard AgentLogParser.contains(line, #""role":""#) || AgentLogParser.contains(line, #""type":"reset""#) else { return [] }
        guard let json = AgentLogParser.object(line) else { return [] }
        if json["type"] as? String == "reset" {
            state.openCodeSessions.removeAll()
            state.turnOpen = false
            return [.reset(now)]
        }
        guard let role = json["role"] as? String else { return [] }
        if let name = json["session_id"] as? String, !name.isEmpty { state.session = AgentLogParser.native(name) }
        state.parentSession = json["parent_session_id"] as? String ?? ""
        let row = Row(fields: json, fallback: now)
        let session = state.session
        if state.openCodeSessions[session] == nil {
            state.openCodeSessions = state.openCodeSessions.filter { _, previous in
                guard previous.writingReplyID.isEmpty, let last = previous.lastActivity else { return true }
                return row.date.timeIntervalSince(last) < NotchAgentSupport.idleTurn
            }
        }
        var task = state.openCodeSessions[session] ?? OpenCodeSessionState()
        let prior = task.lastActivity
        if let path = row.directory, !path.isEmpty { task.project = AgentLogParser.projectName(path) }
        task.lastActivity = max(row.date, prior ?? row.date)

        var events: [AgentLogEntry] = []
        switch role {
        case "user":
            if !row.id.isEmpty {
                guard !task.seenUserMessageIDs.contains(row.id) else { return [] }
                remember(row.id, in: &task.seenUserMessageIDs)
                task.activeUserMessageID = row.id
            }
            task.model = row.model ?? task.model
            events = prompt(row.date, previous: prior, task: &task)
        case "assistant":
            task.model = row.model ?? task.model
            events = reply(row, session: session, task: &task)
        case "compaction":
            // The compaction may use a separate model without selecting it for future prompts.
            let name = (json["model"] as? [String: Any])?["id"] as? String
            let override = name.flatMap { $0.isEmpty ? nil : AgentLogParser.native($0) }
            if let charge = openCodeUsage(json, id: row.id, session: session, date: row.date,
                                          model: override ?? task.model, project: task.project) {
                events.append(charge)
            }
            if task.turnOpen {
                let activity = max(row.updated, row.date)
                task.settledAt = nil
                task.lastActivity = max(prior ?? activity, activity)
                events.append(.turnActive(activity))
            }
        case "idle":
            task.writingReplyID = ""
            task.settledAt = nil
            if task.turnOpen {
                let success = json["outcome"] as? String == "succeeded"
                events.append(close(&task, at: row.date, success: success))
            }
        default: return []
        }
        state.openCodeSessions[session] = task
        state.turnOpen = task.turnOpen
        if role != "idle" {
            state.project = task.project
            state.model = task.model
        }
        return events
    }

    private struct Row {
        let fields: [String: Any]
        let date: Date
        let completed: Date?
        let id: String
        let parent: String

        init(fields: [String: Any], fallback: Date) {
            self.fields = fields
            let time = fields["time"] as? [String: Any]
            date = AgentLogParser.seconds(time?["created"] ?? fields["time_created"]) ?? fallback
            completed = AgentLogParser.seconds(time?["completed"])
            id = fields["id"] as? String ?? ""
            parent = fields["parentID"] as? String ?? ""
        }

        var directory: String? {
            let path = fields["path"] as? [String: Any]
            return path?["cwd"] as? String ?? fields["directory"] as? String
        }

        var model: String? {
            let nested = fields["model"] as? [String: Any]
            let direct = fields["model_id"] as? String ?? fields["modelID"] as? String
            let identifier = nested?["modelID"] as? String ?? nested?["id"] as? String
            guard let value = direct ?? identifier ?? fields["model"] as? String,
                  !value.isEmpty else { return nil }
            return AgentLogParser.native(value)
        }

        var updated: Date { AgentLogParser.seconds(fields["time_updated"]) ?? date }

        enum Phase { case writing, continuing, stopped, failed }
        var phase: Phase {
            if let error = fields["error"], !(error is NSNull) { return .failed }
            guard let reason = fields["finish"] as? String else {
                return completed == nil ? .writing : .stopped
            }
            if reason == "tool-calls" || reason == "unknown" { return .continuing }
            if fields["tool_calls"] as? Bool == true || fields["auto_compaction"] as? Bool == true {
                return .continuing
            }
            return .stopped
        }
    }

    private func prompt(_ date: Date, previous: Date?, task: inout OpenCodeSessionState) -> [AgentLogEntry] {
        let expired: Bool
        if let settled = task.settledAt {
            expired = date.timeIntervalSince(settled) >= AgentLogParser.openCodeSettle
        } else {
            expired = task.writingReplyID.isEmpty && date.timeIntervalSince(previous ?? date) >= NotchAgentSupport.idleTurn
        }
        task.activePromptDate = date
        task.settledAt = nil
        if task.turnOpen && !expired { return [.turnActive(date)] }
        let interrupted = task.turnOpen
        task.turnOpen = true
        task.turnStarted = date
        if interrupted { return [.turnEnded(previous, completed: false, duration: nil), .turnBegan(date)] }
        return [.turnBegan(date)]
    }

    private func close(_ task: inout OpenCodeSessionState, at date: Date, success: Bool,
                       fallback: Date? = nil) -> AgentLogEntry {
        let elapsed = (task.turnStarted ?? fallback).flatMap { date < $0 ? nil : date.timeIntervalSince($0) }
        task.turnOpen = false
        task.turnStarted = nil
        task.activeUserMessageID = ""
        task.settledAt = nil
        return .turnEnded(date, completed: success, duration: elapsed)
    }

    private func reply(_ row: Row, session: String, task: inout OpenCodeSessionState) -> [AgentLogEntry] {
        let phase = row.phase
        if let completion = row.completed { task.lastActivity = max(completion, task.lastActivity ?? completion) }
        if let settled = task.settledAt, row.date >= settled { task.settledAt = nil }

        let belongs = row.parent.isEmpty || row.parent == task.activeUserMessageID
        let seenReply = !row.id.isEmpty && task.completedAssistantMessageIDs.contains(row.id)
        let seenParent = !row.parent.isEmpty && task.completedUserMessageIDs.contains(row.parent)
        let advances = belongs && !seenReply && !seenParent
        var events: [AgentLogEntry] = []

        // A new prompt's answer overtaking a different unfinished response
        // means the earlier task was interrupted before it could save an end.
        let pending = task.writingReplyID
        if task.turnOpen, belongs, !row.parent.isEmpty, !row.id.isEmpty, !pending.isEmpty, pending != row.id,
           let latest = task.activePromptDate, let start = task.turnStarted, latest > start {
            task.turnStarted = latest
            events = [.turnEnded(nil, completed: false, duration: nil), .turnBegan(latest)]
        }
        if phase == .writing && !row.id.isEmpty {
            task.writingReplyID = row.id
        } else if pending == row.id {
            task.writingReplyID = ""
        }
        if advances && !task.turnOpen {
            task.turnOpen = true
            task.turnStarted = row.date
            events.append(.turnBegan(row.date))
        }

        // Replayed replies still update metering even when their turn has closed.
        if let charge = openCodeUsage(row.fields, id: row.id, session: session, date: row.date,
                                      model: task.model, project: task.project) {
            events.append(charge)
        }
        switch phase {
        case .stopped, .failed:
            if advances {
                events.append(close(&task, at: row.completed ?? row.updated, success: phase == .stopped, fallback: row.date))
            }
            if !row.id.isEmpty { remember(row.id, in: &task.completedAssistantMessageIDs) }
            if !row.parent.isEmpty { remember(row.parent, in: &task.completedUserMessageIDs) }
        case .writing, .continuing:
            guard advances else { return events }
            // Version 2 supplies explicit idle rows. Older steps settle after a grace period.
            if let completed = row.completed, row.fields["version"] as? Int != 2 {
                task.settledAt = completed
                events.append(.turnSettled(completed))
            } else {
                events.append(.turnActive(row.completed ?? row.date))
            }
        }
        return events
    }

    /// Keeps a bounded number of message ids a session has settled.
    private func remember(_ id: String, in ids: inout Set<String>) {
        if ids.count > 100 { ids.removeFirst() }
        ids.insert(id)
    }

    /// What an OpenCode reply or compaction used, priced from the list when
    /// it knows `model`; nil while it holds no usage. A reply is saved
    /// before its answer arrives, and a shell command run from the prompt,
    /// the reply that hands work to a subtask and a request that failed or
    /// was stopped never hold any usage.
    private func openCodeUsage(_ json: [String: Any], id: String, session: String, date: Date,
                               model: String, project: String) -> AgentLogEntry? {
        let tokensDict = json["tokens"] as? [String: Any] ?? [:]
        let reasoning = AgentLogParser.int(tokensDict["reasoning"])
        let cacheDict = tokensDict["cache"] as? [String: Any] ?? [:]
        let tokens = AgentTokens(input: AgentLogParser.int(tokensDict["input"]), cacheWrite: AgentLogParser.int(cacheDict["write"]),
                                 cacheRead: AgentLogParser.int(cacheDict["read"]),
                                 output: AgentLogParser.int(tokensDict["output"]) + reasoning, reasoning: reasoning)
        let recordedCost = (json["cost"] as? NSNumber)?.doubleValue
        guard tokens.total > 0 || (recordedCost ?? 0) > 0 else { return nil }
        let billable = AgentBillable(tokens: tokens)
        let priced = AgentPricing.cost(billable, model: model)
        // A model the list does not know costs what OpenCode recorded.
        // Local and free models record zero, which stays an estimate so
        // a price the list learns later still applies.
        let cost = priced.cost ?? recordedCost
        let isReported = priced.cost == nil && (recordedCost ?? 0) > 0
        let key = "opencode:\(session):\(id.isEmpty ? "\(date.timeIntervalSince1970)" : id)"
        let record = AgentUsageRecord(provider: .opencode, date: date, model: model, project: project,
                                      session: session, tokens: tokens, cost: cost, savings: priced.savings,
                                      reportedCost: isReported)
        return .usage(key: key, record: record, billable: billable)
    }
}
