// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitTilingRegressionTests {
    static func run(_ suite: TestSuite) {
        let target = WindowLayoutFrame(origin: .zero, size: CGSize(width: 600, height: 900))
        var prior = target
        prior.size.width = 840
        let placement = WindowLayoutSettledFrame(requested: target, actual: prior, pressedAction: .leftHalf)
        let tolerance = WindowLayoutGeometry.frameTolerance
        var measured = target
        measured.size.width = 720
        measured.origin.x = tolerance
        suite.expect(WindowLayoutGeometry.settledFrameRefreshAccepts(
            actual: measured, settled: placement, tolerance: tolerance),
            "a late clamped width can land at the inclusive position tolerance")
        measured.origin.x = tolerance.nextUp
        suite.expect(!WindowLayoutGeometry.settledFrameRefreshAccepts(
            actual: measured, settled: placement, tolerance: tolerance),
            "improved width cannot compensate for a drag just past tolerance")
    }
}
