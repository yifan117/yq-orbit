// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Exercise pricing, replay and publication boundaries.

import Foundation

enum OrbitUsageRegressionTests {
    static func run(_ suite: TestSuite) {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        let midnight = Date(timeIntervalSince1970: 86_400 * 20_000)
        let prior = AgentPricing.list
        defer { AgentPricing.install(prior) }

        let source = AgentPriceSource.remote.absoluteString
        let folder = "https://raw.githubusercontent.com/yifan117/yq-orbit/main/Utilities/"
        suite.expect(source.hasPrefix(folder)
                     && FileManager.default.fileExists(atPath: String(source.dropFirst(folder.count))),
                     "the published price list comes from a file in this project's own repository")

        let model = "gpt-test"
        let rates = AgentPrice(input: 2, output: 8, cacheRead: 1, cacheWrite: 3, cacheWriteLong: 4,
            fastMultiplier: nil, ultrafast: AgentUltrafastPrice(promotionalMultiplier: 2, listMultiplier: 3,
            listStartsAt: midnight), longContext: AgentLongContext(above: 1_000, input: 2, output: 1.5))
        AgentPricing.install(AgentPriceList(updated: midnight, claude: [], codex: [.init(id: model, price: rates)],
            claudePlans: [], codexPlans: [], webSearch: 0.25, usOnlyMultiplier: 2, tieredModelCount: 1))
        let counts = AgentTokens(input: 500, cacheWrite: 250, cacheRead: 251, output: 100, reasoning: 90)
        var request = AgentBillable(tokens: counts, longCacheWrite: 777, serviceTier: .ultrafast,
                                    domestic: true, webSearches: 1)
        let quote = AgentPricing.cost(request, model: model, at: midnight)
        suite.expect(quote.cost == 0.25 + 34_212.0 / 1_000_000 && quote.savings == 3_012.0 / 1_000_000,
                     "context and tier premiums apply to tokens, with capped long writes and a flat search charge")
        request.isAggregate = true
        suite.expect(AgentPricing.cost(request, model: model, at: midnight).cost == 0.25 + 18_306.0 / 1_000_000,
                     "aggregate counts do not trigger the context surcharge")
        request.serviceTier = .fast
        suite.expect(AgentPricing.cost(request, model: model).cost == nil,
                     "a tiered family may have an Ultrafast schedule without a Fast rate")

        let store = AgentUsageStore()
        let now = midnight.addingTimeInterval(60)
        func snapshot() -> AgentUsageSnapshot {
            store.snapshot(plans: [:], providers: Set(AgentProvider.allCases), now: now, calendar: utc)
        }
        func replay(_ date: Date, _ file: String, tier: AgentServiceTier) {
            let bill = AgentBillable(tokens: counts, serviceTier: tier)
            let price = AgentPricing.cost(bill, model: model, at: date)
            let record = AgentUsageRecord(provider: .codex, date: date, model: model, project: "p", session: "s",
                                          tokens: counts, cost: price.cost, savings: price.savings)
            store.apply([.usage(key: "one", record: record, billable: bill)], file: file, provider: .codex,
                        tracksTurns: false, modified: now, now: now)
        }
        replay(midnight, "latest", tier: .ultrafast)
        suite.expect(snapshot().usage(.today).total.requests == 1, "the first copy belongs to today")
        replay(midnight.addingTimeInterval(-1), "early", tier: .ultrafast)
        let moved = snapshot()
        suite.expect(moved.usage(.today).total.requests == 0 && moved.usage(.week).total.requests == 1
                     && moved.burnRate[.codex]?.cost == 20_808.0 / 1_000_000,
                     "an earlier copy crosses midnight and the promotional boundary without double billing")
        replay(midnight, "other", tier: .standard)
        suite.expect(snapshot().usage(.week).total.unpriced == 1 && store.records.count == 1,
                     "conflicting explicit tiers leave a single unpriced response")
        cursorCopies(suite, store: store, now: now, calendar: utc)
    }

    private static func cursorCopies(_ suite: TestSuite, store: AgentUsageStore, now: Date, calendar: Calendar) {
        let key = CursorReader.usageKey(session: "cursor", id: "response")
        func add(_ file: String, _ tokens: AgentTokens) {
            let record = AgentUsageRecord(provider: .cursor, date: now, model: "other", project: file,
                                          session: "cursor", tokens: tokens, cost: nil, savings: 0)
            store.apply([.usage(key: key, record: record, billable: AgentBillable(tokens: tokens))],
                        file: file, provider: .cursor, tracksTurns: true, modified: now, now: now)
        }
        add("z", AgentTokens(input: 9, output: 1))
        add("a", AgentTokens(input: 1, output: 9))
        store.dropRecords(before: now)
        suite.expect(store.records.count == 1 && store.records.first?.project == "a"
                     && store.records.first?.tokens.total == 10,
                     "a tie keeps one complete reading when earlier records are pruned")
        let revision = store.cursorUsageRevision(for: "cursor")
        store.forgetUsage(files: ["a"])
        suite.expect(store.records.first?.tokens.input == 9 && store.cursorUsageRevision(for: "cursor") == revision,
                     "removing the selected copy restores the surviving counters without losing ID coverage")
        let minute = Int(now.timeIntervalSince1970 / 60)
        let activity = CursorTranscriptActivity(project: "z", minutes: IndexSet(integersIn: (minute - 2)...(minute + 60)),
                                                modelMinutes: ["other": minute])
        let result = store.snapshot(plans: [:], providers: [.cursor], now: now, calendar: calendar, cursorActivity: [activity])
        suite.expect(result.hours.filter(\.observedCursorActivity).count == 1
                     && result.days.filter(\.observedCursorActivity).count == 2
                     && result.usage(.today).models.first?.totals.includesUnmeteredCursorActivity == true,
                     "coverage crosses midnight but stops at the publication minute")
        store.forgetUsage(files: ["z"])
        suite.expect(store.cursorUsageRevision(for: "cursor") == 0 && store.records.isEmpty,
                     "forgetting the final transcript clears counters and coverage")
    }
}
