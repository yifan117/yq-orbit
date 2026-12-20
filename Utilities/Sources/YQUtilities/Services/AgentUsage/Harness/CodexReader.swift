// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Separate Codex allowances and cumulative usage from thread ownership.

import Foundation

/// Reads Codex session logs. Token records and running-total events become
/// usage, task events open and close turns, and limit readings become the
/// account's allowance windows.
struct CodexReader: AgentHarnessReader {
    var provider: AgentProvider { .codex }

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        guard let kind = AgentLogParser.firstType(line) else { return [] }
        if kind.name == "event_msg" {
            guard let nested = AgentLogParser.firstType(line, from: kind.end),
                  AgentLogParser.codexEvents.contains(nested.name) else { return [] }
        } else if !["turn_context", "token_usage_record", "session_meta"].contains(kind.name) {
            return []
        }
        guard let json = AgentLogParser.object(line), let payload = json["payload"] as? [String: Any] else { return [] }
        let eventDate = AgentLogParser.timestamp(json["timestamp"])
        func updateProject() -> String? {
            guard let path = payload["cwd"] as? String, !path.isEmpty else { return nil }
            return AgentLogParser.projectName(path)
        }
        switch json["type"] as? String {
        case "session_meta":
            // History copied from another thread repeats that thread's
            // metadata; only the first line describes this log's own thread.
            let id = (payload["id"] as? String).flatMap { $0.isEmpty ? nil : AgentLogParser.native($0) }
            if let id { state.codexTotalsSession = id }
            guard !state.codexHeaderRead else { return [] }
            state.codexHeaderRead = true
            state.session = id ?? state.session
            state.project = updateProject() ?? state.project
            let source = payload["source"] as? [String: Any]
            state.codexSubagent = source?["subagent"] != nil || source?["internal"] != nil
            if state.codexSubagent,
               let owner = (payload["session_id"] as? String) ?? (payload["parent_thread_id"] as? String),
               owner != state.session, !owner.isEmpty {
                state.codexRoot = AgentLogParser.native(owner)
            }
            return []
        case "turn_context":
            state.project = updateProject() ?? state.project
            if let name = payload["model"] as? String, !name.isEmpty { state.model = AgentLogParser.native(name) }
            state.serviceTier = (payload["service_tier"] as? String).map(AgentLogParser.serviceTier) ?? state.serviceTier
            return []
        case "token_usage_record":
            guard let usage = payload["usage"] as? [String: Any] else { return [] }
            state.sawUsageRecords = true
            if let session = payload["session_id"] as? String, !session.isEmpty, state.session.isEmpty {
                state.session = AgentLogParser.native(session)
            }
            let response = payload["response_id"] as? String ?? ""
            let date = eventDate ?? now
            let key = response.isEmpty ? "codex:\(state.session):\(date.timeIntervalSince1970)" : "codex:\(response)"
            return [codexUsage(AgentLogParser.codexTokens(usage), key: key, date: date, hasEventTimestamp: eventDate != nil,
                               responseTier: payload["service_tier"] as? String, state: state)]
        case "event_msg":
            return codexEvent(payload, eventDate: eventDate, now: now, state: &state)
        default:
            return []
        }
    }

    private func codexEvent(_ payload: [String: Any], eventDate: Date?, now: Date, state: inout AgentLogState) -> [AgentLogEntry] {
        let date = eventDate ?? now
        switch payload["type"] as? String {
        case "token_count":
            var entries = allowances(payload["rate_limits"] as? [String: Any], date: date)
            // A response record supersedes totals. Otherwise even a decrease
            // establishes the baseline for the next counter sample.
            guard !state.sawUsageRecords, let info = payload["info"] as? [String: Any],
                  let counters = info["total_token_usage"] as? [String: Any] else { return entries }
            let previous = state.lastTotal ?? AgentTokens()
            let total = AgentLogParser.codexTokens(counters)
            state.lastTotal = total
            guard total.total > previous.total else { return entries }
            let explicit = info["last_token_usage"] as? [String: Any]
            let tokens = explicit.map(AgentLogParser.codexTokens) ?? total.increase(since: previous)
            let key = "codex:\(state.codexTotalsSession):total:\(total.total)"
            entries.append(codexUsage(tokens, key: key, date: date, hasEventTimestamp: eventDate != nil,
                                      responseTier: payload["service_tier"] as? String, state: state))
            return entries
        case "thread_settings_applied":
            if let tier = (payload["thread_settings"] as? [String: Any])?["service_tier"] as? String {
                state.serviceTier = AgentLogParser.serviceTier(tier)
            }
            return []
        case "task_started":
            state.turnOpen = true
            return [.turnBegan(AgentLogParser.seconds(payload["started_at"]) ?? date)]
        case "task_complete", "turn_aborted":
            let open = state.turnOpen
            state.turnOpen = false
            guard open else { return [] }
            let duration = (payload["duration_ms"] as? NSNumber).map { $0.doubleValue / 1000 }
            return [.turnEnded(AgentLogParser.seconds(payload["completed_at"]) ?? date,
                               completed: payload["type"] as? String == "task_complete", duration: duration)]
        default:
            return []
        }
    }

    private func allowances(_ data: [String: Any]?, date: Date) -> [AgentLogEntry] {
        guard let data else { return [] }
        var result: [AgentLogEntry] = []
        if AgentLogParser.isMainBucket(data),
           let windows = AgentLogParser.codexWindows(data, observed: date), !windows.isEmpty {
            let reading = AgentLimits(provider: provider, windows: windows, observedAt: date, source: .sessionLog)
            result.append(.limits(reading))
        }
        if let plan = data["plan_type"] as? String, !plan.isEmpty {
            result.append(.plan(plan, observedAt: date))
        }
        return result
    }

    private func codexUsage(_ tokens: AgentTokens, key: String, date: Date, hasEventTimestamp: Bool,
                            responseTier: String?, state: AgentLogState) -> AgentLogEntry {
        let tier = responseTier.map(AgentLogParser.serviceTier) ?? state.serviceTier
        let billable = AgentBillable(tokens: tokens, serviceTier: tier ?? .standard, hasEventTimestamp: hasEventTimestamp,
                                     assumesStandardTier: tier == nil)
        let priced = AgentPricing.cost(billable, model: state.model, at: hasEventTimestamp ? date : nil)
        return .usage(key: key, record: AgentUsageRecord(
            provider: .codex, date: date, model: state.model, project: state.project, session: state.session,
            tokens: tokens, cost: priced.cost, savings: priced.savings), billable: billable)
    }
}
