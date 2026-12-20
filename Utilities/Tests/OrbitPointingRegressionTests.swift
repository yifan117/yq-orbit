// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ Software Solutions, 2026-12-20. Cover modifier storage, delayed work, tap limits and hover routing.

import CoreGraphics
import Foundation

enum OrbitPointingRegressionTests {
    static func run(_ suite: TestSuite) {
        for bits in 0...31 {
            let flags = GlobalShortcutModifiers(rawValue: bits).intersection(.validMask)
            let expected = flags.hasPrimaryModifier ? flags : SuperKeySupport.defaultModifiers
            let tokens = flags.storageTokens.reversed()
            let raw = (Array(tokens) + Array(tokens)).joined(separator: "+")
            suite.expect(SuperKeySupport.modifiers(from: raw) == expected,
                         "reordered duplicate modifiers decode consistently for mask \(bits)")
        }
        for raw in ["+control", "option++command", "command+", "control+unknown", "shift"] {
            suite.expect(SuperKeySupport.modifiers(from: raw) == SuperKeySupport.defaultModifiers,
                         "invalid modifier storage falls back as a unit for \(raw)")
        }
        var schedule = SuperKeySupport.MappingReapplySchedule()
        let superseded = schedule.restart(delays: [1])
        let current = schedule.restart(delays: [0, 2])
        suite.expect(schedule.nextDelay(for: current) == 0 && schedule.nextDelay(for: superseded) == nil
                     && schedule.nextDelay(for: current) == 2 && schedule.isCurrent(current),
                     "stale wake work cannot advance the current sequence or invalidate its last callback")
        suite.expect(schedule.nextDelay(for: current) == nil && !schedule.isCurrent(current),
                     "requesting a step after the last callback retires its token")
        suite.expect(SuperKeySupport.nextInputSourceID(currentID: "b", enabledIDs: ["a", "b", "c", "b"]) == "c",
                     "cycling follows the first occurrence of a duplicated source")

        func accepts(_ count: Int, _ drag: Bool, _ duration: TimeInterval) -> Bool {
            MiddleClickSupport.tapShouldFire(
                duration: duration, maxMovement: MiddleClickSupport.tapMovementLimit,
                maxSpreadChange: MiddleClickSupport.tapSpreadChangeLimit, exceededFingerCount: false,
                buttonPressedDuring: false, positionUnavailable: false, systemDragGestureEnabled: drag,
                tapFingers: count, secondsSinceLastKeyDown: MiddleClickSupport.tapKeyboardIdle)
        }
        let limit = MiddleClickSupport.tapMaxDuration
        suite.expect(accepts(3, false, limit) && !accepts(3, true, limit) && accepts(4, true, limit)
                     && !accepts(4, false, limit.nextUp) && !accepts(4, false, .nan),
                     "a stationary tap at the limits honours three-finger drag and rejects invalid durations")

        func row(_ owner: Int, _ number: Int, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerPID as String: owner, kCGWindowNumber as String: number,
             kCGWindowLayer as String: 0, kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 20, "Height": 20]]
        }
        var queries: [pid_t] = []
        func hit(_ rows: [[String: Any]]) -> pid_t? {
            FocusFollowsMouseSupport.queryWindow(in: rows, at: CGPoint(x: 1, y: 1), pointerWindowID: 9,
                                                  ownProcessID: 10, clickThroughWindowIDs: [4]) {
                queries.append($0)
                return $0
            }
        }
        let target = row(11, 9)
        suite.expect(hit([row(10, 4), row(0, 3, alpha: 0), row(12, 8), target]) == 11
                     && hit([row(10, 5), target]) == nil && hit([row(0, 4), target]) == nil && queries == [11],
                     "only the receiving app is queried, with interactive local windows and unknown owners blocking")
        let windows = MouseAppExceptionSupport.windows(from: [[:], target])
        suite.expect(windows.count == 1 && windows.first?.number == 9 && windows.first?.frame.width == 20,
                     "exception hit testing ignores malformed windows before a valid target")
    }
}
