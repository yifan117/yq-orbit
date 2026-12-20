// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import ApplicationServices

let suite = TestSuite()
// QUEUE
// SUPPORT_TYPES
enum SwitcherSupport {
    // SUPPORT
}
struct App {
    let processIdentifier: pid_t
    static var name = "Editor"
    var executableURL: URL? { nil }
    var localizedName: String? { Self.name }
    var isTerminated = false, isHidden = false
    init?(processIdentifier: pid_t) { self.processIdentifier = processIdentifier }
}

enum SpaceWindowBridge {
    typealias NSRunningApplication = App
    static var events = [Int]()
    static var processForPID: ((pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus)? = { _, _ in noErr }
    static var setFrontProcess: ((UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError)?
    static var postEventRecord: ((UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError)?
    // BRIDGE

    static func check() {
        var result = CGError.failure
        setFrontProcess = { _, id, flags in
            suite.expect(id == 7 && flags == 0x200, "front the requested window as a user action")
            events.append(0)
            return result
        }
        suite.expect(!frontWindow(7, ownerPID: 10) && events.isEmpty, "no partial activation without press transport")
        postEventRecord = { _, bytes in
            events.append(Int(bytes[8]))
            if bytes[8] == 1 {
                let record = UnsafeRawPointer(bytes)
                suite.expect(record.loadUnaligned(fromByteOffset: 0x3c, as: CGWindowID.self) == 7 &&
                             record.loadUnaligned(fromByteOffset: 0x20, as: CGPoint.self) == CGPoint(x: 300000, y: 300000),
                             "press embeds the window ID and an off-content location")
            }
            return .success
        }
        for handoff in [false, true] {
            events = []
            let attempt = makeKeyWithPress(7, ownerPID: 10, handoff: handoff)
            suite.expect(attempt == .delivered && events == (handoff ? [13, 0] : [0, 13]),
                         "refused activation sends exactly one gain in handoff order")
        }
        result = .success
        events = []
        suite.expect(frontWindow(7, ownerPID: 10) && events == [0, 1], "fronting needs only a down event")
        events = []
        suite.expect(makeKeyWithPress(7, ownerPID: 10, handoff: true) == .delivered && events == [13, 0, 1, 2],
                     "focus handoff pairs a successful press with its release")
        App.name = "wine-preloader"
        events = []
        suite.expect(frontWindow(7, ownerPID: 10) && events == [0], "compatibility apps receive no press")
        App.name = "Editor"
    }
}

final class SwitcherActivationWriteGuard {
    var isActive = true
    func invalidate() { isActive = false }
}
struct SwitcherWindowFocusRetryState {}
enum WindowActivator {
    typealias NSRunningApplication = App
    static let activationAXQueue = DeferredQueue(), activationMainQueue = DeferredQueue()
    static var generation: UInt64 = 1
    static var allow = true, supersede = false, front = true
    static var events = [String]()
    static func activationGeneration(for pid: pid_t) -> UInt64 { generation }
    static func isCurrentActivation(_ value: UInt64) -> Bool { value == generation }
    static func shouldContinueFocusRetry(windowID: CGWindowID, targetPID: pid_t, targetWindowOwnerPID: pid_t,
                                         sourcePID: pid_t?, state: SwitcherWindowFocusRetryState,
                                         ignoresForeground: Bool, generation: UInt64) -> Bool {
        suite.expect(ignoresForeground && targetPID == 10 && targetWindowOwnerPID == 11 && sourcePID == 12,
                     "travel ignores intermediate desktops and retains the helper owner")
        return allow
    }
    static func prepareWindowForActivation(windowID: CGWindowID, pid: pid_t, generation: UInt64,
                                           writeGuard: SwitcherActivationWriteGuard) {
        events.append("prepare \(pid)")
        if supersede { self.generation += 1 }
    }
    @discardableResult static func focusWindow(windowID: CGWindowID, pid: pid_t, makeAppFrontmost: Bool,
                                               generation: UInt64? = nil, writeGuard: SwitcherActivationWriteGuard? = nil) -> Bool {
        events.append("focus \(pid)")
        return false
    }
    static func isActivationTargetFrontmost(_ app: App, windowOwnerPID: pid_t) -> Bool { front }
    static func activateAppCooperatively(_ app: App, allWindows: Bool) { events.append("activate \(app.processIdentifier)") }
    static func cancelPendingMinimizeRestore() { events.append("cancel") }
    static func restoreSourceAfterTargetMinimizeIntent(_ observer: Observer, keepPending: Bool, allowSystemPromotion: Bool) {
        if keepPending && allowSystemPromotion { events.append("restore") }
    }
    // ACTIVATE

    static func check() {
        let writes = SwitcherActivationWriteGuard()
        func hop() {
            events = []
            focusAfterSpaceHop(windowID: 7, appPID: 10, windowOwnerPID: 11, sourcePID: 12, state: .init(), writeGuard: writes)
        }
        supersede = true
        hop()
        suite.expect(events == ["prepare 11"] && activationAXQueue.pending.isEmpty, "preparation can supersede a hop")
        supersede = false
        for scenario in ["stale", "background", "retry"] {
            hop()
            suite.expect(events == ["prepare 11", "activate 10"], "host activates before queued helper focus")
            activationAXQueue.drain()
            suite.expect(events.last == "focus 11" && activationMainQueue.pending.count == 1, "AX failure defers recovery")
            if scenario == "stale" { generation += 1 }
            front = scenario != "background"
            activationMainQueue.drain()
            suite.expect(events.count == (scenario == "retry" ? 4 : 3), "main rechecks ownership for \(scenario)")
        }
        hop()
        allow = false
        hop()
        activationAXQueue.drain()
        suite.expect(!writes.isActive && events.isEmpty, "a refused retry stops already queued focus writes")
    }
}

final class Observer {
    typealias NSRunningApplication = App
    let targetPID: pid_t = 10, targetWindowOwnerPID: pid_t = 11, sourcePID: pid_t = 12
    var isActive = true, minimizeIntentObserved = false
    func matchesTargetBundle(_ app: App) -> Bool { app.processIdentifier == 13 }
    func restoreAfterTargetBundleActivation() { WindowActivator.events.append("bundle") }
    // OBSERVE
    func check() {
        func send(_ pid: pid_t) {
            handleAppActivation(Notification(name: .init("activate"), userInfo: [NSWorkspace.applicationUserInfoKey: App(processIdentifier: pid)!]))
        }
        send(12)
        send(11)
        send(13)
        send(-2)
        minimizeIntentObserved = true
        send(-2)
        isActive = false
        send(10)
        suite.expect(WindowActivator.events == ["bundle", "bundle", "cancel", "restore"], "owner, sibling, unrelated and minimize routes")
    }
}

enum AXRead {
    typealias AXUIElement = NSString
    static var trusted = false, count = 0
    static var status = AXError.cannotComplete
    static var reply: CFTypeRef? = "window" as NSString
    static func AXIsProcessTrusted() -> Bool { trusted }
    static func AXUIElementCreateApplication(_ pid: pid_t) -> NSString { "fixture" }
    static func AXUIElementSetMessagingTimeout(_ app: NSString, _ seconds: Float) { suite.expect(seconds == 0.35, "AX timeout") }
    static func AXUIElementGetTypeID() -> CFTypeID { CFStringGetTypeID() }
    static func AXUIElementCopyAttributeValue(_ app: NSString, _ key: CFString, _ value: inout CFTypeRef?) -> AXError {
        count += 1
        value = reply
        return status
    }
    enum AXWindowResolver {
        static func windowID(for value: NSString) -> CGWindowID? { value == "window" ? 7 : nil }
    }
    // READ
    static func check() {
        let skipped = focusedWindowReading(for: 10)
        suite.expect(skipped.outcome == .notReadUntrusted && skipped.axError == nil && count == 0, "untrusted skips AX")
        trusted = true
        let failed = focusedWindowReading(for: 10)
        suite.expect(failed.outcome == .readFailed && failed.axError == status && failed.windowID == nil, "ignore stale failed reply")
        status = .success
        reply = NSNumber(value: 1)
        suite.expect(focusedWindowReading(for: 10).outcome == .noFocusedWindow, "wrong AX object")
        reply = "unknown" as NSString
        suite.expect(focusedWindowReading(for: 10).outcome == .noWindowID, "unresolved element")
        reply = "window" as NSString
        suite.expect(focusedWindowReading(for: 10).windowID == 7 && count == 4, "exactly one read per trusted attempt")
    }
}

struct Batch {
    enum Attribute: Int { case role, size, title, main, missing }
    let values: [Any], result: AXError
    // ERROR
    static func check() {
        var error = AXError.attributeUnsupported, size = CGSize.zero
        let batch = Batch(values: ["role", AXValueCreate(.cgSize, &size)!, AXValueCreate(.axError, &error)!, NSNull()], result: .success)
        suite.expect(batch.error(for: .role) == .success && batch.error(for: .size) == .success &&
                     batch.error(for: .title) == error, "ordinary AX values and embedded errors stay distinct")
        suite.expect(batch.error(for: .main) == .noValue && batch.error(for: .missing) == .noValue &&
                     Batch(values: [], result: .cannotComplete).error(for: .missing) == .cannotComplete, "batch failure precedes absence")
    }
}
