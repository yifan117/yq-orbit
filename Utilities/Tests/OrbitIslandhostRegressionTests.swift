// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import CoreGraphics
import Foundation

enum OrbitIslandhostRegressionTests {
    static func run(_ suite: TestSuite) {
        let display = CGRect(x: -1200, y: 100, width: 1200, height: 800)
        let menu = CGRect(x: -1200, y: 876, width: 440, height: 24)
        let extra = CGRect(x: -460, y: 876, width: 24, height: 24)
        let hidden = CGRect(x: -610, y: 876, width: 20, height: 24)
        let camera = CGRect(x: -690, y: 876, width: 180, height: 24)
        let elsewhere = extra.offsetBy(dx: 1200, dy: 0)
        var reads = 0
        let legacy = NotchMenuBarLayout.statusFrames(screen: display, barHeight: 24,
            windows: [extra, elsewhere], requiresExtras: false) { _ in reads += 1; return nil }
        suite.expect(legacy == [extra] && reads == 0, "valid legacy windows avoid an unnecessary extras query")
        let missing = NotchMenuBarLayout.statusFrames(screen: display, barHeight: 24,
            windows: [extra], requiresExtras: true) { _ in [elsewhere] }
        suite.expect(missing == nil, "a required extras read on the wrong display cannot confirm the gap")
        let room = NotchMenuBarLayout.measuredSideRoom(screen: display, cameraWidth: 180, barHeight: 24,
            menuItems: [menu], statusItems: [elsewhere, hidden, extra], physicalCamera: camera)
        suite.expect(room == 42, "the closer right icon bounds both wings on a negative-origin display")
        suite.expect(NotchMenuBarLayout.measuredSideRoom(screen: display, cameraWidth: 180, barHeight: 24,
            menuItems: [menu], statusItems: [hidden.offsetBy(dx: 85, dy: 0)], physicalCamera: camera) == nil,
            "a partially exposed icon across the housing prevents a clearance estimate")

        var history = NotchMenuBarMeasurements()
        func sample(_ id: UInt32, _ gap: CGFloat, _ scale: CGFloat = 2) -> CGFloat {
            history.height(displayID: id, frame: display, visibleTop: display.maxY - gap,
                           scale: scale, statusBarThickness: 21)
        }
        suite.expect(sample(1, 32) == 32 && sample(2, 28) == 28, "bar measurements belong to each display")
        history.retainDisplays([1])
        suite.expect(sample(2, 0) == 21 && sample(1, 0) == 32, "only connected displays retain a hidden bar")
        suite.expect(sample(1, 0, 1) == 21 && sample(1, 0) == 21, "changing scale invalidates the old reading")

        var layout = NotchQuickAccessConfiguration(side: .left, actions: [.pin, .settings, .explore, .pin])
        let rejected = layout.buttons[3]
        var duplicate = rejected
        duplicate.side = .right
        layout.buttons.append(duplicate)
        layout.buttons[0].label = "  A\r\nB\n  "
        let cleaned = layout.sanitized()
        suite.expect(cleaned.buttons.count == 3 && cleaned.buttons[0].label == "A  B",
                     "overflow still claims its ID and label cleaning keeps separate line separators")
        layout.buttons[3].actionID = "unknown"
        suite.expect(layout.sanitized().buttons.last == duplicate, "unknown actions leave the ID available")

        let active = NotchSupport.compactActivities(timer: true, watch: true, downloads: true, agents: true,
                                                    calendar: true, music: true, keepAwake: true)
        suite.expect(active == [.timer, .watch, .downloads, .agents, .calendar, .music, .keepAwake],
                     "activity priority is independent of registration order")
        suite.expect(NotchSupport.screenIndex(preference: .automatic, builtIn: [false, true, true],
            notched: [true, false, true], main: 1) == 2, "a built-in housing outranks an earlier external housing")
        suite.expect(NotchSupport.screenIndex(preference: .all, builtIn: [false, false],
            notched: [false, true], main: -1, pointer: 2) == 0, "invalid pointer and main indices use the first display")

        let start = CGSize(width: 324, height: 30)
        let target = CGSize(width: 213, height: 30)
        let shifted = NotchResizePlan(drawn: start, target: target, steady: true, offset: -46.5,
                                      continuing: nil, existing: CGSize(width: 400, height: 102))
        suite.expect(shifted.samples.first?.displacement == -46.5 && shifted.samples.last?.displacement == 0
                     && shifted.samples.last?.size == target && shifted.samples.last?.fraction == 1,
                     "a displaced resize lands at the exact camera centre and target size")
        suite.expect(shifted.reservation.height >= 102 && shifted.samples.allSatisfy {
            $0.size.width + 2 * abs($0.displacement) <= shifted.reservation.width
        }, "the old canvas and both edges of the moving strip fit the reserved window")
        let margin = (shifted.reservation.width - target.width) / 2
        suite.expect(margin == margin.rounded(), "both sides reserve whole points around an odd-width destination")

        let first = NotchMotionTimeline(from: target, to: start, begin: 10)
        let end = CGSize(width: 480, height: 100)
        guard let continued = first.continued(to: end, at: 10.08) else {
            suite.expect(false, "an opening strip can continue to a wider page")
            return
        }
        let plan = NotchResizePlan(drawn: target, target: end, steady: false, offset: 0,
                                   continuing: continued, existing: nil)
        suite.expect(plan.start == first.size(at: 10.08) && plan.samples.map(\.size) == continued.frames().sizes,
                     "an interrupted opening keeps the motion already under way")
    }
}
