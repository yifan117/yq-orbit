// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

import AppKit
import ApplicationServices

enum OrbitFocusRegressionTests {
    static func run(_ suite: TestSuite) {
        close(suite)
        verdict(suite)
        pointer(suite)
    }

    private static func close(_ suite: TestSuite) {
        typealias Fixture = SwitcherWindowCloseTests
        defer { Fixture.reset() }
        for response in [AXError.success, .cannotComplete, .failure] {
            Fixture.reset()
            Fixture.pressResult = response
            let sent = Fixture.Activator.closeWindow(windowID: 77, appPID: 20, windowOwnerPID: 30) {
                Fixture.events.append("claim")
                return true
            }
            suite.expect(sent == (response != .failure) && Fixture.events == [
                "app:30", "timeout:app", "timeout:window", "button-read", "timeout:button",
                "claim", "intent:20", "press"
            ], "close resolves the helper, claims once and records the host before a single press (\(response))")
        }

        Fixture.reset()
        var valid = true
        Fixture.onButtonRead = { valid = false }
        let sent = Fixture.Activator.closeWindow(windowID: 77, appPID: 20, windowOwnerPID: 30) { valid }
        suite.expect(!sent && !Fixture.events.contains("intent:20") && !Fixture.events.contains("press"),
                     "losing ownership during lookup prevents both the intent and the press")
    }

    private static func verdict(_ suite: TestSuite) {
        typealias Fixture = SwitcherHoverSelectionTests
        let gate = Fixture.Queue.gate, busy = Fixture.Queue.mainIsBusy
        let access = Fixture.Permissions.shared.accessibility
        defer {
            Fixture.Queue.gate = gate
            Fixture.Queue.mainIsBusy = busy
            Fixture.Permissions.shared.accessibility = access
        }
        Fixture.Queue.gate = nil
        Fixture.Queue.mainIsBusy = false
        Fixture.Permissions.shared.accessibility = true
        guard let key = CGEvent(keyboardEventSource: nil, virtualKey: 13, keyDown: true) else {
            return suite.expect(false, "construct synthetic W")
        }
        key.flags = .maskCommand
        key.keyboardSetUnicodeString(stringLength: 1, unicodeString: Array("w".utf16))
        for blocked in [false, true] {
            let service = Fixture.Service()
            service.sessionActive = true
            var granted: [Bool] = []
            service.onLetter = { [weak service] _, claim in
                service?.routeCapturing = blocked
                granted.append(claim())
                service?.routeCapturing = false
                granted.append(claim())
            }
            let result = service.verdictFromMain(type: .keyDown, event: key)
            suite.expect(result == nil && granted == [!blocked, blocked] && !service.routeTapRecoveryPending,
                         "a denied claim can retry, a committed one cannot, and completion avoids recovery")
            suite.expect(service.verdictFromMain(type: .keyUp, event: key)?.takeUnretainedValue() === key
                         && !service.routeTapRecoveryPending, "pass-through returns the same object without recovery")
        }

        let replaced = Fixture.Service()
        replaced.sessionActive = true
        var staleClaim: Bool?
        replaced.onLetter = { [weak replaced] _, claim in
            replaced?.sessionStartGeneration &+= 1
            staleClaim = claim()
        }
        _ = replaced.verdictFromMain(type: .keyDown, event: key)
        suite.expect(staleClaim == false && !replaced.routeTapRecoveryPending,
                     "a nested session change cannot authorise a stale close or reset the new session")
    }

    private static func pointer(_ suite: TestSuite) {
        let host = WindowDirectionalModifierRuntimeTests.Host()
        defer { host.stopPointerTap() }
        let both: WindowLayoutPointerDemand = [.gesture, .edgeSnap]
        host.syncPointerTap(for: both)
        let original = host.pointerTap
        host.refuseTap = true
        host.syncPointerTap(for: .gesture)
        suite.expect(original != nil && host.pointerTapDemand == .gesture && host.registeredPointerDemand == both,
                     "refused contraction narrows routing while preserving the installed mask")
        host.syncPointerTap(for: both)
        suite.expect(host.pointerTap === original && host.pointerTapDemand == both && host.tapMasks.count == 2,
                     "returning to the installed mask restores routing without another registration")
        host.refuseTap = false
        host.syncPointerTap(for: .edgeSnap)
        host.refuseTap = true
        host.syncPointerTap(for: .gesture)
        suite.expect(host.pointerTap == nil && host.pointerTapSource == nil && host.pointerTapDemand.isEmpty
                     && host.registeredPointerDemand.isEmpty, "a disjoint failed replacement leaves no stale tap")
    }
}
