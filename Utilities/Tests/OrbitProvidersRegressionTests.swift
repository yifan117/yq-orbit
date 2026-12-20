// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitProvidersRegressionTests {
    static func run(_ suite: TestSuite) {
        var log = AgentLogState()
        let horizon = Date(timeIntervalSince1970: 635)
        log.cursorUnmeteredMinutes = IndexSet([8, 10, 12])
        log.cursorUnmeteredModelMinutes = ["old": 8, "current": 10]
        log.setUnmeteredResponse(.init(minute: 9), id: "old")
        log.setUnmeteredResponse(.init(minute: 10), id: "current")
        log.cursorUndatedResponseThrough = horizon
        suite.expect(log.dropCursorCoverage(before: horizon)
                     && log.cursorUnmeteredMinutes == IndexSet([10, 12])
                     && log.cursorUnmeteredModelMinutes == ["current": 10]
                     && log.cursorUnmeteredResponses.keys.sorted() == ["current"]
                     && log.cursorEarliestUnmeteredResponse == Date(timeIntervalSince1970: 600),
                     "trimming retains the partial chart minute and updates the response minimum")
        suite.expect(!log.dropCursorCoverage(before: horizon) && log.cursorUndatedResponseThrough == horizon,
                     "repeating an identical cutoff retains an equal observation bound")
        suite.expect(log.dropCursorCoverage(before: horizon.addingTimeInterval(1))
                     && log.cursorUndatedResponseThrough == nil && log.cursorUnmeteredResponses.count == 1,
                     "an undated observation expires independently inside the same minute")
        log.cursorUnmeteredMinutes = []
        suite.expect(log.dropCursorCoverage(before: Date(timeIntervalSince1970: 660))
                     && log.cursorUnmeteredResponses.isEmpty && log.cursorEarliestUnmeteredResponse == nil,
                     "identified gaps still expire without anonymous minutes")

        let host = AgentUsagePollingTests.Host()
        host.cursors["closed"] = .init(modified: horizon.addingTimeInterval(-1800))
        host.syncPolling(now: horizon)
        suite.expect(host.poller?.schedules.isEmpty == true, "the poll window excludes its exact lower bound")
        host.syncPolling(now: horizon.addingTimeInterval(-0.5))
        suite.expect(host.poller?.schedules.count == 1 && host.polling,
                     "a log just inside the poll window reactivates the timer")
    }
}
