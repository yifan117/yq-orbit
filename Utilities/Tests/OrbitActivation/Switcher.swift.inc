// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

struct SwitcherItem {
    let windowID: CGWindowID?
    var previewWindowID: CGWindowID? { windowID }
    var id: String { String(windowID ?? 0) }
}
enum DefaultsKey {
    static let switcherPreviewExcludedApps = "switcher", windowPreviewExcludedApps = "dock"
}
enum PreviewSizing { static let switcherScale = 2, scale = 3 }
final class Capture {
    var cancelled = false
    func cancel() { cancelled = true }
}
final class WindowPreviewProvider {
    static let shared = WindowPreviewProvider()
    var onStart: () -> Void = {}
    var last: Capture?
    var deliver: ((CGWindowID, CGImage) -> Void)?
    func refreshPreviews(for items: [SwitcherItem], maxPixelSize: Int, excludedAppsKey: String,
                         onUpdate: @escaping (CGWindowID, CGImage) -> Void) -> Capture? {
        suite.expect((maxPixelSize, excludedAppsKey) == (self === Self.shared ? (1280, "switcher") : (1260, "dock")), "preview sizing and exclusions")
        deliver = onUpdate
        last = Capture()
        onStart()
        return last
    }

    final class Lane {
        var waits = [Bool]()
        func capture(waitingForOtherCaptures: Bool, _ work: @escaping () -> CGImage?) async -> CGImage? {
            waits.append(waitingForOtherCaptures)
            return work()
        }
    }
    static let windowServerCaptures = Lane()
    static var windowServerConnection: UInt32 = 0
    static let windowServerCaptureOptions: UInt32 = 5
    static var results: [Any] = []
    static var windowServerCapture: ((UInt32, UnsafeMutablePointer<UInt32>, UInt32, UInt32) -> Unmanaged<CFArray>?)? = {
        connection, id, count, options in
        suite.expect(connection == 1 && id.pointee == 7 && count == 1 && options == 5, "single window request")
        return .passRetained(results as CFArray)
    }
    // CAPTURE
    static func image(_ width: Int, _ height: Int) -> CGImage {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.makeImage()!
    }
    @MainActor static func check() async {
        let valid = image(2, 2)
        func read() async -> CGImage? { await captureViaWindowServer(7, waitingForOtherCaptures: false) }
        suite.expect(await read() == nil, "no capture without connection")
        windowServerConnection = 1
        for invalid: [Any] in [[], ["wrong", valid], [image(1, 2)], [image(2, 1)]] {
            results = invalid
            suite.expect(await read() == nil, "only a usable first image qualifies")
        }
        results = [valid]
        suite.expect(await read() === valid, "both dimensions may be two")
        suite.expect(windowServerCaptures.waits == Array(repeating: false, count: 5),
                     "warming never waits and a missing connection never claims a turn")
    }
}

final class Panel {
    var windows = [SwitcherItem(windowID: 7)]
    var previews = [CGWindowID: CGImage]()
    var previewCaptureTask: Capture?
    var invalidated = false
    let previewProvider = WindowPreviewProvider()
    func canUseTarget() -> Bool { !invalidated }
    // PANEL
    func check() {
        refreshMissingPreviews(for: windows, windowIDsChanged: false, missingPreview: false)
        suite.expect(previewCaptureTask == nil, "complete thumbnails stay put")
        refreshMissingPreviews(for: windows, windowIDsChanged: false, missingPreview: true)
        let first = previewCaptureTask
        let image = WindowPreviewProvider.image(2, 2)
        previewProvider.deliver?(8, image)
        previewProvider.deliver?(7, image)
        suite.expect(previews.count == 1 && previews[7] === image, "only current Dock windows get updates")
        previewProvider.onStart = { [weak self] in self?.invalidated = true }
        refreshMissingPreviews(for: windows, windowIDsChanged: true, missingPreview: false)
        suite.expect(first?.cancelled == true && previewProvider.last?.cancelled == true && previewCaptureTask !== previewProvider.last,
                     "inline invalidation cancels the replacement before publication")
    }
}

