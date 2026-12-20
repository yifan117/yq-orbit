// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation
import Carbon.HIToolbox
import ApplicationServices

let suite = TestSuite()
enum Defaults { static let defaultSnippetSoundName = "" }
final class SessionActivity {
    static let shared = SessionActivity()
    var isActive = true
}
final class NSRunningApplication {
    var processIdentifier: pid_t = 51
    var bundleIdentifier = "com.apple.finder"
    var isActive = true, isTerminated = false
}
extension NSRunningApplication: Equatable {
    static func == (lhs: NSRunningApplication, rhs: NSRunningApplication) -> Bool { lhs === rhs }
}
final class NSWorkspace {
    static let shared = NSWorkspace()
    var frontmostApplication: NSRunningApplication?
}
enum NSApp { static var keyWindow: NSObject? }
final class NSPasteboard {
    enum Kind { case string }
    static let general = NSPasteboard()
    var onRead: () -> Void = {}
    var reads = 0
    func string(forType: Kind) -> String? { reads += 1; onRead(); return "clip" }
    var changeCount: Int { onRead(); return 7 }
}
var trusted = true, secure = false
final class Queue {
    static let main = Queue()
    var immediate = [DispatchWorkItem](), delayed = [DispatchWorkItem]()
    func async(execute: () -> Void) { execute() }
    func async(execute work: DispatchWorkItem) { immediate.append(work) }
    func asyncAfter(deadline: DispatchTime, execute work: DispatchWorkItem) { delayed.append(work) }
}
typealias DispatchQueue = Queue

