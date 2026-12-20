// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitStreamsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Tap = RecorderSystemAudioTapLifecycleTests.Tap
        Tap.reset()
        defer { Tap.reset() }
        Tap.device("headphones")
        let tap = Tap()
        tap.queue.sync {
            tap.aggregateID = 0
            tap.rebuildPipelineIfChanged()
            tap.aggregateID = 12
            tap.stopped = true
            tap.rebuildPipelineIfChanged()
            suite.expect(tap.pipelineStops == 0 && tap.pipelineBuilds == 0,
                         "Route notifications cannot restart a missing reader or a stopped tap")

            tap.stopped = false
            var changes = 0
            tap.onDeviceChange = { [weak tap] in
                changes += 1
                if changes == 1 { tap?.rebuildPipelineIfChanged() }
            }
            tap.rebuildPipelineIfChanged()
            suite.expect(changes == 1 && tap.pipelineStops == 0,
                         "A synchronous route notification during interruption is consumed once")
        }
    }
}
