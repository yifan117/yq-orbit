// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ Software Solutions, 2026-12-20. Add deterministic pointer and keyboard regression cases.

import Foundation

enum OrbitInputRegressionTests {
    static func run(_ suite: TestSuite) {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        let owners = MouseAppExceptionSupport.enclosingApplications(startingAt: root)
        suite.expect(Array(owners).isEmpty, "app lookup stops at the filesystem root")
        debounce(suite)
        gestures(suite)
        focusAndRouting(suite)
        recovery(suite)
    }

    private static func debounce(_ suite: TestSuite) {
        var keys = KeyboardDebounceState()
        func key(_ code: Int64, _ type: KeyboardDebounceState.EventKind, _ time: UInt64,
                 repeatKey: Bool = false) -> Bool {
            keys.shouldSuppress(keyCode: code, isAutoRepeat: repeatKey, event: type,
                                timestampNanoseconds: time,
                                config: .init(enabled: true, globalWindowMs: 10, keyWindows: [2: 0]))
        }
        let trace = [key(1, .keyDown, 0), key(2, .keyDown, 1), key(1, .keyDown, 2),
                     key(1, .keyUp, 3), key(1, .keyDown, 4), key(1, .keyUp, 5),
                     key(2, .keyDown, 6, repeatKey: true), key(1, .keyDown, 10_000_004),
                     key(1, .keyDown, 10_000_005), key(1, .keyDown, 2)]
        suite.expect(trace == [false, false, true, false, false, false, false, true, false, false],
                     "interleaving cancels release filtering only for real presses, with strict time bounds")

        var clicks = MouseClickDebounceState()
        func click(_ type: MouseClickDebounceEvent, _ time: UInt64) -> Bool {
            clicks.shouldSuppress(button: 2, event: type, timestampNanoseconds: time,
                                  config: .init(enabled: true, windowMilliseconds: 1))
        }
        let buttonTrace = [click(.down, 0), click(.up, 1), click(.down, 2), click(.down, 3),
                           click(.dragged, 900_000), click(.up, 999_999), click(.down, 1_000_001),
                           click(.down, 1_000_002), click(.dragged, 1_000_003), click(.up, 1_000_004)]
        suite.expect(buttonTrace == [false, false, true, true, true, true, false, true, false, false],
                     "a suppressed pair keeps its drag but never extends the accepted release window")
    }

    private static func gestures(_ suite: TestSuite) {
        var wheel = MouseButtonShortcutSupport.SideWheelGestureGate()
        let gap = MouseButtonShortcutSupport.SideWheelGestureGate.quietNanoseconds
        let fired = [wheel.shouldFire(-1, at: 0), wheel.shouldFire(-2, at: gap),
                     wheel.shouldFire(-1, at: gap * 2), wheel.shouldFire(3, at: gap * 3),
                     wheel.shouldFire(-1, at: gap * 3 + 1), wheel.shouldFire(-1, at: 0)]
        suite.expect(fired == [true, true, false, false, true, true],
                     "only wheel packets extend a burst and a clock reversal starts a new one")

        var drag = MouseSpacesGestureSupport.Tracker(origin: .zero)
        suite.expect(drag.advance(to: CGPoint(x: 220, y: 150), now: 0) == .spaceRight,
                     "an exact tie selects the horizontal axis")
        suite.expect(drag.advance(to: CGPoint(x: -800, y: 450), now: 0.1) == nil,
                     "a reversal during the cooldown is banked")
        suite.expect(drag.advance(to: CGPoint(x: -800, y: 450), now: 0.35) == .spaceLeft
                     && drag.advance(to: CGPoint(x: -800, y: 450), now: 1) == nil,
                     "only one reversed step is queued and the vertical axis stays locked out")
        suite.expect(MiddleClickSupport.actionForClick(fingerCount: 4, frameAge: 0.25, settledFor: 0,
                                                       sinceLastTransformEnd: 0.1,
                                                       systemDragGestureEnabled: true) == .swallow,
                     "the bounce guard applies before the press settle delay")
    }

    private static func focusAndRouting(_ suite: TestSuite) {
        var focus = FocusFollowsMouseState()
        focus.recordMovement(to: .zero, at: 0, windowID: 7)
        guard let first = focus.nextEvaluation(at: 1, delayMilliseconds: 250) else {
            suite.expect(false, "a settled window starts a lookup")
            return
        }
        let latest = CGPoint(x: 5, y: 10)
        focus.recordMovement(to: .zero, at: 2, windowID: 7)
        focus.recordMovement(to: latest, at: 3, windowID: 7)
        focus.finishEvaluation(first, succeeded: false)
        focus.finishEvaluation(first, succeeded: true)
        suite.expect(focus.nextEvaluation(at: 3.24, delayMilliseconds: 250) == nil
                     && focus.nextEvaluation(at: 3.25, delayMilliseconds: 250)?.point == latest,
                     "a failed attempt retries from the last motion and ignores a stale completion")
        let ambiguous = MouseNavigationSupport.itemToPress(enabled: [nil, nil], disabled: [[2], [2]],
                                                            searchedInFull: true)
        suite.expect(ambiguous == nil, "two disabled matches stay ambiguous even with identical values")
        let preferred = MouseNavigationSupport.itemToPress(enabled: [nil, 8], disabled: [[1], []],
                                                            searchedInFull: false)
        suite.expect(preferred?.item == 8 && preferred?.shortcut == 1,
                     "an enabled fallback beats a disabled first choice during a partial search")
        let overlay = MouseAppExceptionSupport.Window(frame: .zero, layer: 9, alpha: 0, processID: 2, number: 4)
        suite.expect(MouseAppExceptionSupport.pointerSurface(in: [overlay], receivingWindowID: 4,
                                                             ownProcessID: 1) == overlay,
                     "a direct server hit identifies a surface even with transparent bounds")
    }

    private static func recovery(_ suite: TestSuite) {
        var schedule = MouseAccelerationReapplySchedule()
        let stale = schedule.restart()
        let live = schedule.restart()
        suite.expect(schedule.nextDelay(for: stale) == nil, "an old callback cannot advance the new schedule")
        let delays = (0..<5).compactMap { _ in schedule.nextDelay(for: live) }
        suite.expect(delays == [0, 0.25, 0.75, 1.5, 2.5] && schedule.isCurrent(live),
                     "the final callback stays valid until it requests another delay")
        suite.expect(schedule.nextDelay(for: live) == nil && !schedule.isCurrent(live),
                     "exhaustion invalidates the reapplication token")
    }
}
