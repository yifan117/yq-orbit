// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import Foundation

enum OrbitWidgetsRegressionTests {
    static func run(_ suite: TestSuite) {
        var page = NotchCompactTests.Page()
        page.controls = [.volume, .brightness, .keyboardLight, .timer]
        page.service.selected = .controls
        page.service.modules = []
        func reading(_ event: NotchEvent, level: Double? = 0) -> NotchNotice? {
            page.service.notice = NotchNotice(event: event, title: "", detail: "", symbol: "", level: level)
            return page.headerFeedback
        }
        suite.expect(reading(.volume)?.level == 0, "an empty module list leaves zero-volume feedback visible")
        suite.expect(reading(.timer) == nil && reading(.battery) == nil && reading(.volume, level: nil) == nil,
                     "a shared tile name, a battery fraction and a missing volume value are not slider readings")
        page.service.modules = [.controls]
        page.brightnessSlider = false
        suite.expect(reading(.brightness)?.level == 0 && reading(.volume) == nil && reading(.keyboardLight) == nil,
                     "an unmatched display leaves only brightness in the header")
        page.brightnessSlider = true
        suite.expect(reading(.brightness) == nil, "the matching slider takes over a minimum reading")
        page.service.selected = .music
        suite.expect(reading(.brightness)?.level == 0, "the slider cannot suppress feedback on another page")
    }
}
