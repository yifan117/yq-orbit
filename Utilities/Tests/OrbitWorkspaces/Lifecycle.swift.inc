// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

import AppKit

enum SpaceHopSupport {
    // Pulses
}
final class Hop {
    final class SwitcherActivationWriteGuard { var isActive = true }
    final class App { var isTerminated = false; let processIdentifier: pid_t = 6 }
    enum NSWorkspace { static let shared = NSWorkspaceState() }
    final class NSWorkspaceState { var frontmostApplication: App? = App() }
    enum WindowActivator {
        static var focusReads = 0
        static var writes = [SwitcherActivationWriteGuard]()
        static func focusedWindowID(for pid: pid_t) -> CGWindowID? { focusReads += 1; return 8 }
        static func focusAfterSpaceHop(windowID: CGWindowID, appPID: pid_t, windowOwnerPID: pid_t,
                                       sourcePID: pid_t?, state: Int, writeGuard: SwitcherActivationWriteGuard) {
            writes.append(writeGuard)
        }
    }
    var writeGuard: SwitcherActivationWriteGuard?
    let app = App(), focusState = 1, windowID: CGWindowID = 8
    let appPID: pid_t = 5, windowOwnerPID: pid_t = 6, sourcePID: pid_t? = 7
    var cancelled = false, visible = true, finished = false
    var delays = [Double](), jobs = [() -> Void]()
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) { delays.append(delay); jobs.append(work) }
    func windowSpaceIsVisible() -> Bool { visible }
    func finish() { finished = true }
    // Arrival
    func check(_ suite: TestSuite) {
        let permission = SwitcherActivationWriteGuard()
        writeGuard = permission
        focusOnArrival()
        suite.expect(delays == [0.15, 0.45, 0.9, 1], "all pulses precede final cleanup")
        jobs.removeFirst()()
        suite.expect(WindowActivator.writes.first === permission && WindowActivator.focusReads == 0, "first pulse uses the existing guard without AX")
        jobs.removeFirst()()
        suite.expect(WindowActivator.writes.count == 1 && WindowActivator.focusReads == 1, "a settled window needs no retry")
        visible = false
        jobs.removeFirst()()
        jobs.removeFirst()()
        suite.expect(WindowActivator.writes.count == 2 && finished, "retry while hidden and finish")
        focusOnArrival()
        permission.isActive = false
        for job in jobs { job() }
        jobs.removeAll()
        suite.expect(WindowActivator.writes.count == 2, "user input cancels remaining writes")
    }
}

final class Restore {
    // Queue
    enum DispatchQueue { static let main = DeferredQueue() }
    enum NSWorkspace { static let shared = Center() }
    final class Center {
        var notificationCenter: Center { self }
        func removeObserver(_ token: Any) { events.append("workspace") }
    }
    static var events = [String]()
    let lifecycleLock = NSLock()
    var active = true
    var workspaceObserver: Any? = 1
    var observer: Int? = 2
    func AXObserverGetRunLoopSource(_ token: Int) -> Int { token }
    func CFRunLoopRemoveSource(_ loop: CFRunLoop?, _ source: Int, _ mode: CFRunLoopMode) {
        Self.events.append(observer == source ? "detach" : "early release")
    }
    func CFRunLoopGetMain() -> CFRunLoop? { nil }
    // Detach
    static var generationNow: UInt64 = 1
    static func isCurrentActivation(_ value: UInt64) -> Bool { value == generationNow }
    final class NSRunningApplication {
        init?(processIdentifier: pid_t) {}
        let isTerminated = false, isHidden = true
        func unhide() { events.append("unhide") }
    }
    enum SwitcherSupport { static func activationPlan(targetsSpecificWindow: Bool) -> Bool { targetsSpecificWindow } }
    static func prepareWindowForActivation(windowID: CGWindowID, pid: pid_t, generation: UInt64?) {
        events.append("prepare \(pid)")
        generationNow += 1
    }
    static func activateApp(_ app: NSRunningApplication, plan: Bool, windowID: CGWindowID?,
                            windowOwnerPID: pid_t, generation: UInt64?) { events.append("activate \(plan)") }
    // Activate
    static func check(_ suite: TestSuite) {
        let restore = Restore()
        restore.invalidate()
        restore.invalidate()
        suite.expect(!restore.active && events.isEmpty && DispatchQueue.main.pending.count == 1, "disable now and queue a single teardown")
        DispatchQueue.main.drain()
        suite.expect(events == ["workspace", "detach"] && restore.observer == nil, "remove both observers before releasing AX")
        events = []
        suite.expect(!activateSource(pid: 3, windowID: 5, windowOwnerPID: 4, generation: 1)
                     && events == ["unhide", "prepare 4"], "new activation during AX prevents the final write")
        suite.expect(activateSource(pid: 3, windowID: nil, windowOwnerPID: nil)
                     && events.last == "activate true", "a missing source still requests a single window")
    }
}

final class Watcher {
    typealias CFRunLoop = Int
    let lifecycleLock = NSLock(), stateLock = NSLock()
    var watcherRunLoop: Int?, watcherThread: Int? = 1, keepAliveSource: Int?
    var shouldStopWatcher = false, pendingStartAfterStop = false
    var events = [String]()
    var focusHistory: Watcher { self }
    var current = 0
    func CFRunLoopGetCurrent() -> Int { 1 }
    func CFRunLoopSourceCreate(_ allocator: CFAllocator?, _ order: Int, _ context: inout CFRunLoopSourceContext) -> Int? { 2 }
    func CFRunLoopAddSource(_ loop: Int, _ source: Int, _ mode: CFRunLoopMode) { events.append("install") }
    func CFRunLoopRemoveSource(_ loop: Int, _ source: Int, _ mode: CFRunLoopMode) { events.append("remove") }
    func seedFromWindowServer() { current = 12 }
    func retargetObserver(request: Int) { events.append("target \(request)") }
    func CFRunLoopRun() { events.append("run"); shouldStopWatcher = true; pendingStartAfterStop = true }
    func cancelRetry(reason: String) { events.append("cancel") }
    func detachObserver(reason: String) { events.append("detach") }
    func startWatcher() {
        if watcherRunLoop == nil && watcherThread == nil && keepAliveSource == nil && !shouldStopWatcher && !pendingStartAfterStop {
            events.append("restart")
        }
    }
    // Watcher
    func check(_ suite: TestSuite) {
        runWatcher()
        suite.expect(events == ["install", "target 12", "run", "cancel", "detach", "remove", "restart"],
                     "restart only after retiring the observer, source and old thread")
        events = []
        shouldStopWatcher = true
        runWatcher()
        suite.expect(events == ["install", "target 12", "cancel", "detach", "remove"], "a stop before launch avoids running or restarting")
    }
}
