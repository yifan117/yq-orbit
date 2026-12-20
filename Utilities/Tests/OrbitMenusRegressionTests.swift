// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20: cover mixer drag boundaries.

import Foundation

enum OrbitMenusRegressionTests {
    static func run(_ suite: TestSuite) {
        let start = CGPoint(x: 8, y: 3)
        suite.expect(!MixerAppDropTarget.canBegin(from: start, to: CGPoint(x: 10, y: 6)),
                     "diagonal movement below four points stays a click")
        suite.expect(MixerAppDropTarget.canBegin(from: start, to: CGPoint(x: 8, y: -1)),
                     "a four-point movement begins the drag")
        let frame = CGRect(x: 10, y: -4, width: 50, height: 20)
        func hit(_ x: CGFloat, _ y: CGFloat, sideways: Bool = false) -> MixerAppDropTarget? {
            MixerAppDropTarget.hit("row", at: CGPoint(x: x, y: y), bounds: frame, sideways: sideways)
        }
        for sideways in [false, true] {
            suite.expect(hit(35, 6, sideways: sideways) == MixerAppDropTarget(id: "row", after: false),
                         "a midpoint belongs to the first half")
            suite.expect(hit(9, 6, sideways: sideways) == nil && hit(35, 17, sideways: sideways) == nil,
                         "leaving either axis removes the marker")
        }
        suite.expect(hit(36, 5)?.after == false && hit(36, 5, sideways: true)?.after == true,
                     "the same location uses different insertion axes for rows and columns")
    }
}
