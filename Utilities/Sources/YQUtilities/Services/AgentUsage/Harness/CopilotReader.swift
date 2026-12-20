// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Resolve request identities and reconcile overlapping shutdown counts.

import Foundation

/// Reads the append-only event log Copilot CLI and the GitHub Copilot app
/// share. Only session context, turn boundaries and cumulative model
/// counters are decoded; prompts, replies, reasoning and tool arguments are
/// ignored.
struct CopilotReader: AgentHarnessReader {
    var provider: AgentProvider { .copilot }

    var readsFullHistoryFirst: Bool { true }

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        guard let envelope = AgentLogObject(line), let type = envelope.string("type"),
              AgentLogParser.copilotEvent(type), let data = envelope.object("data") else { return [] }
        let agent = nonempty(envelope.string("agentId"))
        let date = AgentLogParser.timestamp(envelope.value("timestamp")) ?? now
        let selected = nonempty(data.string("model"))
        // Child replies are billable but cannot change the parent context.
        if let agent {
            guard type == "assistant.message" else { return [] }
            return copilotActivity(data, envelope: envelope, agent: agent, model: selected ?? "",
                                   date: date, state: &state)
        }
        switch type {
        case "user.message", "assistant.turn_start":
            let edge: AgentLogEntry = state.turnOpen ? .turnActive(date) : .turnBegan(date)
            state.turnOpen = true
            state.copilotTurnID = type == "user.message" ? nil : data.string("turnId")
            state.model = selected ?? state.model
            state.copilotFinalResponse = false
            return [edge, .turnContext(model: state.model, project: state.project)]
        case "assistant.message":
            state.model = selected ?? state.model
            var events = copilotActivity(data, envelope: envelope, agent: nil, model: state.model,
                                         date: date, state: &state)
            switch data.string("phase") {
            case "thinking", "commentary": state.copilotFinalResponse = false
            default: state.copilotFinalResponse = !data.hasItems("toolRequests")
            }
            if state.turnOpen {
                events.append(.turnContext(model: state.model, project: state.project))
                events.append(.turnActive(date))
            }
            return events
        case "assistant.turn_end":
            guard state.turnOpen,
                  state.copilotTurnID == nil || state.copilotTurnID == data.string("turnId") else { return [] }
            guard state.copilotFinalResponse else { return [.turnActive(date)] }
            state.turnOpen = false
            state.copilotFinalResponse = false
            return [.turnEnded(date, completed: true, duration: nil)]
        case "session.start", "session.context_changed", "session.model_change":
            if type == "session.start" {
                state.session = nonempty(data.string("sessionId")) ?? state.session
                state.model = nonempty(data.string("selectedModel")) ?? state.model
            }
            if type == "session.model_change" {
                state.model = nonempty(data.string("newModel")) ?? state.model
            } else if let context = type == "session.start" ? data.object("context") : data {
                let location = nonempty(context.string("gitRoot"))
                    ?? nonempty(context.string("cwd"))
                    ?? nonempty(context.string("repository"))
                if let location { state.project = AgentLogParser.projectName(location) }
            }
            guard type != "session.start", state.turnOpen else { return [] }
            return [.turnContext(model: state.model, project: state.project)]
        case "abort":
            guard state.turnOpen else { return [] }
            state.turnOpen = false
            state.copilotFinalResponse = false
            return [.turnEnded(date, completed: false, duration: nil)]
        case "session.shutdown":
            var entries = copilotUsage(data.value("modelMetrics") as? [String: Any], event: envelope.string("id"),
                                       date: date, state: &state)
            if state.turnOpen {
                state.turnOpen = false
                entries.append(.turnEnded(date, completed: false, duration: nil))
            }
            return entries
        default:
            return []
        }
    }

    private func copilotActivity(_ data: AgentLogObject, envelope: AgentLogObject, agent: String?,
                                 model: String, date: Date, state: inout AgentLogState) -> [AgentLogEntry] {
        let owner = agent.map { "agent:" + $0 } ?? "root"
        let request: String
        if let call = nonempty(data.string("apiCallId")) {
            request = owner + ":api:" + call
        } else {
            let fallback = nonempty(data.string("messageId")) ?? envelope.string("id") ?? String(date.timeIntervalSince1970)
            request = owner + ":message:" + fallback
        }
        let key = "copilot:\(state.session):\(request):activity"
        let prior = state.copilotRequestModels[request]
        if let prior, !prior.isEmpty || model.isEmpty { return [] }
        state.copilotRequests[model, default: 0] += 1
        state.copilotRequestModels[request] = model
        if let prior {
            state.copilotRequests[prior, default: 0] -= 1
            return [.usageModel(key: key, model: model)]
        }
        return [.usage(key: key, record: AgentUsageRecord(
            provider: .copilot, date: date, model: model, project: state.project, session: state.session,
            tokens: AgentTokens(), cost: 0, savings: 0), billable: AgentBillable(isAggregate: true))]
    }

    private func copilotUsage(_ metrics: [String: Any]?, event: String?, date: Date,
                              state: inout AgentLogState) -> [AgentLogEntry] {
        guard let metrics else { return [] }
        var changes: [String: AgentTokens] = [:]
        for (name, raw) in metrics {
            guard let metric = raw as? [String: Any] else { continue }
            let sample = copilotTokens(metric)
            let before = state.copilotTotals.updateValue(sample, forKey: name) ?? AgentTokens()
            changes[name] = sample.total < before.total ? sample : sample.increase(since: before)
            let calls = metric["requests"] as? [String: Any]
            let minimum = sample.total > 0 ? 1 : 0
            let reported = AgentLogParser.int(calls?["count"])
            state.copilotReportedRequests[name] = max(minimum, reported, state.copilotReportedRequests[name] ?? 0)
        }

        // Each model can explain at most 'unknown' requests, but together
        // they can spend that allowance only once. Keep the overlap unnamed.
        let unknown = state.copilotRequests[""] ?? 0
        var overlap = -unknown
        var additions: [String: Int] = [:]
        for (name, reported) in state.copilotReportedRequests {
            let needed = max(0, reported - (state.copilotRequests[name] ?? 0))
            let possible = min(unknown, needed)
            overlap += possible
            additions[name] = needed - possible
        }
        if overlap > 0 { additions["", default: 0] += overlap }

        let checkpoint = nonempty(event) ?? String(date.timeIntervalSince1970)
        var result: [AgentLogEntry] = []
        for name in additions.keys.sorted() {
            let count = additions[name] ?? 0
            state.copilotRequests[name, default: 0] += count
            let delta = changes[name] ?? AgentTokens()
            guard count > 0 || delta.total > 0 else { continue }
            let model = AgentLogParser.native(name)
            let billable = AgentBillable(tokens: delta, isAggregate: true)
            let quote = AgentPricing.cost(billable, model: model)
            let record = AgentUsageRecord(provider: provider, date: date, model: model, project: state.project,
                                          session: state.session, requests: count, tokens: delta,
                                          cost: quote.cost, savings: quote.savings)
            result.append(.usage(key: "copilot:\(state.session):\(checkpoint):\(model)", record: record, billable: billable))
        }
        return result
    }

    private func nonempty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return AgentLogParser.native(text)
    }

    private func copilotTokens(_ metric: [String: Any]) -> AgentTokens {
        let details = metric["tokenDetails"] as? [String: Any] ?? [:]
        let usage = metric["usage"] as? [String: Any] ?? [:]
        func count(_ detail: String, _ fallback: String) -> Int {
            if let value = (details[detail] as? [String: Any])?["tokenCount"] { return AgentLogParser.int(value) }
            return AgentLogParser.int(usage[fallback])
        }
        return AgentTokens(input: count("input", "inputTokens"),
                           cacheWrite: count("cache_write", "cacheWriteTokens"),
                           cacheRead: count("cache_read", "cacheReadTokens"),
                           output: count("output", "outputTokens"),
                           reasoning: AgentLogParser.int(usage["reasoningTokens"]))
    }
}
