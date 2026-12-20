// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Validate one command header while skipping message and argument text.
// YQ modification 2026-12-20: Classify user controls once and separate Claude billing fields from turn handling.

import Foundation

/// Reads Claude Code session logs. A prompt opens a turn, a reply keeps it
/// going and records its usage, and an interruption, a local command's
/// output or a turn-ending tool result closes the turn again.
struct ClaudeReader: AgentHarnessReader {
    var provider: AgentProvider { .claude }

    func parse(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        if AgentLogParser.contains(line, #""type":"assistant""#) { return claudeAssistant(line, state: &state, now: now) }
        guard AgentLogParser.contains(line, #""type":"user""#) else { return [] }
        let interrupt = AgentLogParser.contains(line, "[Request interrupted by user")
            || AgentLogParser.contains(line, "<local-command-std")
        let terminal = AgentLogParser.contains(line, #""toolEndsTurn":true"#)
        let command = AgentLogParser.contains(line, "<command-name>")
        // Most tool results need only a heartbeat. Decode at most once when
        // the message could carry a control or match an outstanding command.
        let heartbeat: [AgentLogEntry] = state.turnOpen ? [.turnActive(nil)] : []
        guard !state.turnOpen || !state.runningCommands.isEmpty || interrupt || terminal || command else {
            return heartbeat
        }
        let skipPrompt = !state.turnOpen && AgentLogParser.contains(line, #""isSidechain":true"#)
        if skipPrompt && !interrupt && !terminal && !command { return [] }
        guard let json = AgentLogParser.object(line), json["type"] as? String == "user" else { return heartbeat }
        let child = json["isSidechain"] as? Bool == true
        if interrupt && endsTurn(json) {
            return child ? [] : close(&state, at: nil)
        }
        guard !child else { return heartbeat }
        if terminal && json["toolEndsTurn"] as? Bool == true {
            return close(&state, at: AgentLogParser.timestamp(json["timestamp"]) ?? now)
        }
        guard json["isMeta"] as? Bool != true else { return heartbeat }
        if command, let text = messageTexts(json, singleBlock: true).first, let action = localCommand(text) {
            adopt(json, into: &state)
            guard action == .clear else { return [] }
            state.runningCommands.removeAll()
            return close(&state, at: nil)
        }
        if state.turnOpen {
            if !state.runningCommands.isEmpty {
                let message = json["message"] as? [String: Any]
                let blocks = message?["content"] as? [[String: Any]] ?? []
                var hasResult = false
                for block in blocks where block["type"] as? String == "tool_result" {
                    hasResult = true
                    if let key = block["tool_use_id"] as? String { state.runningCommands.remove(key) }
                }
                if !hasResult { state.runningCommands.removeAll() }
            }
            return heartbeat
        }
        guard !skipPrompt else { return [] }
        adopt(json, into: &state)
        state.runningCommands.removeAll()
        state.turnOpen = true
        return [.turnBegan(AgentLogParser.timestamp(json["timestamp"]) ?? now)]
    }

    private func close(_ state: inout AgentLogState, at date: Date?) -> [AgentLogEntry] {
        guard state.turnOpen else { return [] }
        state.turnOpen = false
        return [.turnEnded(date, completed: date != nil, duration: nil)]
    }

    private func claudeAssistant(_ line: Data, state: inout AgentLogState, now: Date) -> [AgentLogEntry] {
        guard let json = AgentLogParser.object(line), json["type"] as? String == "assistant",
              let message = json["message"] as? [String: Any] else { return [] }
        adopt(json, into: &state)
        let date = AgentLogParser.timestamp(json["timestamp"]) ?? now
        var entries: [AgentLogEntry] = []
        let model = AgentLogParser.native(message["model"] as? String ?? "")
        let id = message["id"] as? String ?? ""
        let request = json["requestId"] as? String ?? ""
        if let usage = message["usage"] as? [String: Any], !model.isEmpty, !model.hasPrefix("<") {
            state.model = model
            let billable = charges(usage)
            let key = id.isEmpty && request.isEmpty
                ? "claude:\(state.session):\(date.timeIntervalSince1970)" : "claude:\(id):\(request)"
            let priced = AgentPricing.cost(billable, model: model)
            entries.append(.usage(key: key, record: AgentUsageRecord(
                provider: .claude, date: date, model: model, project: state.project, session: state.session,
                tokens: billable.tokens, cost: priced.cost, savings: priced.savings), billable: billable))
        }
        // A subagent's own ending is not the end of the turn it serves.
        guard json["isSidechain"] as? Bool != true else { return entries }
        // A client can write bare local output with the assistant role. A
        // model reply can quote the same output and still start or end work.
        let stop = message["stop_reason"] as? String
        if stop == nil, request.isEmpty, model == "<synthetic>" || (model.isEmpty && id.isEmpty),
           messageTexts(json, singleBlock: true).contains(where: isLocalOutput) { return entries }
        switch stop {
        case "end_turn", "stop_sequence", "max_tokens", "refusal":
            // An error written in place of a reply, like a spent limit, stops
            // the turn without finishing it.
            let failed = json["isApiErrorMessage"] as? Bool == true || model.hasPrefix("<")
            if state.turnOpen { entries.append(.turnEnded(date, completed: !failed, duration: nil)) }
            state.turnOpen = false
        default:
            for block in message["content"] as? [[String: Any]] ?? []
            where block["type"] as? String == "tool_use" && block["name"] as? String == "Bash" {
                if let id = block["id"] as? String { state.runningCommands.insert(id) }
            }
            // Ahead of the usage, so a reply that opens the turn again, as
            // after an offline end, counts toward it.
            entries.insert(state.turnOpen ? .turnActive(date) : .turnBegan(date), at: 0)
            state.turnOpen = true
        }
        return entries
    }

    private func charges(_ usage: [String: Any]) -> AgentBillable {
        func count(_ field: String, in group: String? = nil) -> Int {
            if let group { return AgentLogParser.int((usage[group] as? [String: Any])?[field]) }
            return AgentLogParser.int(usage[field])
        }
        var cost = AgentBillable()
        cost.domestic = usage["inference_geo"] as? String == "us"
        cost.serviceTier = usage["speed"] as? String == "fast" ? .fast : .standard
        cost.webSearches = count("web_search_requests", in: "server_tool_use")
        cost.longCacheWrite = count("ephemeral_1h_input_tokens", in: "cache_creation")
        cost.tokens = AgentTokens(input: count("input_tokens"), cacheWrite: count("cache_creation_input_tokens"),
                                  cacheRead: count("cache_read_input_tokens"), output: count("output_tokens"),
                                  reasoning: count("thinking_tokens", in: "output_tokens_details"))
        return cost
    }

    private func endsTurn(_ json: [String: Any]) -> Bool {
        messageTexts(json).contains { $0.hasPrefix("[Request interrupted by user") }
            || messageTexts(json, singleBlock: true).contains(where: isLocalOutput)
    }

    private enum LocalCommand { case clear, model }

    private func localCommand(_ text: String) -> LocalCommand? {
        guard text.hasPrefix("<command-") else { return nil }
        let args = text.range(of: "<command-args>")
        if args != nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("</command-args>") {
            return nil
        }
        let header = text[..<(args?.lowerBound ?? text.endIndex)]
        var command: LocalCommand?
        for line in header.split(whereSeparator: \.isNewline) {
            let field = line.trimmingCharacters(in: .whitespaces)
            if field.isEmpty || (field.hasPrefix("<command-message>") && field.hasSuffix("</command-message>")) {
                continue
            }
            guard command == nil else { return nil }
            switch field {
            case "<command-name>/model</command-name>": command = .model
            case "<command-name>/clear</command-name>", "<command-name>/new</command-name>",
                 "<command-name>/reset</command-name>": command = .clear
            default: return nil
            }
        }
        return command
    }

    private func isLocalOutput(_ text: String) -> Bool {
        let output = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (output.hasPrefix("<local-command-stdout>") && output.hasSuffix("</local-command-stdout>"))
            || (output.hasPrefix("<local-command-stderr>") && output.hasSuffix("</local-command-stderr>"))
    }

    /// Direct text only. A command occupies the whole message, while an
    /// interruption may be one of several blocks.
    private func messageTexts(_ json: [String: Any], singleBlock: Bool = false) -> [String] {
        let content = (json["message"] as? [String: Any])?["content"]
        if let text = content as? String { return [text] }
        guard let blocks = content as? [[String: Any]], !singleBlock || blocks.count == 1 else { return [] }
        return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
    }

    private func adopt(_ json: [String: Any], into state: inout AgentLogState) {
        if let session = json["sessionId"] as? String, !session.isEmpty { state.session = AgentLogParser.native(session) }
        if let cwd = json["cwd"] as? String, !cwd.isEmpty { state.project = AgentLogParser.projectName(cwd) }
    }
}
