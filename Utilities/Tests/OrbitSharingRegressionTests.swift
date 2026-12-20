// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions for Orbit Utilities.

import Foundation

enum OrbitSharingRegressionTests {
    static func run(_ suite: TestSuite) {
        let panel = CGRect(x: 100, y: 200, width: 60, height: 40)
        let anchor = CGRect(x: 400, y: 250, width: 24, height: 20)
        func near(_ point: CGPoint, expanded: Bool, frame: CGRect?) -> Bool {
            ShelfDockDragSupport.isPointNearDock(point: point, isProximate: expanded, panelFrame: frame,
                                                 anchorFrame: anchor, screenFrame: nil)
        }
        let icon = CGPoint(x: anchor.midX, y: anchor.midY)
        suite.expect(near(icon, expanded: false, frame: panel) && !near(icon, expanded: true, frame: panel),
                     "an expanded card no longer includes the distant menu bar anchor")
        suite.expect(near(icon, expanded: true, frame: .zero) && near(icon, expanded: true, frame: nil),
                     "a missing or unmeasured card still falls back to the anchor")
        let margin = ShelfDockDragSupport.retreatMargin
        suite.expect(near(CGPoint(x: panel.minX - margin, y: panel.midY), expanded: true, frame: panel)
                     && !near(CGPoint(x: panel.maxX + margin, y: panel.midY), expanded: true, frame: panel),
                     "the retreat region includes the lower bound and excludes the upper bound")
        suite.expect(!ShelfDockDragSupport.isPointNearDock(point: .zero, isProximate: true, panelFrame: nil,
                                                          anchorFrame: nil, screenFrame: panel),
                     "the screen alone cannot become a drop zone")
    }
}
