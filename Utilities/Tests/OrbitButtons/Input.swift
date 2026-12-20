// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit

final class Buttons {
    enum DefaultsKey { case mouseButtonShortcutsEnabled, mouseButtonShortcuts }
    enum AppFeature {
        case mouseButtonShortcuts
        var isAvailable: Bool { true }
    }
    final class UserDefaults {
        static let standard = UserDefaults()
        var enabled = false, stored = [String: String]()
        func bool(forKey: DefaultsKey) -> Bool { enabled }
        func dictionary(forKey: DefaultsKey) -> [String: Any]? { stored }
    }
    enum MouseButtonShortcutSupport {
        static let sideWheelLeftInput: Int64 = -2, sideWheelRightInput: Int64 = -1
        static var binding: Int64?
        static func spacesGestureButton() -> Int64? { binding }
        static func decode(_ raw: [String: String]?) -> [Int64: String] {
            Dictionary(uniqueKeysWithValues: (raw ?? [:]).map { (Int64($0.key)!, $0.value) })
        }
        // Insert button support
    }
    final class SessionActivity {
        static let shared = SessionActivity()
        var isActive = true
    }
    enum NSEvent { static var pressedMouseButtons = 0 }
    typealias CGEventTapProxy = Bool
    enum MainHandledTap {
        static func post(_ down: CGEvent, through proxy: Bool) -> Bool {
            if proxy { down.posts.append("proxy") }
            return proxy
        }
    }
    final class CGEvent {
        static func tapIsEnabled(tap: Bool) -> Bool { tap }
        var location = CGPoint.zero, timestamp: UInt64 = 0, marker: Int64 = 0
        var posts = [String]()
        func post(tap: CGEventTapLocation) { precondition(tap == .cgSessionEventTap); posts.append("session") }
        func setIntegerValueField(_ field: CGEventField, value: Int64) {
            precondition(field == .eventSourceUserData)
            marker = value
        }
        func getIntegerValueField(_ field: CGEventField) -> Int64 {
            precondition(field == .mouseEventButtonNumber)
            return 3
        }
    }
    static let replayedPressMarker: Int64 = 42
    var mappings = [Int64: String](), actions = [String]()
    var wantsSideWheelEvents = false, isDraining = false, isCapturing = false, restartAfterDrain = false
    var spacesButton: Int64?, tap: Bool?, trusted = true
    struct Gesture { let button: Int64 }
    var spacesGesture: Gesture?
    func AXIsProcessTrusted() -> Bool { trusted }
    func start() { actions.append("start") }
    func stop() { actions.append("stop") }
    func tearDownTap(replayPendingSpacesPress: Bool) { actions.append("drop:\(replayPendingSpacesPress)") }
    func flushSpacesPress(proxy: Bool?, at: CGPoint?) { actions.append("flush") }
    // Insert buttons

    func check(_ suite: TestSuite) {
        let defaults = UserDefaults.standard
        func sync(_ expected: [String], wheel: Bool = false) {
            actions = []
            syncWithPreferences()
            suite.expect(actions == expected && wantsSideWheelEvents == wheel,
                         "tap actions \(actions) match \(expected), wheel \(wheel)")
        }
        defaults.stored = ["-1": "next"]
        sync(["stop"])
        isCapturing = true
        sync(["start"])
        defaults.enabled = true
        defaults.stored = [:]
        sync(["start"], wheel: true)
        isCapturing = false
        MouseButtonShortcutSupport.binding = 3
        sync(["start"])
        spacesGesture = Gesture(button: 3)
        MouseButtonShortcutSupport.binding = nil
        sync(["flush", "stop"])
        defaults.stored = ["-2": "prev"]
        tap = false
        isDraining = true
        sync(["flush", "drop:false", "start"], wheel: true)
        tap = true
        sync(["flush"], wheel: true)
        suite.expect(restartAfterDrain, "a live draining tap must finish its button pair")
        trusted = false
        sync(["drop:false"], wheel: true)
        trusted = true
        SessionActivity.shared.isActive = false
        defaults.stored = ["4": "other"]
        sync(["drop:false"])
        suite.expect(mappings == [4: "other"], "inactive sessions still reload mappings")

        for (proxy, mask, expected) in [(nil as Bool?, 0, ["session"]), (true, 0, ["proxy"]),
                                       (false, 4, []), (false, 8, ["session"])] {
            let down = CGEvent()
            NSEvent.pressedMouseButtons = mask
            let point = proxy == nil ? nil : CGPoint(x: 2, y: 4)
            replaySpacesPress(down, proxy: proxy, at: point)
            suite.expect(down.posts == expected && down.location == (point ?? .zero)
                         && down.marker == 42 && down.timestamp > 0, "replay once only while release is pending")
        }
    }
}

enum Navigation {
    enum MouseNavigationKeys {
        static var reads = 0
        static func keyStroke(for character: String, command: Bool) -> (CGKeyCode, Bool)? {
            reads += 1
            return command ? (8, false) : nil
        }
        static func keyStroke(for character: String, layout: Data, command: Bool) -> (CGKeyCode, Bool)? {
            reads += 1
            return command && !layout.isEmpty ? (9, character == "+") : nil
        }
        // Insert keys
    }
    struct SwallowedPress {
        var isCurrent: Bool
        let appPID: pid_t = 12
    }
    struct CGEventSource { init(stateID: CGEventSourceStateID) {} }
    final class CGEvent {
        static var fail: Bool?, posted = [CGEvent]()
        var flags: CGEventFlags = []
        let down: Bool
        init?(keyboardEventSource: CGEventSource, virtualKey: CGKeyCode, keyDown: Bool) {
            guard Self.fail != keyDown else { return nil }
            precondition(virtualKey == 8)
            down = keyDown
        }
        func postToPid(_ pid: pid_t) { precondition(pid == 12); Self.posted.append(self) }
    }
    struct Sender {
        // Insert command
        func check(_ suite: TestSuite) {
            typealias Keys = MouseNavigationKeys
            let shifted = Keys.Shortcut(character: "a", menuModifiers: 1)
            for mask: UInt32 in [2, 3, 4, 8, .max] {
                suite.expect(Keys.commandStroke(for: .init(character: "a", menuModifiers: mask)) == nil
                             && Keys.reads == 0, "reject unsupported modifiers before reading layout")
            }
            suite.expect(Keys.commandStroke(for: shifted, layout: Data()) == nil && Keys.reads == 1,
                         "a missing supplied key does not probe the current layout")
            let plus = Keys.Shortcut(character: "+", menuModifiers: 0)
            suite.expect(Keys.commandStroke(for: plus, layout: Data([1]))?.needsShift == true,
                         "layout shift survives an unshifted menu")
            for down in [true, false] {
                CGEvent.fail = down
                postCommand(shifted, for: .init(isCurrent: true))
            }
            CGEvent.fail = nil
            postCommand(shifted, for: .init(isCurrent: false))
            suite.expect(CGEvent.posted.isEmpty, "a failed event pair or a stale target posts nothing")
            postCommand(shifted, for: .init(isCurrent: true))
            suite.expect(CGEvent.posted.map(\.down) == [true, false]
                         && CGEvent.posted.allSatisfy { $0.flags == [.maskCommand, .maskShift] },
                         "both halves use the menu shift")
        }
    }
}
