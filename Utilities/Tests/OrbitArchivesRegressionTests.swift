// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ Software Solutions modification 2026-12-20 — Exercise Claude weekly renewal evidence at the hour boundaries.

import Foundation

enum OrbitArchivesRegressionTests {
    static func run(_ suite: TestSuite) {
        let week: TimeInterval = 7 * 86_400
        let due = Date(timeIntervalSinceReferenceDate: 4 * week)
        let offSchedule: TimeInterval = -4 * 86_400
        func sample(_ offset: TimeInterval, _ percent: Double?) -> AgentClaudeAppUsage.Sample {
            .init(date: due.addingTimeInterval(offset), organization: nil, used: percent.map { ["sd": $0] } ?? ["fh": 4])
        }
        // Two matching drops confirm the schedule. The most recent drop
        // provides a different date if the original schedule stops holding.
        let history = [
            sample(-2 * week - 60, 90), sample(-2 * week + 60, 0),
            sample(-week - 60, 80), sample(-week + 60, 0),
            sample(offSchedule - 60, 70), sample(offSchedule, 0)
        ]
        func reset(_ observations: [(TimeInterval, Double?)]) -> Date? {
            let samples = history + observations.map { sample($0.0, $0.1) }
            return AgentClaudeAppUsage.limits(from: samples, now: samples.last!.date)?
                .windows.first { $0.id == "claude.sd" }?.resetsAt
        }

        let kept = due.addingTimeInterval(week)
        let moved = kept.addingTimeInterval(offSchedule)
        suite.expect(reset([(-3600, 10), (-1, nil), (1, nil), (3600, 9)]) == moved,
                     "both hour endpoints, ten percent spent and one point of rounding count as a missed renewal")
        suite.expect(reset([(-3601, 10), (60, 10)]) == kept && reset([(-60, 10), (3601, 10)]) == kept,
                     "a reading one second outside either edge cannot establish a missed renewal")
        suite.expect(reset([(0, 20), (60, 20)]) == kept && reset([(-60, 20), (0, 20)]) == kept,
                     "an observation at the renewal supplies neither side of the bracket")
        suite.expect(reset([(-60, 9.99), (60, 10)]) == kept,
                     "light use falls below the threshold for discarding a schedule")
        suite.expect(reset([(-300, 9), (-60, 12), (60, nil), (120, 10), (300, 12)]) == kept,
                     "the first weekly reading after renewal reveals a drop across a session-only sample")
        suite.expect(reset([(-300, 9), (-60, 12), (60, 12)]) == moved,
                     "the last weekly reading before renewal can establish sufficient use")
        suite.expect(reset([(-60, 20), (3600, 21), (3660, 0)]) == kept,
                     "a drop whose span starts on the closing edge protects the schedule")
        suite.expect(reset([(-3660, 30), (-3600, 20), (60, 21)]) == kept,
                     "a drop whose span ends on the opening edge protects the schedule")
        suite.expect(reset([(-60, 8), (60, 8), (week - 60, 15), (week + 60, 16)]) == moved.addingTimeInterval(week),
                     "a later well-observed week can disprove a schedule after an inconclusive week")
    }
}
