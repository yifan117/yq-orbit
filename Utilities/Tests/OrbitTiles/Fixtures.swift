// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

enum DefaultsKey { static let shelfDockPlacement = "placement" }
enum NotchSupport { static func isEnabled(in defaults: UserDefaults) -> Bool { false } }

// Keep delivery synchronous on the posting thread, then drain the actual
// serial queue behind the notification work. No app notifications are used.
final class Watch {
    enum NSWorkspace {
        static let shared = State()
        struct State { let notificationCenter = NotificationCenter() }
        static let activeSpaceDidChangeNotification = Notification.Name("test.space")
    }
    enum NSApplication { static let didBecomeActiveNotification = Notification.Name("test.active") }
    let queue = DispatchQueue(label: "test.watch")
    var watchTokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    var generation: UInt64 = 3
    var deliveries: [UInt64] = []
    func currentRequest() -> UInt64 { generation }
    func letGoIfRearrangingReturnedOnQueue(generation: UInt64) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        deliveries.append(generation)
        return false
    }
    func check(_ suite: TestSuite) {
        func space() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }
        func active() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil) }
        queue.sync {
            watch(true)
            watch(true)
            space()
            generation += 1
            active()
        }
        queue.sync {
            suite.expect(deliveries == [3, 4], "one delivery per event using the generation at receipt")
            space()
            watch(false)
            watch(false)
            active()
        }
        queue.sync {
            suite.expect(deliveries == [3, 4] && watchTokens.isEmpty, "disable invalidates queued work")
            watch(true)
            active()
            space()
        }
        queue.sync {
            suite.expect(deliveries == [3, 4, 4, 4], "restart removes both old registrations")
            watch(false)
        }
    }
}

final class Layout {
    typealias WindowLayoutWindowKey = Int
    struct History {
        var ids: Set<Int> = []
        var isEmpty: Bool { ids.isEmpty }
        mutating func removeStaleWindows(keeping keys: Set<Int>) { ids.formIntersection(keys) }
    }
    var frameHistory = History()
    var lastActions = [Int: Int](), settledFrames = [Int: String](), restoreFrames = [Int: Double]()
    var snapshot: Set<Int>?
    var reads = 0
    func activeWindows() -> Set<Int>? { reads += 1; return snapshot }

    final class DispatchQueue {
        static let main = DispatchQueue()
        var pending: (() -> Void)?
        func async(_ block: @escaping () -> Void) { pending = block }
    }
    final class CGEvent {
        static var enabled: [Int] = []
        static func tapEnable(tap: Int, enable: Bool) { if enable { enabled.append(tap) } }
    }
    enum SessionActivity { static let shared = State(); struct State { let isActive = true } }
    var trusted = true
    func AXIsProcessTrusted() -> Bool { trusted }
    var pointerTap: Int? = 7
    var pointerTapDemand: WindowLayoutPointerDemand = [.edgeSnap, .gesture]
    var events: [String] = []
    var endGesture = false
    func syncWithPreferences() { events.append("sync") }
    func observeEdgeSnapEvent(type: CGEventType, event: CGEvent) {
        events.append("edge")
        if endGesture { pointerTapDemand.remove(.gesture) }
    }
    func handleGestureEvent(proxy: CGEventTapProxy?, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        events.append("gesture")
        return nil
    }
    func check(_ suite: TestSuite) {
        pruneWindowState(keeping: 1)
        suite.expect(reads == 0, "no snapshot for a fresh session")
        restoreFrames = [1: 1, 2: 2, 3: 3]
        pruneWindowState(keeping: 1)
        suite.expect(reads == 1 && restoreFrames.count == 3, "snapshot failure preserves restore-only state")
        frameHistory.ids = [1, 2, 3]
        lastActions = [1: 1, 3: 3]
        settledFrames = [2: "live", 3: "gone"]
        snapshot = [2]
        pruneWindowState(keeping: 1)
        suite.expect(reads == 2 && frameHistory.ids == [1, 2] && lastActions == [1: 1]
                     && settledFrames == [2: "live"] && restoreFrames == [1: 1, 2: 2],
                     "prune all caches against one snapshot plus the current target")

        let event = CGEvent()
        func passed(_ type: CGEventType) -> Bool {
            events = []
            return handlePointerTapEvent(proxy: nil, type: type, event: event)?.takeUnretainedValue() === event
        }
        suite.expect(!passed(.leftMouseDown) && events == ["edge", "gesture"], "edge precedes capture")
        suite.expect(passed(.flagsChanged) && events == ["edge"], "flags reach only edge handling")
        suite.expect(!passed(.rightMouseUp) && events == ["gesture"], "right release bypasses edge handling")
        suite.expect(!passed(.tapDisabledByTimeout) && CGEvent.enabled == [7] && events == ["edge", "gesture"],
                     "trusted timeout restores tap and reaches both handlers")
        trusted = false
        endGesture = true
        suite.expect(passed(.tapDisabledByUserInput) && CGEvent.enabled == [7] && events == ["edge"],
                     "honour changed demand and defer recovery when untrusted")
        DispatchQueue.main.pending?()
        suite.expect(events == ["edge", "sync"], "reconcile asynchronously after interruption")
    }
}

