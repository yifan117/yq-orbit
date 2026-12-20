// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Add synthetic monitoring and usage regressions.

import Foundation

enum OrbitMonitorRegressionTests {
    static func run(_ suite: TestSuite) {
        usage(suite)
        metrics(suite)
    }

    private static func usage(_ suite: TestSuite) {
        // Format 8 fixture from before the codec refactor. Includes repeated UTF-8
        // strings, unequal recorded and billed tokens and two source paths.
        let bytes = Data(base64Encoded:
            "VkFVQRAIBHRlc3QGY2xhdWRlBWNvZGV4AXIGdGVzdM+AAXMBYQFiAAIBAgEDAgAAAADQHMhABAQFAtCMAUqaAbABIgAAAAAAAAD8PwCAAgAAAAABGAEBAAECAgYHAAAAAADFyGMtwgAAADSMm+HReWxW")!
        guard let archive = AgentUsageArchive.decode(bytes, build: "test"),
              let entry = archive.store.records.first else {
            suite.expect(false, "format 8 checkpoint decodes")
            return
        }
        suite.expect(entry.record.project == "testπ" && entry.record.tokens.input == 9000
                     && entry.billable.tokens.input == 128 && entry.sources == ["a", "b"],
                     "checkpoint preserves billing differences and shared strings")
        suite.expect(AgentUsageArchive.encode(archive, build: "test") == bytes, "format 8 bytes remain stable")
        suite.expect(AgentUsageArchive.decode(bytes.dropLast(), build: "test") == nil, "truncated trailer is rejected")
        var state = AgentLogState()
        state.cursorUnmeteredMinutes = IndexSet([0, 1, 3, 127, 128])
        state.cursorUnmeteredModelMinutes = ["model": 128]
        state.setUnmeteredResponse(.init(minute: 127, model: "model", undatedThrough: nil), id: "reply")
        func checkpoint(_ offset: UInt64) -> AgentUsageArchive.Contents {
            let log = AgentLogCursor.Saved(path: "fixture", provider: .cursor, offset: offset, identity: .max,
                                           discarding: false, modified: .distantPast, state: state,
                                           fingerprint: .max, cursorSample: 128)
            return .init(providers: [.cursor], store: .init(), cursors: [log])
        }
        func restored(_ data: AgentUsageArchive.Contents) -> AgentUsageArchive.Contents? {
            AgentUsageArchive.decode(AgentUsageArchive.encode(data, build: "test"), build: "test")
        }
        suite.expect(restored(checkpoint(40)) == checkpoint(40), "five disjoint and adjacent minutes fit at the bound")
        suite.expect(restored(checkpoint(39)) == nil, "range budget applies across all runs")
        state.cursorUnmeteredModelMinutes["model"] = 2
        suite.expect(restored(checkpoint(40)) == nil, "a model cannot point into a coverage gap")
        state.cursorUnmeteredModelMinutes = [:]
        state.setUnmeteredResponse(.init(minute: 1, model: "", undatedThrough: .distantPast), id: "reply")
        suite.expect(restored(checkpoint(40)) == nil, "a reply cannot have both time representations")

        let data = Data(#"{"version":2,"samples":[{"t":2000,"u":{"sd":149,"fh":false}},{"t":0},{"t":1000,"u":{"fh":-1}}]}"#.utf8)
        let samples = AgentClaudeAppUsage.samples(from: data) ?? []
        suite.expect(samples.map(\.used) == [["fh": 0], ["sd": 100]], "history orders and clamps valid numbers only")
        let day = Date(timeIntervalSince1970: 86_402)
        suite.expect(AgentClaudeAppUsage.limits(from: samples, now: day) == nil, "undated week expires after a day")

        let starts = [day, day, day.addingTimeInterval(1)]
        suite.expect(AgentUsageSummary.index(of: day, in: starts) == 1
                     && AgentUsageSummary.index(of: day.addingTimeInterval(-1), in: starts) == nil,
                     "equal boundaries select the final matching bucket")
        var command = AgentLogState()
        command.turnOpen = true
        let model = Data(#"{"type":"user","message":{"content":"<command-name>/model</command-name>\n<command-args><command-name>/reset</command-name></command-args>"}}"#.utf8)
        let result = ClaudeReader().parse(model, state: &command, now: day)
        suite.expect(command.turnOpen && result.isEmpty, "an argument cannot close a live Claude turn")
        let reset = Data(#"{"type":"user","message":{"content":"<command-message>clear</command-message>\n<command-name>/reset</command-name>"}}"#.utf8)
        _ = ClaudeReader().parse(reset, state: &command, now: day)
        suite.expect(!command.turnOpen, "a reset paired with a message clears the active turn")
        var transcript = AgentLogState()
        let prompt = Data(#"{"role":"user"}"#.utf8)
        let reader = CursorReader()
        _ = reader.parse(prompt, state: &transcript, now: day)
        let events = reader.parse(prompt, state: &transcript, now: day)
        suite.expect(events.first == .turnEnded(day, completed: false, duration: nil)
                     && transcript.turnOpen && transcript.cursorPromptCount == 2,
                     "a second Cursor prompt closes its predecessor before opening another turn")
    }

    private static func metrics(_ suite: TestSuite) {
        var counters = NetworkCounters(received: 10, sent: 1, interfaces: ["en0"])
        var bytes = 0.0
        let sampler = NetworkSampler(counterReader: { counters }, processReader: {
            bytes += 60
            return [NetworkProcessSample(pid: 20, name: "fixture", bytesIn: bytes, bytesOut: 0)]
        })
        suite.expect(sampler.sample(now: 0).downBytesPerSec == nil, "first counter starts a baseline")
        counters.sent += 1
        suite.expect(sampler.sample(now: 2).downBytesPerSec == 0, "suspect counters prime the fallback")
        counters.sent += 1
        let frozen = sampler.sample(now: 4)
        suite.expect(frozen.downBytesPerSec == 30 && frozen.totalDown == 60, "frozen counters use process deltas")
        counters.interfaces = ["en1"]
        counters.received = 500
        let moved = sampler.sample(now: 5)
        suite.expect(moved.downBytesPerSec == nil && moved.totalDown == 60, "switching interfaces preserves totals")
        counters.received = 503
        suite.expect(sampler.sample(now: 15).totalDown == 63, "exactly ten seconds still counts")
        counters.received = 530
        suite.expect(sampler.sample(now: 26).totalDown == 63, "longer gaps rebase without counting")
        suite.expect(PeripheralBatterySupport.percent(from: " 100.49% ") == 100
                     && PeripheralBatterySupport.percent(from: 100.5) == nil
                     && PeripheralBatterySupport.percent(from: Double.nan) == nil, "validate charge after rounding")
        let data = Data(#"{"items":[{"maximumCapacity":75}],"sppower_battery_health_maximum_capacity":"92%"}"#.utf8)
        suite.expect(MaxCapacityProbe.percent(fromSystemProfilerJSON: data) == 92, "direct capacity wins over children")
        suite.expect(DiskSupport.fileSystemLabel(type: " MSDOS ", name: "16 and 32") == "FAT32",
                     "FAT width follows the preferred variant")
    }
}
