// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import Foundation

enum OrbitCutoutRegressionTests {
    static func run(_ suite: TestSuite) {
        let controls: [NotchControlItem] = [.volume, .music, .timer, .panel, .calendar, .mixer, .recording]
        let fit = 5 * NotchLayout.shortcutWidth + 4 * NotchLayout.shortcutSpacing
        suite.expect(NotchLayout.naturalContentWidth(.controls, controls: controls, within: fit) == fit
                     && NotchLayout.naturalContentWidth(.controls, controls: controls, within: fit - 0.25) == nil,
                     "only shortcut tiles count towards the exact one-row boundary")
        suite.expect(NotchLayout.naturalContentWidth(.controls, controls: [], within: 1) == NotchLayout.musicContentWidth
                     && NotchLayout.naturalContentWidth(.music, controls: controls, within: 1) == NotchLayout.musicContentWidth
                     && NotchLayout.naturalContentWidth(.timer, controls: controls, within: 1) == NotchLayout.timerContentWidth
                     && NotchLayout.naturalContentWidth(.files, controls: [], within: 500) == nil,
                     "an empty home keeps its floor, player and timer fit themselves, lists fill their page")

        let fade = NotchGlassFade.plan(from: 80, to: 110, endsInGlass: true, current: 0.25)
        let short = NotchGlassFade.plan(from: 80, to: 80.5, endsInGlass: true, current: -1)
        suite.expect(fade.openness(atHeight: 80) == 0.25 && fade.openness(atHeight: 110) == 1
                     && short.solidHeight == 80 && short.range == 1
                     && NotchGlassFade.plan(from: 80, to: 40, endsInGlass: false, current: .nan).solidHeight == 80,
                     "interrupted glass resumes in place and a subpoint opening retains its anchor")
        let fresh = NotchGlassFade.plan(from: 0, to: 200, endsInGlass: true, current: 0)
        suite.expect(fresh.range == NotchGlassFade.stretch && fresh.solidHeight == 200 - fresh.range
                     && NotchGlassFade.plan(from: 80, to: 40, endsInGlass: true, current: 0) == .open
                     && NotchGlassFade.plan(from: 80, to: 120, endsInGlass: true, current: -.infinity) == .open
                     && NotchGlassFade.plan(from: .nan, to: 40, endsInGlass: false, current: 0) == .open,
                     "only a finite fresh opening delays glass until the last stretch")
    }
}
