// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

private typealias AXUIElement = NSObject
enum DefaultsKey {
    static let windowLayoutMarginPercent = "margin"
    static let windowEdgeSnapRestoreOnDrag = "restore"
}
enum UserDefaults {
    static var standard: Self.Type { Self.self }
    static func bool(forKey key: String) -> Bool { false }
    static func object(forKey key: String) -> Any? { nil }
}
enum WindowLayoutGaps {
    static let windowGap: CGFloat = 0
    static let screenGap: CGFloat = 0
}

private struct EnhancedUserInterfaceSuspension {
    static func suspend(forAppOf window: AXUIElement) -> Self { Self() }
    func resume() {}
}

private final class Host {
    let display = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let start = WindowLayoutFrame(origin: CGPoint(x: 240, y: 180), size: CGSize(width: 420, height: 300))
    let key = WindowLayoutWindowKey(processID: 8, processLaunchTime: 2, windowID: 9,
                                    application: NSObject(), element: NSObject())
    let frameTolerance = WindowLayoutGeometry.frameTolerance
    let anchorTolerance: CGFloat = 36
    var frameHistory = WindowLayoutHistory()
    var lastActions = [WindowLayoutWindowKey: WindowLayoutAction]()
    var restoreFrames = [WindowLayoutWindowKey: WindowLayoutFrame]()
    var settledFrames = [WindowLayoutWindowKey: WindowLayoutSettledFrame]()
    var assistiveModeSuspensions = [CGWindowID: EnhancedUserInterfaceSuspension]()
    var resultGeneration = 0
    var lastResult: WindowLayoutResult?
    var queued: (SettleContext, Int)?
    var acceptsWrites = false
    var writes = ""
    lazy var observed = start

    func scheduleSettle(_ context: SettleContext, attempt: Int) { queued = (context, attempt) }
    func cancelSettle(for id: CGWindowID) { queued = nil }
    func scheduleSettledFrameRefresh(for window: AXUIElement, windowKey: WindowLayoutWindowKey,
                                     targetRect: NSRect, action: WindowLayoutAction) {}
    func bestScreen(for frame: WindowLayoutFrame) -> Host? { self }
    var visibleFrame: CGRect { display }
    func appKitFrame(fromAX frame: WindowLayoutFrame) -> CGRect { CGRect(origin: frame.origin, size: frame.size) }
    func axFrame(fromAppKit rect: CGRect) -> WindowLayoutFrame {
        WindowLayoutFrame(origin: rect.origin, size: rect.size)
    }
    func frame(of window: AXUIElement) -> WindowLayoutFrame? { observed }
    func setSize(_ size: CGSize, on window: AXUIElement) -> Bool {
        writes += "S"
        if acceptsWrites { observed.size = size }
        return acceptsWrites
    }
    func setPosition(_ point: CGPoint, on window: AXUIElement) -> Bool {
        writes += "P"
        if acceptsWrites { observed.origin = point }
        return acceptsWrites
    }

    // Insert production methods here.

    func place() {
        let target = WindowLayoutTarget(window: NSObject(), key: key, frame: observed)
        _ = applyPlacement(.leftHalf, to: target, visibleFrame: display, sideRepeatCyclesThirds: true)
    }

    func tick() {
        guard let (job, attempt) = queued else { return }
        queued = nil
        continueSettle(job, attempt: attempt)
    }
}

let suite = TestSuite()
private let immediate = Host()
immediate.acceptsWrites = true
immediate.place()
suite.expect(immediate.writes == "PSPSP" && immediate.queued == nil, "Alignment brackets both size requests")
suite.expect(immediate.restoreFrames[immediate.key] == immediate.start, "First snap keeps the original frame")
immediate.place()
suite.expect(immediate.lastActions[immediate.key] == .leftTwoThirds
             && immediate.restoreFrames[immediate.key] == immediate.start, "A repeated side preserves the first undo point")

private let late = Host()
late.place()
suite.expect(late.queued?.1 == 0 && late.assistiveModeSuspensions.count == 1, "An unsettled write remains suspended")
late.observed = immediate.settledFrames[immediate.key]!.actual
late.acceptsWrites = true
late.tick()
suite.expect(late.queued == nil && late.assistiveModeSuspensions.isEmpty
             && late.settledFrames[late.key]?.actual == late.observed, "A successful retry settles and resumes")

for newer in [false, true] {
    let denied = Host()
    denied.place()
    denied.tick()
    suite.expect(denied.queued?.1 == 1, "First refusal schedules one more observation")
    if newer { denied.resultGeneration += 1 }
    denied.tick()
    suite.expect(denied.queued == nil && denied.frameHistory.isEmpty && denied.restoreFrames.isEmpty
                 && denied.settledFrames.isEmpty && denied.lastActions.isEmpty && denied.assistiveModeSuspensions.isEmpty,
                 "A final refusal rolls back the entire placement")
    suite.expect(denied.lastResult == (newer ? .success(restored: false) : .failure(.failed)),
                 "A stale failure cannot replace feedback for a newer action")
}
suite.finish()