// Simulate port creation and run-loop ownership without opening a system tap.
final class Port {}
var log: [String] = []
func CFMachPortCreateRunLoopSource(_ allocator: CFAllocator?, _ port: Port, _ order: Int) -> Int { 2 }
func CFRunLoopAddSource(_ loop: Int, _ source: Int, _ mode: CFRunLoopMode) { log.append("add") }
func CFRunLoopRemoveSource(_ loop: Int, _ source: Int, _ mode: CFRunLoopMode) { log.append("remove") }
func CFMachPortInvalidate(_ port: Port) { log.append("invalidate") }
typealias CGEventTapCallBack = (OpaquePointer?, CGEventType, CGEvent, UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
final class CGEventSource {
    var userData: Int64 = 0
    init?(stateID: CGEventSourceStateID) {}
}
final class CGEvent {
    static var refused = false, failRelease = false
    static var onCreate: () -> Void = {}
    static func tapCreate(tap: CGEventTapLocation, place: CGEventTapPlacement, options: CGEventTapOptions,
                          eventsOfInterest: CGEventMask, callback: CGEventTapCallBack,
                          userInfo: UnsafeMutableRawPointer?) -> Port? {
        log.append("create")
        let keysAndClicks: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        suite.expect(eventsOfInterest == keysAndClicks && tap == .cgSessionEventTap &&
                     place == .headInsertEventTap && options == .defaultTap, "key down and both mouse buttons")
        onCreate()
        return refused ? nil : Port()
    }
    static func tapEnable(tap: Port, enable: Bool) { log.append(enable ? "enable" : "disable") }

    var flags: CGEventFlags = .maskShift
    var key: Int64 = 8
    var down = true
    var marker: Int64 = 0
    init() {}
    init?(keyboardEventSource source: CGEventSource, virtualKey: CGKeyCode, keyDown: Bool) {
        if !keyDown && Self.failRelease { return nil }
        marker = source.userData
        key = Int64(virtualKey)
        down = keyDown
    }
    func postToPid(_ pid: pid_t) {
        suite.expect(pid == 51 && marker == 123 && key == 37 && flags == .maskCommand, "targeted layout chord")
        log.append(down ? "down" : "up")
    }
    func copy() -> CGEvent? { CGEvent() }
    func setIntegerValueField(_ field: CGEventField, value: Int64) { key = value }
}

enum MainThreadGate {
    static let mainQueue = Self.self
    static var pending = true
    static func runDeciding(_ work: (() -> Bool, (Bool) -> Bool) -> Void) -> Bool {
        var claimed = false
        work({ pending }) { consume in claimed = pending && consume; return claimed }
        return claimed
    }
}
final class TextSnippetService {
    func IsSecureEventInputEnabled() -> Bool { secure }
    func CFRunLoopRun() { log.append("run") }
    func CFRunLoopGetCurrent() -> Int { 1 }
    enum Thread { static var isMainThread = false }
    let tapLifecycleLock = NSLock()
    var tap: Port?, tapRunLoop: Int?, tapThread: Int?
    var shouldStopTapThread = false, pendingTapRestart = false
    func startOnMain() { log.append("restart") }
    func tapDidStart(_ tap: Port) { log.append("started") }
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? { nil }
    func expansionSoundCue() -> (() -> Void)? { { log.append("cue") } }

    // SNIPPETS
    static func postExpansion(deleteCount: Int, typedTrigger: String, text: String,
                              trailingKeyCode: CGKeyCode?, trailingFlags: CGEventFlags, trailingText: String,
                              failureKeyCode: CGKeyCode?, failureFlags: CGEventFlags,
                              destination: () -> (valid: Bool, pid: pid_t?), pending: () -> Bool,
                              commit: () -> Bool, didExpand: (() -> Void)?) -> Bool {
        let target = destination()
        guard target.valid, pending(), commit() else { return false }
        suite.expect(deleteCount == 2 && typedTrigger == "Hi" && trailingKeyCode == 48 &&
                     trailingFlags == .maskShift && trailingText == "\t" && failureKeyCode == 48 &&
                     failureFlags.isEmpty, "trigger and replay fields forwarded intact")
        log.append("\(target.pid ?? 0):\(text)")
        didExpand?()
        return true
    }

    func check() {
        pendingTapRestart = true
        shouldStopTapThread = true
        runEventTap()
        suite.expect(log == ["restart"] && tapRunLoop == nil, "stop before creation")
        log = []
        CGEvent.refused = true
        pendingTapRestart = true
        runEventTap()
        suite.expect(log == ["create"] && tapRunLoop == nil && !pendingTapRestart, "no retry on denial")
        CGEvent.refused = false
        for stop in [false, true] {
            log = []
            CGEvent.onCreate = { self.shouldStopTapThread = stop }
            pendingTapRestart = true
            runEventTap()
            let expected = ["create", "add", "enable", "started"] + (stop ? [] : ["run"])
                + ["disable", "remove", "invalidate", "restart"]
            suite.expect(log == expected && tap == nil && tapRunLoop == nil, "retire before restart")
        }
        CGEvent.onCreate = {}
        func send(_ text: String = "{{clipboard}}") -> Bool {
            log = []
            return expand(TextSnippet(replacement: text), deleteCount: 2, typedTrigger: "Hi",
                          trailingKeyCode: 48, trailingFlags: .maskShift, trailingText: "\t", failureKeyCode: 48)
        }
        tap = Port()
        let board = NSPasteboard.general
        let workspace = NSWorkspace.shared
        suite.expect(!send() && board.reads == 0, "no destination skips promised data")
        workspace.frontmostApplication = NSRunningApplication()
        suite.expect(send("plain") && log == ["51:plain", "cue"] && board.reads == 0, "no speculative read")
        board.onRead = { workspace.frontmostApplication = NSRunningApplication() }
        suite.expect(!send() && log.isEmpty, "a new app with the same PID cannot inherit a trigger")
        NSApp.keyWindow = NSObject()
        Thread.isMainThread = true
        suite.expect(send() && log == ["0:clip", "cue"], "a key panel ignores the app behind it")
        board.onRead = { NSApp.keyWindow = nil }
        suite.expect(!send() && log.isEmpty, "losing the panel cancels deletion")
        Thread.isMainThread = false
        board.onRead = { MainThreadGate.pending = false }
        suite.expect(!send() && log.isEmpty, "expired clipboard read leaves the key unclaimed")
        MainThreadGate.pending = true
        board.onRead = { self.tap = Port() }
        suite.expect(!send() && log.isEmpty, "replaced tap cannot expand stale input")
        board.onRead = { secure = true }
        suite.expect(!send() && log.isEmpty, "secure input blocks delivery")
        secure = false
        board.onRead = {}
    }
}

// ROLES
final class Rename {
    func AXIsProcessTrusted() -> Bool { trusted }
    static let finderBundleID = "com.apple.finder"
    let lifecycleLock = NSLock(), routeLock = NSLock()
    struct Shortcut { func matches(event: CGEvent) -> Bool { event.key == 8 && event.flags == .maskShift } }
    let routeShortcut = Shortcut()
    var tap: Port? = Port()
    var shouldStopTapThread = false
    var role: String? = "AXRow"
    func focusedRole(for pid: pid_t) -> String? { log.append("focus"); return role }
    func syncWithPreferences() { log.append("sync") }
    // RENAME
    func check() {
        log = []
        let event = CGEvent()
        func unchanged(_ type: CGEventType = .keyDown) -> Bool {
            route(type: type, event: event)?.takeUnretainedValue() === event
        }
        event.key = 9
        suite.expect(unchanged() && log.isEmpty, "wrong key avoids focus lookup")
        event.key = 8
        suite.expect(unchanged(.keyUp) && log.isEmpty, "key up passes through")
        for value in [nil, "AXTextField", "AXSecureTextField"] {
            role = value
            suite.expect(unchanged(), "leave editable or unknown focus alone")
        }
        role = "AXRow"
        let renamed = route(type: .keyDown, event: event)?.takeRetainedValue()
        suite.expect(renamed?.key == Int64(kVK_Return) && renamed?.flags == [] &&
                     event.key == 8 && event.flags == .maskShift, "only the copy becomes bare Return")
        log = []
        shouldStopTapThread = true
        suite.expect(unchanged(.tapDisabledByTimeout) && log.isEmpty, "do not rearm while stopping")
        shouldStopTapThread = false
        trusted = false
        suite.expect(unchanged(.tapDisabledByUserInput) && log == ["sync"], "permission loss resyncs")
        trusted = true
        SessionActivity.shared.isActive = false
        suite.expect(unchanged(.tapDisabledByTimeout) && log == ["sync", "sync"], "inactive session resyncs")
        SessionActivity.shared.isActive = true
        suite.expect(unchanged(.tapDisabledByTimeout) && log.last == "enable", "authorised tap recovers")
    }
}
enum FinderPasteImageSupport {
    final class PasteDelivery {
        var isPending = true, watching = false
        func watchLayout() { watching = true }
        func accepts(changeCount: Int) -> Bool { isPending && watching && changeCount == 7 }
    }
}
enum FinderCutPasteKeySupport {
    case paste
    static var code: Int64 = 37
    static func keyCode(for action: Self) -> Int64 { code }
}
enum SessionActivitySupport { static func isOnConsole(_ session: [String: Any]) -> Bool { true } }
enum KeepAwakeAutomationSupport {
    static var locked = false
    static func isScreenLocked(sessionDictionary: [String: Any]) -> Bool { locked }
}
final class GeneralPasteboardAccess {
    static let shared = GeneralPasteboardAccess()
    var job: (() -> Void)?
    func async(_ work: @escaping () -> Void) { job = work }
}
final class Paste {
    func CGSessionCopyCurrentDictionary() -> Any? { [String: Any]() }
    static let syntheticPasteMarker: Int64 = 123
    var pasteImageAsFileEnabled = true, shouldStopTapThread = false
    var fallbackGeneration = 1
    var tap: Port? = Port()
    let tapLifecycleLock = NSLock()
    func finishImagePaste() { log.append("finish") }
    // PASTE
    func check() {
        let finder = NSRunningApplication()
        NSWorkspace.shared.frontmostApplication = finder
        let lane = GeneralPasteboardAccess.shared
        func deliver(_ beforeDelivery: () -> Void = {}) {
            log = []
            lane.job = nil
            postNormalPaste(NormalPaste(finder: finder, delivery: .init(), generation: fallbackGeneration))
            beforeDelivery()
            lane.job?()
            lane.job = nil
        }
        deliver()
        suite.expect(log == ["finish", "down", "up"], "pair sent in order")
        CGEvent.failRelease = true
        deliver()
        suite.expect(log == ["finish"], "failed key-up construction suppresses both edges")
        CGEvent.failRelease = false
        deliver { FinderCutPasteKeySupport.code += 1 }
        suite.expect(log == ["finish"], "layout changed while queued")
        FinderCutPasteKeySupport.code = 37
        deliver { KeepAwakeAutomationSupport.locked = true }
        suite.expect(log == ["finish"], "locked session blocks paste")
        KeepAwakeAutomationSupport.locked = false
        NSPasteboard.general.onRead = { self.fallbackGeneration += 1 }
        deliver()
        suite.expect(log == ["finish"], "generation changes during the final read cancel delivery")
        NSPasteboard.general.onRead = {}
    }
}

enum Layout {
    static var text = ""
    static var state: UInt32 = 0
    static func LMGetKbdType() -> UInt8 { 0 }
    static func UCKeyTranslate(_ layout: UnsafePointer<UCKeyboardLayout>, _ code: UInt16, _ action: UInt16,
                               _ mask: UInt32, _ type: UInt32, _ options: OptionBits, _ dead: inout UInt32,
                               _ capacity: Int, _ count: inout Int, _ buffer: UnsafeMutablePointer<UniChar>) -> OSStatus {
        state = mask
        count = text.utf16.count
        guard count <= capacity else { return OSStatus(paramErr) }
        for (i, value) in text.utf16.enumerated() { buffer[i] = value }
        return noErr
    }
    // LABEL
    static func check() {
        let data = Data(count: MemoryLayout<UCKeyboardLayout>.stride)
        for bits in 0..<8 {
            for (input, expected) in [(" a ", "A"), ("ß", "SS"), ("e\u{301}", "É"), ("😀", "😀"),
                                      ("", nil), ("ab", nil), ("\u{1}", nil), ("longer", nil)] {
                text = input
                let label = derivedLayoutKeyLabel(for: 9, layoutData: data, usesCommand: bits & 1 != 0,
                                                   usesShift: bits & 2 != 0, capsLockOn: bits & 4 != 0)
                suite.expect(label == expected && state == UInt32(bits), "Carbon mask and cap for \(input.debugDescription)")
            }
        }
    }
}
final class Reapply {
    // SCHEDULE
    var reapplySchedule = MappingReapplySchedule()
    var reapplyWork: DispatchWorkItem?
    var tap: Port? = Port()
    let lifecycleLock = NSLock()
    var mappingGeneration: UInt = 0
    var shouldStopTapThread = false
    var applied: [UInt] = []
    func confirmMapping(for port: Port, generation: UInt, publishingRunState: Bool) {
        suite.expect(port === tap && !publishingRunState, "confirm current tap without publishing")
        applied.append(generation)
    }
    // STEP
    func check() {
        let queue = Queue.main
        scheduleMappingReapplyStep(for: reapplySchedule.restart(delays: [0.25]))
        scheduleMappingReapplyStep(for: reapplySchedule.restart(delays: [0, 1, 2]))
        let current = reapplyWork
        queue.delayed.removeFirst().perform()
        suite.expect(applied.isEmpty && current === reapplyWork, "stale token cannot clear replacement")
        mappingGeneration = 8
        queue.immediate.removeFirst().perform()
        suite.expect(applied == [8] && queue.delayed.count == 1, "current generation read on execution")
        shouldStopTapThread = true
        queue.delayed.removeFirst().perform()
        suite.expect(applied == [8] && queue.delayed.isEmpty && reapplyWork == nil, "stop ends the chain")
        shouldStopTapThread = false
        let last = reapplySchedule.restart(delays: [0.5])
        scheduleMappingReapplyStep(for: last)
        queue.delayed.removeFirst().perform()
        suite.expect(applied == [8, 8] && reapplyWork == nil && !reapplySchedule.isCurrent(last),
                     "a completed sequence retires its token and work item")
    }
}

OrbitTypingRegressionTests.run(suite)
TextSnippetService().check()
Rename().check()
Paste().check()
Layout.check()
let reapply = Reapply()
reapply.check()
suite.finish()