final class AppSwitcher {
    enum DispatchQueue { static let main = DeferredQueue() }
    final class Port {}
    static var trace = [String]()
    static var onCreate: () -> Bool = { true }
    final class CGEvent {
        typealias Callback = (OpaquePointer?, CGEventType, CGEvent, UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>?
        static func tapCreate(tap: CGEventTapLocation, place: CGEventTapPlacement, options: CGEventTapOptions,
                              eventsOfInterest: CGEventMask, callback: Callback, userInfo: UnsafeMutableRawPointer?) -> Port? {
            trace.append("create")
            let expected: Set<CGEventType> = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown,
                                              .otherMouseDown, .otherMouseUp, .scrollWheel]
            suite.expect(expected.count == eventsOfInterest.nonzeroBitCount &&
                         expected.allSatisfy { eventsOfInterest & (1 << $0.rawValue) != 0 }, "exact switcher event mask")
            return onCreate() ? Port() : nil
        }
        static func tapEnable(tap: Port, enable: Bool) { trace.append(enable ? "on" : "off") }
    }
    func route(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? { nil }
    func CFRunLoopGetCurrent() -> Int { 1 }
    func CFMachPortCreateRunLoopSource(_ allocator: CFAllocator?, _ tap: Port, _ order: Int) -> Int { 2 }
    func CFRunLoopAddSource(_ loop: Int, _ source: Int, _ mode: CFRunLoopMode) { Self.trace.append("add") }
    func CFRunLoopRemoveSource(_ loop: Int, _ source: Int, _ mode: CFRunLoopMode) { Self.trace.append("remove") }
    func CFMachPortInvalidate(_ tap: Port) { Self.trace.append("invalidate") }
    func CFRunLoopRun() { Self.trace.append("run") }
    func applyNativeHotkeySuppressionIfTapLive() {}
    func restoreNativeHotkeys() { Self.trace.append("restore") }
    func installTap() { Self.trace.append("restart") }
    let routeLock = NSLock(), lifecycleLock = NSLock()
    var tap: Port?, tapThread: Int? = 1, tapRunLoop: Int?, runLoopSource: Int?
    var shouldStopTapThread = false, pendingStartAfterStop = false, routeTapRecoveryPending = true
    var routeCanStartSession = true, tapIsWanted = true, tapLifecycleGeneration: UInt = 0

    struct Permissions { static let shared = Permissions(); let accessibility = true }
    struct Removal { func removes(_ item: SwitcherItem) -> Bool { true } }
    struct Origin { var removals = [Removal]() }
    struct Target { let isCurrent: Bool }
    var sessionOrigin: Origin? = Origin()
    var sessionCloseTargets = ["7": Target(isCurrent: true)]
    var selectedIndex = 0, selectedItemID = "7"
    var windows = [SwitcherItem(windowID: 7)], sessionItems = [SwitcherItem(windowID: 7)]
    var closingItemIDs = [String](), commitPendingForClose = true
    var sessionStartGeneration: UInt64 = 1
    var routeSessionActive = true, routeHasInteractiveSession = true, capturesPreviews = true
    var sessionActive: Bool { routeSessionActive }
    var previewCaptureTask: Capture?
    func commitSession() { Self.trace.append("commit") }
    func cancelSession() { Self.trace.append("cancel") }
    func enqueuePreviewUpdate(windowID: CGWindowID, image: CGImage) { Self.trace.append("image") }
    // SWITCHER

    static func check() {
        let service = AppSwitcher()
        service.runEventTap()
        DispatchQueue.main.drain()
        suite.expect(trace == ["create", "add", "on", "run", "off", "remove", "invalidate"] &&
                     service.tap == nil && service.tapThread == nil && service.tapRunLoop == nil && service.runLoopSource == nil,
                     "normal stop tears down attachment before releasing ownership")
        trace = []
        onCreate = { service.shouldStopTapThread = true; return true }
        service.runEventTap()
        suite.expect(!trace.contains("run") && trace.suffix(2) == ["remove", "invalidate"], "concurrent stop skips run and detaches")
        trace = []
        onCreate = { false }
        for stale in [true, false] {
            service.pendingStartAfterStop = true
            service.runEventTap()
            if stale { service.tapLifecycleGeneration += 1 }
            DispatchQueue.main.drain()
        }
        suite.expect(trace == ["create", "create", "restore", "restart"], "only current failures restore and restart, in order")

        trace = []
        service.routeTapRecoveryPending = true
        service.resumePendingCommitAfterClose()
        suite.expect(trace.isEmpty && service.commitPendingForClose, "tap recovery defers the close commit")
        service.routeTapRecoveryPending = false
        service.sessionOrigin?.removals.append(Removal())
        service.resumePendingCommitAfterClose()
        service.selectedIndex = -1
        service.resumePendingCommitAfterClose()
        suite.expect(trace == ["cancel", "commit"] && !service.commitPendingForClose, "removed selection cancels and empty selection delegates")

        trace = []
        service.refreshSessionPreviews(for: service.windows, generation: 1)
        let provider = WindowPreviewProvider.shared
        let image = WindowPreviewProvider.image(2, 2)
        provider.deliver?(7, image)
        service.sessionItems = []
        provider.deliver?(7, image)
        service.sessionItems = service.windows
        service.sessionStartGeneration += 1
        provider.deliver?(7, image)
        suite.expect(trace == ["image"], "current generation and membership are both required at delivery")
    }
}
