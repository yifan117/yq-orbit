// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Added usage reader regression fixtures.

import Darwin
import Foundation
import SQLite3

enum OrbitReadersRegressionTests {
    static func run(_ suite: TestSuite) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var state = AgentLogState()
        let envelope = AgentLogObject(Data(#"{"data":[{"id":"a\"b","n":99},{"id":"other"}],"id":"root"}"#.utf8))
        let item = envelope?.firstObject(inArray: "data")
        suite.expect(envelope?.string("id") == "root" && item?.string("id") == "a\"b" && item?.unsignedInteger("n") == 99,
                     "an escaped quote in the first element cannot change the envelope")
        suite.expect(AgentLogObject(Data(#"{"id":"a","i\u0064":"b"}"#.utf8)) == nil,
                     "duplicate decoded field names invalidate the envelope")

        func codex(_ payload: String) -> [AgentLogEntry] {
            AgentLogParser.parseCodex(Data((#"{"type":"event_msg","payload":"# + payload + "}").utf8), state: &state, now: now)
        }
        _ = codex(#"{"type":"token_count","info":{"total_token_usage":{"input_tokens":21}}}"#)
        let reset = codex(#"{"type":"token_count","info":{"total_token_usage":{"input_tokens":4}}}"#)
        let next = codex(#"{"type":"token_count","info":{"total_token_usage":{"input_tokens":9,"cached_input_tokens":7}}}"#)
        if case .usage(_, let record, _) = next.first {
            suite.expect(reset.isEmpty && record.tokens == AgentTokens(cacheRead: 7),
                         "a falling total rebases independent Codex token counters")
        } else { suite.expect(false, "Codex emitted the next increment") }

        state = AgentLogState()
        func claude(_ line: String) -> [AgentLogEntry] {
            AgentLogParser.parseClaude(Data(line.utf8), state: &state, now: now)
        }
        _ = claude(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","id":"x"},{"type":"tool_use","name":"Bash","id":"y"}]}}"#)
        let result = claude(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"x","content":"[Request interrupted by user]" }]}}"#)
        suite.expect(result == [.turnActive(nil)] && state.runningCommands == ["y"], "only the matching shell call completed")
        let clear = claude(#"{"type":"user","message":{"content":"<command-name>/reset</command-name>"}}"#)
        suite.expect(clear == [.turnEnded(nil, completed: false, duration: nil)] && state.runningCommands.isEmpty,
                     "reset after a partial result discards pending calls")

        state = AgentLogState()
        let child = #"{"type":"assistant.message","agentId":"s","data":{"apiCallId":"a"}}"#
        _ = AgentLogParser.parseCopilot(Data(child.utf8), state: &state, now: now)
        let shutdown = #"{"type":"session.shutdown","data":{"modelMetrics":{"a":{"requests":{"count":2}},"b":{"requests":{"count":1}}}}}"#
        let totals = AgentLogParser.parseCopilot(Data(shutdown.utf8), state: &state, now: now)
        suite.expect(state.copilotRequests == ["": 2, "a": 1, "b": 0] && totals.count == 2,
                     "one unknown call can cover either model once, leaving one certain and one ambiguous call")
        suite.expect(AgentLogParser.parseCopilot(Data(shutdown.utf8), state: &state, now: now).isEmpty,
                     "replaying the same shutdown charges no more requests")

        state = AgentLogState()
        state.session = "s"
        let first = #"{"role":"assistant","message":{"id":"m","model":"fixture"}}"#
        _ = AgentLogParser.parseCursor(Data(first.utf8), state: &state, now: now)
        let update = #"{"role":"assistant","timestamp":1800000000,"message":{"usage":{"message_id":"m","output_tokens":3,"output_tokens_details":{"thinking_tokens":8}}}}"#
        let events = AgentLogParser.parseCursor(Data(update.utf8), state: &state, now: now)
        if case .usage(let key, let record, _) = events.last {
            suite.expect(key == "cursor-transcript:1:s:m" && record.model == "fixture" && record.tokens.reasoning == 3,
                         "a dated update inherits the model and bounds thinking by output")
        } else { suite.expect(false, "Cursor accepted counters from an identified update") }

        let windows = AgentClaudeServer.limits(["rate_limits_available": true, "rate_limits": [
            "five_hour": ["utilization": true], "seven_day_opus": ["utilization": 102]]], observed: now)
        suite.expect(windows?.windows.map(\.id) == ["claude.so"] && windows?.windows.first?.usedPercent == 100,
                     "Claude excludes a boolean and clamps a numeric model window")
        suite.expect(AgentClaudeServer.current(windows, now: now.addingTimeInterval(86400)) == nil,
                     "undated weekly readings expire exactly a day later")
        database(suite, now: now)
        transcript(suite)
        profile(suite)
        let spaced = AgentLogObject(Data(#"{ "a" : 1,  "b" : [{"id":"x"}] }"#.utf8))
        suite.expect(spaced?.firstObject(inArray: "b")?.string("id") == "x", "field whitespace is skipped between values")
        for depth in [128, 129] {
            let nested = "{\"a\":" + String(repeating: "[", count: depth) + String(repeating: "]", count: depth) + "}"
            suite.expect((AgentLogObject(Data(nested.utf8)) != nil) == (depth == 128), "the depth bound applies to nested values")
        }
    }

    private static func transcript(_ suite: TestSuite) {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "orbit-reader-\(UUID())", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: root) }
        do {
            let folder = root.appending(path: "fixture/agent-transcripts", directoryHint: .isDirectory)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let path = folder.appending(path: "test.jsonl")
            let bytes = Data(repeating: 65, count: 98_304)
            try bytes.write(to: path)
            let handle = try FileHandle(forReadingFrom: path)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0 else {
                suite.expect(false, "Cursor fixture size is available")
                return
            }
            let file = CursorTranscriptAccess.File(handle: handle, info: info)
            var prefix = CursorTranscriptPrefix()
            prefix.append(bytes.prefix(600), pending: 12)
            let boundary = prefix.boundaryChecksum
            prefix.append(Data(bytes.dropFirst(600)), pending: 0)
            suite.expect(CursorTranscriptPrefix.matches(file, upTo: 588, checksum: boundary, shouldContinue: { true }) == true,
                         "a saved checksum excludes the unfinished tail")
            let size = UInt64(bytes.count)
            suite.expect(CursorTranscriptPrefix.matches(file, upTo: size, checksum: prefix.boundaryChecksum,
                                                        shouldContinue: { false }) == nil, "interruption preserves the checkpoint")
            suite.expect(prefix.matches(file, offset: size, grew: true) && prefix.checkedBytes == size / 8,
                         "growth verifies one bounded slice")
            let writer = try FileHandle(forWritingTo: path)
            try writer.seek(toOffset: 100)
            try writer.write(contentsOf: Data([66]))
            try writer.close()
            let continued = prefix.matches(file, offset: size, grew: true)
            let finished = prefix.matches(file, offset: size, grew: false)
            suite.expect(continued && finished && prefix.needsVerification && prefix.checkedBytes == 0,
                         "a change behind the first pass leaves a queued check")
            suite.expect(!prefix.matches(file, offset: size, grew: false), "the queued pass catches an edit behind the first pass")
        } catch { suite.expect(false, "Cursor fixture failed \(error)") }
    }

    private static func profile(_ suite: TestSuite) {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.appending(path: "orbit-profile-\(UUID())", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: home) }
        do {
            let folder = home.appending(path: ".claude-group/team", directoryHint: .isDirectory)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let account = ClaudeAccountProfile(directory: folder.path)
            let metadata = account.profileURL(home: home)
            let json = #"{"oauthAccount":{"emailAddress":" a\u0000@example.invalid "},"cachedUsageUtilization":{"fetchedAtMs":true}}"#
            try Data(json.utf8).write(to: metadata)
            let cached = account.read(home: home)
            suite.expect(ClaudeAccountProfile.discover(home: home) == [account] &&
                         cached.identity?.email == "a@example.invalid" && cached.usageFetched == nil,
                         "a grouped profile strips control characters and rejects a boolean timestamp")
            try Data(#"{"oauthAccount":[],"cachedUsageUtilization":{"fetchedAtMs":1000}}"#.utf8).write(to: metadata, options: .atomic)
            let replacement = account.read(home: home, reusing: cached)
            suite.expect(replacement.rejected && replacement.identity == nil && replacement.usageFetched == nil,
                         "a malformed replacement invalidates both the identity and the cached usage time")
        } catch { suite.expect(false, "profile fixture failed \(error)") }
    }

    private static func database(_ suite: TestSuite, now: Date) {
        let url = FileManager.default.temporaryDirectory.appending(path: "orbit-readers-\(UUID()).db")
        var connection: OpaquePointer?
        defer {
            sqlite3_close(connection)
            try? FileManager.default.removeItem(at: url)
        }
        guard sqlite3_open(url.path, &connection) == SQLITE_OK else { suite.expect(false, "fixture opens"); return }
        func sql(_ statement: String) {
            suite.expect(sqlite3_exec(connection, statement, nil, nil, nil) == SQLITE_OK, "fixture SQL executes")
        }
        sql("""
            CREATE TABLE session_v2(id TEXT PRIMARY KEY, directory TEXT);
            CREATE TABLE session_message(id TEXT PRIMARY KEY, session_id TEXT, time_created INTEGER,
                                         time_updated INTEGER, type TEXT, data TEXT);
            CREATE INDEX session_message_time_created_idx ON session_message(time_created);
            INSERT INTO session_v2 VALUES ('s','/fixture');
            INSERT INTO session_message VALUES ('u','s',1800000000000,1800000000000,'user','{"prompt":"private"}'),
              ('old','s',10,10,'user','{}'),
              ('a','s',1800000000100,1800000000100,'assistant','{"parentID":"u"}');
            """)
        let cursor = AgentLogCursor(path: url.path, provider: .opencode)
        var state = AgentLogState()
        func read() -> [AgentLogEntry] {
            var entries: [AgentLogEntry] = []
            AgentOpenCodeReader.readAppended(cursor, since: now) { line in
                suite.expect(!String(decoding: line, as: UTF8.self).contains("private"), "prompt content stays inside SQLite")
                entries += AgentLogParser.parseOpenCode(line, state: &state, now: now)
            }
            return entries
        }
        suite.expect(read() == [.turnBegan(now), .turnActive(Date(timeIntervalSince1970: 1800000000.1))] &&
                     cursor.offset == 3 && cursor.openCode.open["a"] != nil, "out-of-order old rows advance the cursor without activity")
        sql("""
            UPDATE session_message SET data='{"parentID":"u","finish":"tool-calls","time":{"completed":1800000001000}}' WHERE id='a';
            INSERT INTO session_message VALUES ('i','s',1800000002000,1800000002000,'idle','{"outcome":"succeeded"}');
            """)
        suite.expect(read() == [.turnActive(now.addingTimeInterval(1)), .turnEnded(now.addingTimeInterval(2), completed: true, duration: 2)]
                     && cursor.openCode.open.isEmpty, "changed replies precede newly appended idle rows")
        suite.expect(read().isEmpty, "completed replies are no longer polled")
    }
}
