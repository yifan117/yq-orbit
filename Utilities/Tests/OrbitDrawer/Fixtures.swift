// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Isolate Carbon, Finder, preferences and event delivery.

import Foundation

enum DefaultsKey {
    static let shelfDockPlacement = "placement", shelfShortcut = "shortcut"
    static let shelfShakeToOpen = "shake", shelfShiftToOpen = "shift"
    static let shelfDropZoneEnabled = "dock", shelfEdgeDragEnabled = "edge"
}
enum NotchSupport {
    static func isEnabled(in defaults: UserDefaults) -> Bool { false }
    static var routed = false
    static func routesShelf() -> Bool { routed }
}
final class NotchService {
    static let shared = NotchService()
    var changes: [Bool] = []
    func fileDragChanged(_ value: Bool) { changes.append(value) }
}
struct GlobalShortcut: Equatable {
    let carbonKeyCode: UInt32
    let carbonModifiers: UInt32 = 3
    static let shelfDefault = GlobalShortcut(carbonKeyCode: 12)
    static var current = shelfDefault
    static func saved(for key: String, fallback: Self) -> Self { current }
}
enum SystemShortcutTakeover {
    static var claims: [GlobalShortcut] = []
    static func claim(_ key: String, shortcut: GlobalShortcut) { claims.append(shortcut) }
    static func release(_ key: String) { claims.removeLast() }
}

typealias EventRef = EventHotKeyID
typealias EventHandlerUPP = (Int?, EventRef?, UnsafeMutableRawPointer?) -> OSStatus
typealias EventHandlerRef = Int
typealias EventHotKeyRef = Int
typealias EventParamName = UInt32
typealias EventParamType = UInt32
let kEventClassKeyboard = 1, kEventHotKeyPressed = 2, kEventParamDirectObject = 3, typeEventHotKeyID = 4
let noErr: OSStatus = 0, eventNotHandledErr: OSStatus = -1
struct EventHotKeyID: Equatable { var signature: UInt32 = 0, id: UInt32 = 0 }
struct EventTypeSpec { let eventClass: OSType, eventKind: UInt32 }
enum CarbonFixture {
    static var presses: [EventHandlerUPP] = []
    static var context: UnsafeMutableRawPointer?
    static var attempts: [EventHotKeyID] = []
    static var refuse = false
}
func GetEventDispatcherTarget() -> Int { 1 }
func InstallEventHandler(_ target: Int, _ callback: @escaping EventHandlerUPP, _ count: Int,
                         _ spec: inout EventTypeSpec, _ data: UnsafeMutableRawPointer?, _ ref: inout Int?) {
    CarbonFixture.context = data
    CarbonFixture.presses.append(callback)
    ref = 1
}
@discardableResult
func GetEventParameter(_ event: EventRef, _ name: EventParamName, _ type: EventParamType,
                       _ actual: Int?, _ size: Int, _ read: Int?, _ output: inout EventHotKeyID) -> OSStatus {
    output = event
    return noErr
}
func RegisterEventHotKey(_ code: UInt32, _ flags: UInt32, _ id: EventHotKeyID,
                         _ target: Int, _ options: Int, _ ref: inout Int?) -> OSStatus {
    CarbonFixture.attempts.append(id)
    if CarbonFixture.refuse { return -2 }
    ref = CarbonFixture.attempts.count
    return noErr
}
func UnregisterEventHotKey(_ ref: Int) {}

extension ShelfService {
    final class NSImage {}
    struct NSEvent {
        enum Kind { case leftMouseDown, leftMouseDragged, leftMouseUp }
        typealias EventTypeMask = Set<Kind>
        let type: Kind
        var timestamp: TimeInterval = 0
        var dock = false
        static var mouseLocation = CGPoint.zero
        static var monitors: [(NSEvent) -> Void] = []
        static func addGlobalMonitorForEvents(matching mask: EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Int {
            monitors.append { if mask.contains($0.type) { handler($0) } }
            return monitors.count
        }
    }
    enum NSWorkspace {
        static let shared = NSWorkspace.self
        static var frontmostApplication: App?
        struct App { let bundleIdentifier: String }
    }
    enum NSSound {
        static var alerts = 0
        static func beep() { alerts += 1 }
    }
}
enum FinderBridge {
    static var files: [URL] = []
    static func selectionURLs() -> [URL] { files }
}

final class ShelfService {
    final class UserDefaults {
        static let standard = UserDefaults()
        var enabled: Set<String> = []
        func bool(forKey key: String) -> Bool { enabled.contains(key) }
    }
    final class DispatchQueue {
        static let main = DispatchQueue(), worker = DispatchQueue()
        static func global(qos: DispatchQoS.QoSClass) -> DispatchQueue { worker }
        var jobs: [() -> Void] = []
        func async(_ task: @escaping () -> Void) { jobs.append(task) }
        func drain() { while !jobs.isEmpty { jobs.removeFirst()() } }
    }

