// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Check reset balances, transcript precision and cross-copy coverage.

import Foundation

enum OrbitAccountsRegressionTests {
    static func run(_ suite: TestSuite) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expiry = now.timeIntervalSince1970
        let credits: [[String: Any]] = [
            ["id": "expired", "expiresAt": expiry], ["id": "undated"], ["id": "used", "status": "spent"],
            ["id": "later", "expiresAt": expiry + 5], ["id": "first", "expiresAt": (expiry + 1) * 1000],
            ["id": "tie", "expiresAt": expiry + 1], ["id": ""]
        ]
        func balance(_ count: Int) -> AgentCodexResetSummary? {
            AgentCodexServer.summary(["rateLimitResetCredits": ["availableCount": count, "credits": credits],
                                      "rateLimits": ["primary": ["usedPercent": 22]]], now: now)
        }
        let listed = balance(1)
        suite.expect(listed?.resets.map(\.id) == ["first", "tie", "later", "undated"] && listed?.available == 4,
                     "expiry is exclusive, equal deadlines retain server order and listed credits bound the count")
        suite.expect(balance(8)?.available == 8 && listed?.checkedAt == now && listed?.limits?.observedAt == now,
                     "additional unlisted credits and the simultaneous limits reading survive decoding")
        suite.expect(AgentCodexServer.summary([:], now: now) == nil
                     && AgentCodexServer.summary(["rateLimitResetCredits": NSNull()], now: now)?.available == 0,
                     "missing credit support differs from a reported empty balance")

        let leap = Date(timeIntervalSince1970: 1_709_164_800)
        suite.expect(AgentTimestamp.parseCursor("2024-02-28T20:30:00-03:30") == leap
                     && AgentTimestamp.parseCursor("Wednesday, Feb 28, 2024, 8:30 PM (UTC-3:30)") == leap
                     && AgentTimestamp.parseCursor("2024-02-29T00:00:00") == nil,
                     "negative half-hour offsets cross midnight while missing zones are rejected")
        func replay(_ prefix: String) -> AgentLogEntry? {
            let line = #"{"role":"user","message":{"content":[{"type":"text","text":"\#(prefix)"}]}}"#
            var state = AgentLogState()
            return CursorReader(replaying: true).parse(Data(line.utf8), state: &state, now: leap.addingTimeInterval(120)).first
        }
        let iso = "<timestamp> 2024-02-29T05:30:00+05:30 </timestamp>"
        let local = #"<timestamp>Thursday, Feb 29, 2024, 5:30 AM (UTC+5:30)<\/timestamp>"#
        suite.expect(replay(iso) == .turnBegan(leap) && replay(local) == .turnBegan(leap.addingTimeInterval(60)),
                     "exact and minute-only prompts bound replay differently at the same instant")
        let oversized = "<timestamp>" + String(repeating: " ", count: 160) + "2024-02-29T00:00:00Z</timestamp>"
        for invalid in ["quoted " + iso, "<timestamp><x>" + iso, oversized,
                        "<timestamp>2023-02-29T00:00:00Z</timestamp>", "<timestamp>2024-02-29T00:00:00+00:60</timestamp>"] {
            suite.expect(replay(invalid) == .turnBegan(leap.addingTimeInterval(120)),
                         "invalid or misplaced prompt metadata falls back to observation time")
        }

        var state = AgentLogState()
        state.session = "α"
        state.cursorUnmeteredMinutes.insert(3)
        state.cursorUnmeteredModelMinutes = ["model": 3]
        state.setUnmeteredResponse(.init(minute: 2, model: "model"), id: "earlier")
        state.setUnmeteredResponse(.init(minute: 5, model: "model"), id: "resolved")
        state.setUnmeteredResponse(.init(undatedThrough: now), id: "unknown")
        let store = AgentUsageStore()
        let key = CursorReader.usageKey(session: state.session, id: "resolved")
        let tokens = AgentTokens(output: 1)
        let record = AgentUsageRecord(provider: .cursor, date: now, model: "model", project: "", session: state.session,
                                      tokens: tokens, cost: nil, savings: 0)
        store.apply([.usage(key: key, record: record, billable: AgentBillable(tokens: tokens))],
                    file: "copy", provider: .cursor, tracksTurns: false, modified: now, now: now)
        let activity = store.transcriptActivity(for: state)
        suite.expect(activity.minutes == IndexSet([2, 3]) && activity.modelMinutes == ["model": 3]
                     && activity.undatedThrough == now, "a metered copy clears only the matching response gap")
        store.forgetUsage(files: ["copy"])
        suite.expect(store.transcriptActivity(for: state).modelMinutes["model"] == 5,
                     "removing the only metered copy exposes that model's latest gap again")
    }
}
