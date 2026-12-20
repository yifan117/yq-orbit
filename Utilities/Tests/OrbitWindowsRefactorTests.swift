// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification, 2026-12-20. Add regression coverage for Mac window placement.

import CoreGraphics

enum OrbitWindowsRefactorTests {
    static func run(_ suite: TestSuite) {
        let odd = CGRect(x: -1601, y: -901, width: 1601, height: 901)
        let left = WindowLayoutGeometry.rect(for: .leftHalf, current: .zero, visibleFrame: odd)
        let right = WindowLayoutGeometry.rect(for: .rightHalf, current: .zero, visibleFrame: odd)
        suite.expect(left == CGRect(x: -1601, y: -901, width: 801, height: 901)
                     && right == CGRect(x: -801, y: -901, width: 801, height: 901),
                     "both halves round outwards at an odd seam on a negative-origin display")
        suite.expect(WindowLayoutGeometry.rect(for: .centerTwoThirds, current: .zero, visibleFrame: odd)
                     == CGRect(x: -1335, y: -901, width: 1069, height: 901),
                     "centred two thirds resolve both boundaries before rounding")

        let screen = CGRect(x: -1200.75, y: -76.25, width: 1199.5, height: 805.75)
        let sixth = WindowLayoutGeometry.rect(for: .topCenterSixth, current: .zero, visibleFrame: screen,
                                              windowGap: 7.5, screenGap: 3.25)
        suite.expect(sixth == CGRect(x: -797, y: 329, width: 392, height: 398),
                     "fractional shared gaps apply to the rounded tile and leave the top edge alone")
        let constrained = WindowLayoutGeometry.anchoredRect(
            for: .topCenterSixth, targetRect: sixth, actualSize: CGSize(width: 431.25, height: 315.5),
            visibleFrame: screen
        )
        suite.expect(constrained == CGRect(x: -817, y: 411, width: 432, height: 316),
                     "a constrained sixth stays horizontally centred and aligned to the top")
        suite.expect(WindowLayoutGeometry.accepts(actualRect: constrained, targetRect: sixth,
                                                 action: .topCenterSixth, anchorTolerance: 1),
                     "the constrained sixth satisfies both anchors")
        suite.expect(!WindowLayoutGeometry.accepts(actualRect: constrained.offsetBy(dx: 1.25, dy: 0),
                                                  targetRect: sixth, action: .topCenterSixth, anchorTolerance: 1),
                     "high overlap does not compensate for drifting off the centre line")

        let small = CGRect(x: -140.5, y: -76.25, width: 111, height: 59.5)
        suite.expect(WindowLayoutGeometry.screenGapFrame(small, screenGap: 128)
                     == CGRect(x: -125, y: -76.25, width: 80, height: 59.5),
                     "screen gaps cap each axis independently and leave a short axis intact")
        let tiny = WindowLayoutGeometry.rect(for: .topCenterSixth, current: .zero, visibleFrame: small,
                                             windowGap: 128, screenGap: 128)
        suite.expect(tiny.size == CGSize(width: 1, height: 1),
                     "oversized shared gaps keep both dimensions positive")
        let originalTile = WindowLayoutGeometry.rect(for: .topCenterSixth, current: .zero,
                                                     visibleFrame: small, screenGap: 128)
        suite.expect(originalTile.contains(tiny) && small.integral.contains(tiny),
                     "even the minimum tile stays within its assigned space under an oversized gap")
        for invalid in [Double.nan, .infinity, -.infinity] {
            let margin = WindowLayoutGeometry.rect(for: .marginMaximize, current: left, visibleFrame: screen,
                                                   windowGap: 128, screenGap: 128, marginPercent: invalid)
            suite.expect(margin == CGRect(x: -1141, y: -36, width: 1080, height: 726),
                         "a non-finite margin uses five percent of the original fractional screen")
        }

        // An app can impose the same minimum size for every step.
        var previous: WindowLayoutAction?
        for expected in [WindowLayoutAction.rightHalf, .rightTwoThirds, .rightThird, .rightHalf] {
            let next = WindowLayoutGeometry.effectiveAction(for: .rightHalf, current: constrained,
                                                           visibleFrame: screen, previousAction: previous,
                                                           sideRepeatCyclesThirds: true)
            suite.expect(next == expected, "an unchanged measured frame still advances to \(expected)")
            previous = next
        }
        let moved = WindowLayoutGeometry.rectForDisplay(current: right, sourceVisibleFrame: odd,
                                                        destinationVisibleFrame: screen)
        suite.expect(moved == CGRect(x: -803, y: -77, width: 802, height: 807),
                     "transfer keeps a flush right edge and shrinks only the axis that no longer fits")
    }
}
