// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import AppKit

enum OrbitNotchcoreRegressionTests {
    static func run(_ suite: TestSuite) {
        navigation(suite)
        scrolling(suite)
        layout(suite)
    }

    private static func navigation(_ suite: TestSuite) {
        let pages: [NotchModule] = [.files, .music, .timer]
        suite.expect(NotchSupport.adjacentModule(to: .files, modules: pages, backwards: true) == .timer
                     && NotchSupport.steppedItem(from: .files, in: pages, backwards: true) == .files,
                     "backwards navigation wraps pages and stops at the first search result")
        suite.expect(NotchSupport.adjacentModule(to: .tools, modules: pages, backwards: true) == .files
                     && NotchSupport.steppedItem(from: .tools, in: pages, backwards: true) == .files,
                     "removing the selected page resets either direction to the first visible item")
        suite.expect(NotchSupport.clipboardKey(keyCode: 126, characters: "", modifiers: .shift,
                                               composing: true) == .reveal
                     && NotchSupport.clipboardKey(keyCode: 126, characters: "", modifiers: .shift,
                                                  composing: false) == nil,
                     "input composition takes precedence over the shifted arrow binding")

        var layout = NotchQuickAccessConfiguration.initial
        let original = layout.buttons
        guard original.count == 5 else {
            suite.expect(false, "the default configuration has five buttons")
            return
        }
        layout.buttons = [original[0], original[2], original[4], original[1], original[3]]
        suite.expect(layout.reorder(original[1].id, by: -1)
                     && layout.buttons == [original[1], original[2], original[4], original[0], original[3]],
                     "a same-side swap leaves the interleaved bottom and opposite buttons in place")
        let positions = NotchQuickAccessLayout.placements(layout, body: CGRect(x: 40, y: 10, width: 400, height: 140),
                                                          headerTop: 78)
        suite.expect(positions.map(\.index) == [0, 0, 0, 1, 1]
                     && positions[0].top == 53 && positions[1].top == 53 && positions[2].top == 240,
                     "both columns shift up together while the bottom button stays centred")
    }

    private static func scrolling(_ suite: TestSuite) {
        var swipe = NotchGestureSupport()
        func sample(_ dy: Double, _ time: Double, began: Bool = false, ended: Bool = false,
                    momentum: Bool = false) -> NotchGestureSupport.Action? {
            swipe.handle(x: 0, y: dy, timestamp: time, began: began, ended: ended, momentum: momentum,
                         precise: true, hasPhase: began || ended, allowVertical: began, allowHorizontal: false,
                         expanded: !began)
        }
        suite.expect(sample(6, 0, began: true) == nil && sample(0, 0.1, ended: true) == nil
                     && sample(5, 0.3) == nil && sample(5, 0.6, momentum: true) == .open
                     && sample(40, 0.7, momentum: true) == nil,
                     "a lift bridge extends the flick window and retains the original closed surface")

        var slider = SliderScroll()
        slider.verticalOnly = true
        func drag(_ phase: SliderScroll.Phase, _ dx: Double, _ dy: Double, _ t: Double) -> SliderScroll.Outcome {
            slider.handle(phase, dx: dx, dy: dy, precise: true, inverted: false, timestamp: t,
                          current: 0.5, range: 0...1)
        }
        suite.expect(drag(.began, 2, 3, 0) == .hold && slider.isChoosingAxis
                     && drag(.changed, 2, 3, 0.1) == .move(0.53) && !slider.isChoosingAxis
                     && drag(.changed, 20, 4, 0.2) == .move(0.55),
                     "the fader accepts the exact bias boundary and carries its level across stale readings")
        suite.expect(drag(.ended, 0, 0, 1) == .hold && drag(.none, 0, 10, 1.3) == .hold
                     && drag(.none, 0, 10, 1.4) == .move(0.55),
                     "a swallowed fader sample does not renew the lift window")

        var scroll = NotchSectionScroll()
        func rows(_ y: Double) -> Int {
            scroll.steps(deltaY: y, timestamp: 1, precise: true, hasPhase: true,
                         began: false, ended: false, momentum: false)
        }
        suite.expect(rows(-211.5) == 2 && rows(0) == 0 && rows(-0.5) == 1 && rows(24) == -1,
                     "a fractional remainder survives idle input and a reversal restores the short step")
        suite.expect(NotchSectionPaging.revealing(row: 6, first: -5, rows: 10, visible: 4) == 3
                     && NotchSectionPaging.revealing(row: 6, first: 99, rows: 10, visible: 4) == 6,
                     "opposite invalid starts project onto opposite ends of the valid interval")
    }

    private static func layout(_ suite: TestSuite) {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let g = NotchGeometry(screen: screen, safeAreaTop: 32, cameraWidth: 180, compactSideRoom: 63.5)
        suite.expect(g.compactTimerGeometry(showsDownloads: false, wing: 48).compactSideRoom == 0
                     && !g.compactTimerGeometry(showsDownloads: false).compactActivityUsesFooter
                     && g.compactCalendarGeometry(wing: 48).compactActivityUsesFooter
                     && g.compactCalendarGeometry(wing: 48, paired: true).compactActivityWingWidth == 48,
                     "a paired countdown can use narrow wings while a timer stays inline and a title drops below")
        let hosted = g.expandedSize(module: .captures, detail: true, panel: true, detailHeight: 10,
                                    capturePreviewHeight: 500)
        suite.expect(hosted == g.expandedSize(module: .tools, toolCount: nil)
                     && g.contentSize(for: hosted).height == g.pageBudget,
                     "a hosted panel wins over both measured detail and capture preview height")
        let cutout = CGRect(x: 10, y: 10, width: 40, height: 20)
        let sliver = CGRect(x: 9, y: 9, width: 42, height: 22)
        let exposed = CGRect(x: 8, y: 10, width: 4, height: 20)
        suite.expect(NotchMenuBarLayout.coveringStatusItems(sliver.union(exposed), statusItems: [sliver, exposed],
                                                            cutout: cutout) == [exposed],
                     "thin margins do not combine across corners to reach the two-point interaction threshold")
        let still = CGSize(width: 300, height: 32)
        let moved = NotchMotion.frames(from: still, to: still, offset: 60)
        suite.expect(moved.duration > NotchMotion.settlingTime(from: still, to: still)
                     && moved.sizes.allSatisfy { $0 == still } && moved.keyTimes.last == 1,
                     "a centre-only transition keeps producing frames until the offset settles")
    }
}