final class Tile {
    struct NSEvent {
        var clickCount: Int
        var modifierFlags: AppKit.NSEvent.ModifierFlags = []
    }
    struct ShelfActionOrigin {
        let generation: Int
        init?(_ tile: Tile) { generation = tile.generation }
        func sharesPresentation(with other: Self) -> Bool { generation == other.generation }
    }
    struct Item {
        var id = 5, isBatch = false, holdsFile = true
        var fileCandidate: Int? = 11
    }
    final class NSWorkspace: NSObject {
        static let shared = NSWorkspace()
        typealias OpenConfiguration = AppKit.NSWorkspace.OpenConfiguration
        var opened: NSURL?
        @objc func openURL(_ url: NSURL, configuration: OpenConfiguration,
                           completionHandler: ((NSRunningApplication?, Error?) -> Void)?) { opened = url }
    }
    final class ShelfService {
        static let shared = ShelfService()
        var firstFileClick: (file: Int, origin: ShelfActionOrigin)?
        let reference = NSURL(string: "file:///fixture")!
        var events: [String] = []
        func resolveFileForOpening(_ file: Int, from: ShelfActionOrigin, completion: (NSURL) -> Void) {
            events.append("open")
            completion(reference)
        }
        func toggleSelection(_ id: Int) { events.append(firstFileClick == nil ? "toggle" : "remember") }
        func extendSelection(to id: Int) { events.append("extend") }
        func toggleBatchExpansion(_ id: Int) { events.append("expand") }
    }
    var item = Item(), generation = 1
    var handlingControlClick = false, didDrag = false
    var mouseDownModifiers: AppKit.NSEvent.ModifierFlags = []
    var cancellations = 0
    func cancelDragPreparation() { cancellations += 1 }
    func check(_ suite: TestSuite) {
        let shelf = ShelfService.shared
        let single = NSEvent(clickCount: 1), double = NSEvent(clickCount: 2)
        handlingControlClick = true
        mouseUp(with: single)
        suite.expect(!handlingControlClick && cancellations == 0, "control release bypasses click handling")
        mouseUp(with: single)
        Tile().mouseUp(with: double)
        suite.expect(shelf.events == ["remember", "open"] && NSWorkspace.shared.opened === shelf.reference
                     && shelf.firstFileClick == nil, "a rebuilt tile opens the verified NSURL once")
        shelf.events = []
        mouseUp(with: single)
        generation += 1
        mouseUp(with: double)
        mouseUp(with: single)
        item.fileCandidate = 12
        mouseUp(with: double)
        mouseUp(with: single)
        didDrag = true
        mouseUp(with: double)
        suite.expect(shelf.events == ["remember", "remember", "remember"] && shelf.firstFileClick == nil,
                     "new generation, changed file and drag each consume the first click")
        didDrag = false
        shelf.events = []
        mouseDownModifiers = .command
        mouseUp(with: single)
        mouseUp(with: NSEvent(clickCount: 1, modifierFlags: .shift))
        item.isBatch = true
        mouseUp(with: double)
        suite.expect(shelf.events == ["toggle", "extend", "expand"], "combine press and release modifiers")
    }
}

@MainActor final class Picker {
    enum WindowEdgeSnapZone {
        case side, top
        var isVerticalEdge: Bool { self == .side }
    }
    struct Action { func title(_ text: String) -> String { text } }
    var layout: Picker { self }
    func actions(for zone: WindowEdgeSnapZone) -> [Action] { zone == .side ? [Action(), Action()] : [Action()] }
    let disabledZones: Set<WindowEdgeSnapZone> = [.side]
    let compact = true, text = "title", partSpacing: CGFloat = 2
    func zoneName(_ zone: WindowEdgeSnapZone) -> String { zone == .side ? "Left" : "Top" }
    var labels = [String](), indices = [Int]()
    func menu(for zone: WindowEdgeSnapZone, part: Int) { indices.append(part) }

    // Evaluate each button and invoke its menu without displaying a panel.
    func ForEach<V: View>(_ parts: Range<Int>, id: KeyPath<Int, Int>, @ViewBuilder content: (Int) -> V) -> EmptyView {
        for part in parts { _ = content(part) }
        return EmptyView()
    }
    func WindowEdgeSnapAreaButton(action: Action, isOn: Bool, place: String, title: String,
                                  compact: Bool, menu: () -> Void) -> EmptyView {
        labels.append(isOn ? place : "off \(place)")
        menu()
        return EmptyView()
    }
    func check(_ suite: TestSuite) {
        _ = zoneCell(.side)
        _ = zoneCell(.top)
        suite.expect(labels == ["off Left 1/2", "off Left 2/2", "Top"] && indices == [0, 1, 0],
                     "disabled split areas stay addressable by menu index and single areas omit numbering")
    }
}

let suite = TestSuite()
OrbitTilesRegressionTests.run(suite)
Watch().check(suite)
let layout = Layout()
layout.check(suite)
Tile().check(suite)
MainActor.assumeIsolated { Picker().check(suite) }
suite.finish()
