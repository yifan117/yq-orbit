// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitAirplayRegressionTests {
    static func run(_ suite: TestSuite) {
        let resume = 10 + AirPlayIdleTimer.freshStreamAfter
        for (start, expected) in [(9.0, true), (10, false), (10.5, false)] {
            var idle = AirPlayIdleTimer()
            idle.update(active: false, now: 10, rendererStartedAt: start)
            idle.update(active: false, now: 10.75, rendererStartedAt: start)
            let restart = idle.update(active: true, now: resume, rendererStartedAt: start)
            suite.expect(restart == expected && idle.secondsUntilStop(now: resume, rendererStartedAt: start) == nil,
                         "at the threshold only a renderer predating the first silent report restarts (start \(start))")
        }

        var idle = AirPlayIdleTimer()
        idle.update(active: false, now: 10, rendererStartedAt: 9)
        let stop = 10 + AirPlayIdleTimer.delay
        suite.expect(idle.stopsForSilence(now: stop, rendererStartedAt: 9), "the speaker paused after extended silence")
        idle.forgetSilence()
        suite.expect(idle.update(active: true, now: stop + 1, rendererStartedAt: nil)
                     && !idle.update(active: true, now: stop + 2, rendererStartedAt: nil),
                     "forgetting the countdown preserves a pending wake and consumes it once")

        var watch = AirPlayRendererWatch()
        func check(_ time: Double, playing: Bool, ready: Bool = false) -> Bool {
            watch.shouldReport(failed: false, ready: ready, playing: playing, now: time)
        }
        let start = AirPlayRendererWatch.startLimit
        let stall = AirPlayRendererWatch.stallLimit
        suite.expect(!check(0, playing: false) && !check(start, playing: false, ready: true)
                     && !check(start + 1, playing: true) && !check(start + stall, playing: true),
                     "the startup and stall limits are inclusive grace periods")
        let resumed = 3 * start
        suite.expect(!check(resumed, playing: false) && !check(resumed + stall, playing: true)
                     && check(resumed + stall + 1, playing: true)
                     && !watch.shouldReport(failed: true, ready: false, playing: true, now: resumed + stall + 2),
                     "a nonplaying sample clears a stall without reviving startup and only one failure is reported")
    }
}
