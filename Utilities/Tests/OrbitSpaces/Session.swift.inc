// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

func CFRunLoopStop(_ loop: Session.Loop) { loop.stopped = true }

final class Session {
    typealias CFRunLoop = Loop
    typealias CFMachPort = Port
    final class Port {
        var enabled = true
    }
    enum CGEvent {
        static func tapEnable(tap: Port, enable: Bool) { tap.enabled = enable }
    }
    final class Loop {
        var stopped = false
        var stop: (() -> Void)?
    }
    func CFRunLoopPerformBlock(_ loop: Loop, _ mode: CFString, _ work: @escaping () -> Void) {
        loop.stop = work
    }
    func CFRunLoopWakeUp(_ loop: Loop) { events.append("wake") }

    final class LifecycleLock {
        var onUnlock: (() -> Void)?
        func withLock<T>(_ work: () -> T) -> T {
            let result = work()
            let callback = onUnlock
            onUnlock = nil
            callback?()
            return result
        }
    }
    let routeLock = NSLock(), lifecycleLock = LifecycleLock()
    var tap: Port? = Port()
    var tapRunLoop: Loop?
    var tapThread: Int?
    var shouldStopTapThread = false, pendingStartAfterStop = true, swallowingMiddleMouseUp = true
    var tapLifecycleGeneration = UInt.max
    var routeSessionActive = true, routeCapturing = false, secureInputRegistrationFailed = true
    var sessionActive: Bool { routeLock.withLock { routeSessionActive } }
    var routePendingStarts = [1, 2], secureInputHotKeys: [Int] = []
    var events: [String] = []
    func cancelSession() {
        routeLock.withLock { routeSessionActive = false }
        events.append("cancel")
    }
    func invalidateSecureInputReplays() { events.append("invalidate") }
    func unregisterSecureInputActionHotKeys() { events.append("unregister") }
    func releaseSecureInputActionsIfIdle() { events.append("release") }
    func applyNativeHotkeySuppressionIfTapLive() { events.append("apply") }
    func restoreNativeHotkeys() { events.append("restore") }

    static func check(_ suite: TestSuite) {
        suite.run("Orbit tap stop and secure input transitions") {
            let idle = Session()
            idle.tap = nil
            // Simulate installation immediately after the stop releases the lock.
            idle.lifecycleLock.onUnlock = { idle.tapThread = 2 }
            idle.removeTap()
            suite.expect(idle.tapThread == 2 && !idle.shouldStopTapThread
                         && !idle.pendingStartAfterStop && idle.tapLifecycleGeneration == 0,
                         "an idle stop retires queued restarts without blocking the next installation")
            let starting = Session()
            starting.tapThread = 1
            starting.removeTap()
            suite.expect(starting.shouldStopTapThread && starting.tap?.enabled == false,
                         "a thread without a published run loop still sees its stop request")
            let live = Session()
            live.tapThread = 1
            let loop = Loop()
            live.tapRunLoop = loop
            live.removeTap()
            suite.expect(live.events == ["cancel", "invalidate", "unregister", "wake"]
                         && !live.swallowingMiddleMouseUp && live.routePendingStarts.isEmpty
                         && live.tap?.enabled == false && live.shouldStopTapThread && !loop.stopped,
                         "routing and guards clear before waking a disabled tap")
            loop.stop?()
            loop.stop = nil
            suite.expect(loop.stopped, "only the scheduled loop block stops the tap")

            let secure = Session()
            secure.secureInputChanged(true)
            suite.expect(!secure.secureInputRegistrationFailed && secure.routePendingStarts.isEmpty
                         && secure.events == ["cancel", "apply", "restore"],
                         "a secure transition drops the open session and restores uncovered shortcuts")
            secure.routeCapturing = true
            secure.events = []
            secure.secureInputChanged(true)
            suite.expect(secure.events == ["release", "apply"], "capture retains ownership while idle guards unwind")
            secure.routeCapturing = false
            secure.secureInputHotKeys = [1]
            secure.events = []
            secure.secureInputChanged(true)
            suite.expect(secure.events == ["release", "apply"], "a registered stand-in prevents native handback")
            secure.routePendingStarts = [3]
            secure.events = []
            secure.secureInputChanged(false)
            suite.expect(secure.events == ["apply"] && secure.routePendingStarts == [3],
                         "leaving secure input rechecks coverage without dropping new work")
        }
    }
}