    var hotKeyRef: EventHotKeyRef?, hotKeyHandler: EventHandlerRef?, registeredShortcut: GlobalShortcut?
    var hotkeyRegistrationFailed = false
    var shortcutMayAddFinderSelection = false
    var shortcutSelectionRequests = ShelfShortcutSelectionRequests()
    var shelvedFilePaths: Set<String> = []
    var itemCount = 0, toggles = 0, summons = 0
    var additions: [[URL]] = []
    var acceptsFiles = true
    func addFiles(_ files: [URL]) -> Bool { additions.append(files); return acceptsFiles }
    func toggle() { toggles += 1 }
    func summon() { summons += 1 }

    var mouseMonitor: Any?
    var dragGesture = ShelfDragGesture.idle
    var dragBeganInDock = false, automaticOpenAllowed = true, content = true
    var shakeSamples: [(t: TimeInterval, x: CGFloat)] = []
    var lastSummon: TimeInterval = 0
    var actions: [String] = []
    func isContentDragActive() -> Bool { content }
    func eventBelongsToDock(_ event: NSEvent) -> Bool { event.dock }
    func beginDragGesture(with event: NSEvent) { dragGesture = .tracking; dragBeganInDock = event.dock; actions.append("begin") }
    func closeDragGesture() { dragGesture = .idle; actions.append("close") }
    func endDockedDrag() { actions.append("endDock") }
    func endEdgePeekDrag() { actions.append("endEdge") }
    func handleDragForDock(_ event: NSEvent) { actions.append("dock") }
    func handleDragForEdge(at time: TimeInterval) { actions.append("edge") }
    func handleShiftDrag(_ event: NSEvent) { actions.append("shift") }
    func startDockedWatchdog() { actions.append("watch") }
    func symbol(_ name: String) -> NSImage { NSImage() }
    func fileItem(for file: ShelfFileResolution.Candidate, title: String?, deferImageThumbnail: Bool) -> Item {
        precondition(deferImageThumbnail)
        return Item(id: file.id, payload: .file(file.url), title: title ?? file.url.lastPathComponent,
                    icon: NSImage(), isImage: false, bookmark: file.bookmark)
    }

    func check(_ suite: TestSuite) {
        checkKeys(suite)
        checkDrags(suite)
        checkRestore(suite)
    }
}

extension ShelfService {
    private func checkKeys(_ suite: TestSuite) {
        registerHotkey()
        registerHotkey()
        let key = EventHotKeyID(signature: 0x5655_5348, id: 2)
        suite.expect(CarbonFixture.attempts == [key] && SystemShortcutTakeover.claims == [.shelfDefault],
                     "syncing an unchanged shortcut leaves its registration alone")
        CarbonFixture.refuse = true
        GlobalShortcut.current = GlobalShortcut(carbonKeyCode: 15)
        registerHotkey()
        suite.expect(hotkeyRegistrationFailed && registeredShortcut == nil && hotKeyRef == nil
                     && SystemShortcutTakeover.claims.isEmpty, "failed rebind retires the old claim")
        CarbonFixture.refuse = false
        registerHotkey()
        suite.expect(!hotkeyRegistrationFailed && SystemShortcutTakeover.claims == [.current]
                     && CarbonFixture.presses.count == 1, "retry reuses the dispatcher")
        guard let press = CarbonFixture.presses.first else { return }
        let owner = CarbonFixture.context
        suite.expect(press(nil, .init(signature: 0, id: 2), owner) == eventNotHandledErr
                     && press(nil, .init(signature: key.signature, id: 3), owner) == eventNotHandledErr
                     && press(nil, key, nil) == eventNotHandledErr, "other hotkeys pass through")
        suite.expect(press(nil, key, owner) == noErr && toggles == 0, "a recognized press queues UI work")
        DispatchQueue.main.drain()
        suite.expect(toggles == 1, "the ordinary shortcut toggles once")

        NSWorkspace.frontmostApplication = .init(bundleIdentifier: "com.apple.finder")
        shortcutMayAddFinderSelection = true
        let a = URL(fileURLWithPath: "/fixture/a", isDirectory: false)
        let b = URL(fileURLWithPath: "/fixture/b", isDirectory: false)
        func request(_ urls: [URL]) {
            FinderBridge.files = urls
            handleShortcut()
            DispatchQueue.worker.drain()
        }
        request([a])
        request([a, b])
        shelvedFilePaths = [a.path]
        itemCount = ShelfPersistenceSupport.maxLeaves - 1
        DispatchQueue.main.drain()
        suite.expect(additions == [[b]] && summons == 1 && toggles == 1,
                     "only the latest selection is admitted against the current paths and capacity")
        itemCount += 1
        request([b])
        DispatchQueue.main.drain()
        suite.expect(additions.count == 1 && toggles == 2 && NSSound.alerts == 1,
                     "capacity failure beeps and toggles before adding files")
        itemCount = 0
        acceptsFiles = false
        request([b])
        DispatchQueue.main.drain()
        suite.expect(additions.count == 2 && toggles == 3 && summons == 1, "rejected intake toggles")
        request([b])
        shortcutMayAddFinderSelection = false
        DispatchQueue.main.drain()
        suite.expect(toggles == 3 && additions.count == 2, "late replies recheck preferences")
        shortcutMayAddFinderSelection = true
        request([b])
        NSWorkspace.frontmostApplication = nil
        handleShortcut()
        DispatchQueue.main.drain()
        suite.expect(toggles == 4 && additions.count == 2, "an ordinary press invalidates delayed Finder work")
    }

