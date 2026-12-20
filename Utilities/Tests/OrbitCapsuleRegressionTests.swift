// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitCapsuleRegressionTests {
    static func run(_ suite: TestSuite) {
        let bar = NotchCommandBarHeightTests.Service()
        bar.commandBarHeight = 80
        for invalid in [CGFloat.nan, .infinity, -.infinity, 0, -1] {
            bar.updateCommandBarHeight(invalid)
        }
        suite.expect(bar.measuredCommandBarHeight == nil, "invalid sizes cannot start a resize")
        bar.updateCommandBarHeight(120.2)
        bar.updateCommandBarHeight(.nan)
        suite.expect(bar.measuredCommandBarHeight == 121, "invalid rows preserve the pending fit")
        bar.updateCommandBarHeight(79.9)
        suite.expect(bar.measuredCommandBarHeight == 80 && bar.resizes.isEmpty,
                     "returning to the current height supersedes a queued expansion")

        var drained = false
        DispatchQueue.main.async { drained = true }
        let deadline = Date(timeIntervalSinceNow: 2)
        while !drained && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001))
        }
        suite.expect(drained && bar.measuredCommandBarHeight == nil && bar.resizes.isEmpty,
                     "a reverted measurement consumes its slot without a redundant refresh")
    }
}
