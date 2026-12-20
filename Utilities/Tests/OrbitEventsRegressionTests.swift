// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Cover input lifecycle transitions and source identity.

import CoreGraphics
import Foundation

enum OrbitEventsRegressionTests {
    static func run(_ suite: TestSuite) {
        cleaning(suite)
        session(suite)
        identity(suite)
    }

    private static func cleaning(_ suite: TestSuite) {
        var gate = CleaningMouseReleaseGate()
        suite.expect(CleaningMouseReleaseGate.releaseWaitLimit == 5, "keep the five-second unlock deadline")
        gate.buttonDown(.max)
        gate.buttonDown(.max)
        suite.expect(!gate.requestDeactivation() && !gate.requestDeactivation(),
                     "repeated unlock attempts still wait for the held button")
        suite.expect(gate.buttonUp(.max) && !gate.buttonUp(.max),
                     "duplicate down events need one release and a duplicate release cannot queue another unlock")
        gate.buttonDown(.min)
        var interrupted = gate
        interrupted.invalidateTrackedPresses()
        suite.expect(!interrupted.buttonUp(.min) && interrupted.requestDeactivation(),
                     "a stale release after a tap gap cannot schedule a second teardown")
        suite.expect(gate.pressedButtons == [.min] && gate.releaseWaitExpired(),
                     "expiry forgets the press in the original gate independently")
        suite.expect(gate.releaseWaitExpired() && !gate.buttonUp(.min) && gate.deactivationPending,
                     "expiry keeps the request pending without accepting a late release")
        gate.buttonDown(3)
        suite.expect(!gate.requestDeactivation() && gate.buttonUp(3),
                     "a fresh press before queued teardown still needs its own release")
        gate.reset()
        gate.buttonDown(3)
        suite.expect(!gate.releaseWaitExpired() && !gate.buttonUp(3) && gate.pressedButtons.isEmpty,
                     "reset cancels the request even if an old timeout arrives")
    }

    private static func session(_ suite: TestSuite) {
        let key = kCGSessionOnConsoleKey as String
        let cases: [(Any, Bool)] = [(false, false), (0, false), (NSNumber(value: 0.0), false),
                                    (-2, true), (0.25, true), ("0", true), (NSNull(), true)]
        for (value, expected) in cases {
            suite.expect(SessionActivitySupport.isOnConsole([key: value]) == expected,
                         "decode console status for \(value) with type \(type(of: value))")
        }
        for mask in 0..<8 {
            let allowed = SessionActivitySupport.tapShouldRun(featureWanted: mask & 1 != 0,
                                                              accessibilityGranted: mask & 2 != 0,
                                                              sessionIsActive: mask & 4 != 0)
            suite.expect(allowed == (mask == 7), "all three tap requirements must hold for mask \(mask)")
            for held in [false, true] {
                let recovery = SessionActivitySupport.disabledTapRecovery(tapHeld: held, tapShouldRun: allowed)
                suite.expect(recovery == (!held ? .leaveStopped : mask == 7 ? .rearm : .tearDown),
                             "recover only owned taps for mask \(mask), held \(held)")
            }
        }
    }

    private static func identity(_ suite: TestSuite) {
        let markers: [Int64] = [0x5652535341494E54, 0x564F5253]
        suite.expect([OwnKeyEvent.quitProtectionMarker, OwnKeyEvent.textSnippetMarker] == markers,
                     "keep the posted-event markers compatible with both senders")
        for data in markers + markers.map({ $0 ^ 1 }) + [0, .min, .max] {
            for pid: Int64 in [0, 17, 18] {
                suite.expect(OwnKeyEvent.isPosted(sourceProcessID: pid, userData: data, ownProcessID: 17)
                             == (pid == 17 || markers.contains(data)),
                             "only an exact marker or local sender identifies an app event, pid \(pid), data \(data)")
            }
        }
    }
}
