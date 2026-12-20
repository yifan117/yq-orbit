// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import CoreGraphics
import Foundation

enum OrbitPieRegressionTests {
    static func run(_ suite: TestSuite) {
        let settings = ScrollSpeedPreferences(isAvailable: true, boolFor: { _ in true },
                                              stringFor: { _ in "control" }, intFor: { _ in 3 })
        let tick = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                           wheel1: 1, wheel2: 0, wheel3: 0)!
        tick.flags = .maskControl
        var probes = [String]()
        func probe(_ name: String, _ result: Bool) -> Bool {
            probes.append(name)
            return result
        }
        func match(excluded: Bool = false, own: Bool = false) -> ScrollHorizontalModifier? {
            probes.removeAll()
            return settings.matchingModifier(for: tick, horizontalModifier: .control,
                                             isExcepted: probe("exception", excluded),
                                             targetsOwnWindow: probe("window", own))
        }
        suite.expect(match() == nil && probes.isEmpty, "vertical conversion wins before any target reads")
        tick.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -0.125)
        suite.expect(match() == .control && probes == ["exception", "window"],
                     "even fractional diagonal movement bypasses horizontal conversion")
        suite.expect(match(excluded: true) == nil && probes == ["exception"], "exceptions skip the window probe")
        suite.expect(match(own: true) == nil && probes == ["exception", "window"], "our own window keeps normal speed")
        tick.flags.insert(.maskAlternate)
        suite.expect(match() == nil && probes.isEmpty, "extra modifiers leave a diagonal tick alone")
    }
}