    private func checkDrags(_ suite: TestSuite) {
        startDragMonitor()
        startDragMonitor()
        suite.expect(NSEvent.monitors.count == 1 && actions == ["close"], "install resets the baseline once")
        guard let send = NSEvent.monitors.first else { return }
        UserDefaults.standard.enabled = ["shake", "shift", "dock", "edge"]
        send(.init(type: .leftMouseDragged))
        suite.expect(actions == ["close", "begin", "shift", "dock", "edge", "watch"]
                     && shakeSamples.count == 1, "an orphan movement starts tracking and covers every enabled route")
        actions.removeAll()
        NotchSupport.routed = true
        send(.init(type: .leftMouseDragged, dock: true))
        automaticOpenAllowed = false
        send(.init(type: .leftMouseDragged))
        suite.expect(actions == ["watch", "watch"] && NotchService.shared.changes == [true] && dragBeganInDock,
                     "the notch respects exclusions and retains the Dock origin and watchdog")
        send(.init(type: .leftMouseUp))
        suite.expect(dragGesture == .idle && actions.suffix(3) == ["close", "endDock", "endEdge"],
                     "release closes both external surfaces")
        NotchSupport.routed = false
        UserDefaults.standard.enabled = ["shake"]
        automaticOpenAllowed = true
        summons = 0
        func shake(_ points: [CGFloat], at start: Double, interval: Double = 0.125) {
            send(.init(type: .leftMouseDown))
            for (index, x) in points.enumerated() {
                NSEvent.mouseLocation.x = x
                send(.init(type: .leftMouseDragged, timestamp: start + Double(index) * interval))
            }
        }
        shake([0, 55, 0, 55, 0], at: 2)
        shake([0, 100, 94, 194, 40], at: 3)
        shake([0, 80, 0, 80, 0], at: 4, interval: 0.15)
        suite.expect(DispatchQueue.main.jobs.isEmpty, "exact travel, six-point noise and expired turns do not qualify")
        let stroke: [CGFloat] = [0, 75, 0, 75, 0]
        content = false
        shake(stroke, at: 5)
        content = true
        automaticOpenAllowed = false
        shake(stroke, at: 6)
        suite.expect(lastSummon == 0 && DispatchQueue.main.jobs.isEmpty, "excluded and window drags leave cooldown untouched")
        automaticOpenAllowed = true
        shake(stroke, at: 7)
        suite.expect(lastSummon == 7.5 && shakeSamples.isEmpty && summons == 0, "half-second shake resets before UI delivery")
        shake(stroke, at: 8)
        DispatchQueue.main.drain()
        suite.expect(summons == 1, "one second is still inside the cooldown")
    }

    private func checkRestore(_ suite: TestSuite) {
        typealias Row = ShelfPersistedItem
        let line = String(repeating: "👩🏽‍💻", count: 48)
        let note = Row(id: UUID(), kind: .text, title: "", text: "\r\n\n" + line + "x\nsecond")
        let bad = Row(id: UUID(), kind: .file, title: "bad", path: "relative")
        let one = Row(id: UUID(), kind: .batch, title: "", children: [bad, note])
        let file = Row(id: UUID(), kind: .file, title: "", path: "/fixture/file", bookmark: Data([7]))
        let link = Row(id: UUID(), kind: .link, title: "", url: "https://example.invalid/path")
        let pile = Row(id: UUID(), kind: .batch, title: "", children: [one, file, link])
        let result = restoredItem(from: pile)
        let leaves = result?.batchItems ?? []
        suite.expect(result?.id == pile.id && leaves.map(\.id) == [note.id, file.id, link.id],
                     "one-child groups collapse to the surviving identity while piles keep their order")
        suite.expect(leaves.map(\.title) == [line, "file", "example.invalid"] && leaves.first?.payload == .text(note.text!),
                     "restored titles use complete characters without truncating the note")
        suite.expect(leaves.dropFirst().first?.bookmark == file.bookmark, "restored files preserve their original bookmark")
        suite.expect(restoredItem(from: Row(id: UUID(), kind: .batch, title: "", children: [bad])) == nil,
                     "a pile with no recoverable children disappears")
    }
}
