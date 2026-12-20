// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Check click feedback across exact frame boundaries and cuts.

enum OrbitCompositionRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Motion = RecorderMotion
        let events: [Motion.Click] = [
            .init(time: 0, isDown: true), .init(time: 0.25, isDown: false),
            .init(time: 0.5, isDown: true), .init(time: 0.625, isDown: true),
            .init(time: 0.625, isDown: false), .init(time: 6, isDown: true)
        ]
        var cursor = 0
        func ring(_ time: Double) -> Double? {
            Motion.ringProgress(at: time, clicks: events, cursor: &cursor)
        }

        suite.expect(ring(-0.1) == nil && cursor == 0, "A future press stays available")
        suite.expect(ring(Motion.ringDuration) == 1 && cursor == 0,
                     "A release leaves the exact last frame of a ring visible")
        suite.expect(ring(Motion.ringDuration.nextUp) == nil && cursor == 1,
                     "Only the expired press retires on the next representable time")
        suite.expect(ring(0.625) == 0 && cursor == 1,
                     "A new press restarts the ring even with a simultaneous release")
        suite.expectClose(ring(0.75) ?? -1, 0.3125, "The later of two overlapping presses drives the ring")
        suite.expect(ring(5.9) == nil && cursor == 5 && ring(6) == 0,
                     "A cut retires all intervening events but preserves the first following click")
        suite.expect(ring(7) == nil && cursor == events.count && ring(8) == nil,
                     "The exhausted cursor stays silent")
    }
}
