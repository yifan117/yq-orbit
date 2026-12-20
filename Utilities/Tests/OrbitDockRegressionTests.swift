// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20: Add Dock geometry and filtering regressions.

import CoreGraphics

enum OrbitDockRegressionTests {
    static func run(_ suite: TestSuite) {
        // Exact fit for three cards and two gaps, then one point less.
        for edge in [DockPreviewOrientation.bottom, .left, .right] {
            for pinned in [true, false] {
                let vertical = !pinned && edge != .bottom
                for extent in [399, 400] {
                    let screen = CGRect(x: -1200, y: -500, width: vertical ? 700 : extent,
                                        height: vertical ? extent : 700)
                    let width: CGFloat = vertical ? 70 : 110
                    let height: CGFloat = vertical ? 110 : 70
                    let count = DockPreviewSupport.visibleCardCount(
                        itemCount: 9, screenVisibleFrame: screen, orientation: edge, isPinned: pinned,
                        padding: 10, cardWidth: width, cardHeight: height, spacing: 5)
                    let size = DockPreviewSupport.panelSize(
                        itemCount: 9, screenVisibleFrame: screen, isPinned: pinned, orientation: edge,
                        padding: 10, cardWidth: width, cardHeight: height, spacing: 5)
                    let length: CGFloat = extent == 400 ? 360 : 245
                    suite.expect(count == (extent == 400 ? 3 : 2), "Only complete cards fit on the scroll axis")
                    suite.expect(size.width == (vertical ? 90 : length)
                                 && size.height == (vertical ? length : (pinned ? 118 : 90)),
                                 "Pinned header and row direction agree with the visible card count")
                }
            }
        }

        let screen = CGRect(x: -820, y: -380, width: 800, height: 360)
        let icon = CGRect(x: -84, y: -84, width: 64, height: 64)
        let frame = DockPreviewSupport.panelFrame(anchor: icon, panelSize: CGSize(width: 250, height: 500),
                                                   screenVisibleFrame: screen, orientation: .right)
        suite.expect(frame == CGRect(x: -340, y: -372, width: 250, height: 344),
                     "A right Dock keeps its gap and caps an oversized panel on an offset screen")
        let corridor = DockPreviewSupport.hoverCorridor(iconFrame: icon, panelFrame: frame,
                                                        orientation: .right, margin: 0)
        suite.expect(corridor.contains(CGPoint(x: -87, y: -50))
                     && !corridor.contains(CGPoint(x: -87, y: -100)),
                     "Only the icon-height strip bridges a side Dock gap")

        let original = CGRect(x: -800, y: -390, width: 400, height: 200)
        let shifted = original.offsetBy(dx: 0, dy: 10)
        suite.expect(DockPreviewFrameSupport.wasConstrained(shifted.offsetBy(dx: 2, dy: -2),
                                                             original: original, visibleFrame: screen),
                     "Independent two-point rounding stays within the restoration tolerance")
        suite.expect(!DockPreviewFrameSupport.wasConstrained(shifted.offsetBy(dx: 2.01, dy: 0),
                                                              original: original, visibleFrame: screen),
                     "Movement beyond the rounding tolerance is left alone")

        let ids = ["com.example.Draw-2", "bad..id", "com.apple.Image_Capture", ".app", "app.",
                   "com.example.Draw-2", "com.example.猫", "/Applications/App.app"]
        suite.expect(DockPreviewAppFilter.sanitizedSelection(ids) == ["com.example.Draw-2", "com.apple.Image_Capture"],
                     "App selection preserves valid identifiers in input order and rejects empty or non-ASCII components")
    }
}
