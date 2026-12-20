// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

import ApplicationServices
import Foundation

// No AX elements, application lookups or event delivery. Geometry uses real AXValue boxes.
enum ProcessInfo {
    static let processInfo = State()
    struct State { let processIdentifier: pid_t = 1; let systemUptime: TimeInterval = 0 }
}
// Insert model

struct SwitcherItem { let windowID: CGWindowID?; let windowOwnerPID: pid_t }
final class SwitcherWindowMinimizeRestore {
    let targetPID: pid_t = 20, targetWindowOwnerPID: pid_t = 21, sourcePID: pid_t = 30
    let windowID: CGWindowID = 10, sourceWindowID: CGWindowID? = 11
    let sourceWindowOwnerPID: pid_t? = 31
    var generation: UInt64 = 2
    func matchesTargetBundle(_ pid: pid_t?) -> Bool { false }
}

enum Activation {
    enum Permissions { static var shared = State(); struct State { var accessibility = true } }
    enum NSWorkspace {
        struct App { let processIdentifier: pid_t }
        static let shared = State()
        final class State { var frontmostApplication: App? }
    }
    struct Local {
        let windowNumber = 10
        func miniaturize(_ sender: Any?) { log.append("mini") }
        func deminiaturize(_ sender: Any?) { log.append("restore") }
    }
    enum NSApp { static let windows = [Local()] }
    enum EnhancedUserInterfaceSuspension {
        static func suspend(forAppOf window: String) -> Token? { log.append("pause"); return Token() }
        struct Token { func resume() { log.append("resume") } }
    }

    static var log: [String] = []
    static var state: Bool? = false
    static var writable = false, enabled = true, presses = true, fullscreen = false
    static var frame = CGRect(x: 0, y: 0, width: 100, height: 80)
    static var malformed = false
    static func AXUIElementCreateApplication(_ pid: pid_t) -> String { "app\(pid)" }
    static func AXUIElementSetMessagingTimeout(_ app: String, _ seconds: Float) {
        precondition(app == "app21" && seconds == 0.35)
    }
    static func axElement(windowID: CGWindowID, in app: String, pid: pid_t) -> String? {
        windowID == 10 && pid == 21 ? "window" : nil
    }
    static func minimizedState(of window: String) -> Bool? { log.append("read"); return state }
    static func elementAttribute(_ window: String, _ key: String) -> String? {
        key == kAXMinimizeButtonAttribute as String ? "button" : nil
    }
    static func boolAttribute(_ element: String, _ key: String, default fallback: Bool) -> Bool {
        key == "AXFullScreen" ? fullscreen : enabled
    }
    static func AXUIElementPerformAction(_ button: String, _ action: CFString) -> AXError {
        precondition(button == "button" && action == kAXPressAction as CFString)
        log.append("press")
        return presses ? .success : .failure
    }
    static func AXUIElementCopyAttributeValue(_ window: String, _ key: CFString, _ out: inout CFTypeRef?) -> AXError {
        if malformed { out = "bad" as NSString }
        else if key == kAXPositionAttribute as CFString { out = AXValueCreate(.cgPoint, &frame.origin) }
        else { out = AXValueCreate(.cgSize, &frame.size) }
        return .success
    }
    @discardableResult
    static func AXUIElementSetAttributeValue(_ window: String, _ key: CFString, _ value: CFTypeRef) -> AXError {
        if key == kAXMinimizedAttribute as CFString { log.append(CFEqual(value, kCFBooleanTrue) ? "on" : "off") }
        else if key == kAXSizeAttribute as CFString {
            var size = CGSize.zero
            precondition(AXValueGetValue(value as! AXValue, .cgSize, &size))
            log.append("size\(Int(size.height))")
        } else {
            var position = CGPoint.zero
            precondition(AXValueGetValue(value as! AXValue, .cgPoint, &position))
            log.append("y\(Int(position.y))")
        }
        return writable ? .success : .failure
    }

    static var pendingMinimizeRestore: SwitcherWindowMinimizeRestore?
    static func cancelPendingMinimizeRestore() { pendingMinimizeRestore = nil }
    static func isCurrentActivation(_ generation: UInt64) -> Bool { generation == 2 }
    static func focusedWindowID(for pid: pid_t) -> CGWindowID? { log.append("focus\(pid)"); return 12 }
    static func windowIsMinimized(windowID: CGWindowID, pid: pid_t) -> Bool {
        log.append("min\(pid):\(windowID)")
        return state == true
    }
    static var canActivate = true
    static func activateSource(pid: pid_t, windowID: CGWindowID?, windowOwnerPID: pid_t?, generation: UInt64) -> Bool {
        precondition(pid == 30 && windowID == 11 && windowOwnerPID == 31 && generation == 2)
        log.append("activate")
        return canActivate
    }
    // Insert activation

    static func run(_ suite: TestSuite) {
        func attempt(_ flag: Bool, _ expected: Bool, _ events: [String], pid: pid_t = 21) {
            log = []
            let result = setWindowMinimized(flag, windowID: 10, pid: pid)
            suite.expect(result == expected && log == events, "minimise \(flag) expected \(events), got \(log)")
        }
        Permissions.shared.accessibility = false
        attempt(false, true, ["restore"], pid: 1)
        attempt(true, false, [])
        Permissions.shared.accessibility = true
        attempt(false, true, ["read"])
        attempt(true, true, ["read", "on", "press"])
        enabled = false
        attempt(true, false, ["read", "on"])
        enabled = true
        state = nil
        attempt(false, false, ["read", "off"])
        writable = true
        presses = false
        attempt(true, true, ["read", "on", "read", "press"])
        attempt(false, true, ["read", "off", "read"])

        func dock() -> [String] {
            log = []
            restoreFrameAfterDockHold(.init(windowID: 10, windowOwnerPID: 21),
                original: CGRect(x: 0, y: -20, width: 100, height: 100),
                heldVisibleFrame: CGRect(x: 0, y: 0, width: 100, height: 80))
            return log
        }
        suite.expect(dock() == ["read"], "unknown minimisation blocks geometry writes")
        state = false
        writable = false
        suite.expect(dock() == ["read", "pause", "y-20", "size100", "y-20", "resume"],
                     "a clipped window gets the original frame in order even on AX errors")
        malformed = true
        suite.expect(dock() == ["read"], "invalid geometry refuses restoration")
        malformed = false
        frame.origin.x = 8
        suite.expect(dock() == ["read"], "manual movement is preserved")
        fullscreen = true
        suite.expect(dock().isEmpty, "full screen short circuits the state read")

        let request = SwitcherWindowMinimizeRestore()
        pendingMinimizeRestore = request
        NSWorkspace.shared.frontmostApplication = .init(processIdentifier: 21)
        restoreSourceAfterTargetMinimizeIntent(.init())
        request.generation = 1
        restoreSourceAfterTargetMinimizeIntent(request)
        suite.expect(log.isEmpty && pendingMinimizeRestore === request, "stale identity and generation skip AX")
        request.generation = 2
        restoreSourceAfterTargetMinimizeIntent(request, keepPending: true)
        suite.expect(log == ["min21:10", "focus21", "activate"] && pendingMinimizeRestore === request,
                     "a helper normalises to its host and returns focus while retaining the watch")
        log = []
        NSWorkspace.shared.frontmostApplication = .init(processIdentifier: 40)
        restoreSourceAfterTargetMinimizeIntent(request)
        suite.expect(log.isEmpty, "foreign foreground without system promotion skips both reads")
        state = true
        canActivate = false
        restoreSourceAfterTargetMinimizeIntent(request, keepPending: true, allowSystemPromotion: true)
        suite.expect(log == ["min21:10", "activate"] && pendingMinimizeRestore == nil,
                     "promotion needs no focus read and a failed activation retires the watch")
    }
}

struct Desktop {
    typealias AXUIElement = NSString
    let id: CGWindowID = 3, pid: pid_t = 21, point = CGPoint.zero
    let app: NSString = "finder", target: NSString = "doc", scrollArea: NSString = "scroll", group: NSString = "group"
    let initialWindows = NSSet(array: ["doc", "old"])
    static var surface: CGWindowID? = 3
    static var listed: [NSString]? = ["doc"]
    static func windowID(at point: CGPoint, ownerPID: pid_t) -> CGWindowID? { surface }
    static func windows(in app: AXUIElement) -> [AXUIElement]? { listed }
    var focused = AXError.success
    var sameGroup = true
    var trusted = true
    func AXIsProcessTrusted() -> Bool { trusted }
    func AXUIElementCopyAttributeValue(_ node: AXUIElement, _ key: CFString, _ out: inout CFTypeRef?) -> AXError {
        if node == app && key == kAXFocusedWindowAttribute as CFString { out = scrollArea; return focused }
        if node == scrollArea && key == kAXRoleAttribute as CFString { out = kAXScrollAreaRole as NSString; return .success }
        if node == app && key == kAXFocusedUIElementAttribute as CFString {
            out = sameGroup ? group : target
            return .success
        }
        return .failure
    }
    // Insert desktop

    mutating func run(_ suite: TestSuite) {
        suite.expect(verify(afterLoss: false) == (true, true), "matching Finder desktop and document")
        Self.listed = ["old"]
        suite.expect(verify(afterLoss: false) == (true, false), "a closed document leaves the desktop focused")
        Self.listed = ["doc", "new"]
        suite.expect(verify(afterLoss: true) == (false, false), "a later window invalidates an earlier match")
        Self.listed = ["doc"]
        focused = .noValue
        suite.expect(verify(afterLoss: true) == (true, true) && verify(afterLoss: false) == (false, false),
                     "only post-loss verification accepts a missing focused window")
        sameGroup = false
        suite.expect(verify(afterLoss: true) == (false, false), "the group must survive focus loss")
        sameGroup = true
        focused = .cannotComplete
        suite.expect(verify(afterLoss: true) == (false, false), "timeouts never establish desktop focus")
        focused = .success
        Self.surface = 4
        suite.expect(verify(afterLoss: true) == (false, false), "another desktop cancels the handoff")
        Self.surface = 3
        trusted = false
        suite.expect(verify(afterLoss: false) == (false, false), "lost permission cancels the handoff")
    }
}

enum WindowLayoutGeometry {
    static func rect(for action: WindowLayoutAction, current: CGRect, visibleFrame: CGRect) -> CGRect {
        fatalError("building a menu should not draw a preview")
    }
}
struct WindowLayoutFeatureStrings {
    let edgeSnapUseCorner = "corner", edgeSnapUseEdge = "edge", edgeSnapAreasOnEdge = "count"
    let halves = "halves", thirds = "thirds", quarterRows = "rows", quarterColumns = "columns"
    let sixths = "sixths", corners = "corners", other = "other"
}
extension WindowLayoutAction {
    func title(_ text: WindowLayoutFeatureStrings) -> String { rawValue }
}
struct Picker {
    let text = WindowLayoutFeatureStrings()
    var layout = WindowEdgeSnapLayout()
    var disabledZones: Set<WindowEdgeSnapZone> = [.top]
    final class Recorder { var events: [String] = [] }
    let log = Recorder()
    func setZone(_ zone: WindowEdgeSnapZone, on: Bool) { log.events.append("\(zone):\(on)") }
    func split(_ zone: WindowEdgeSnapZone, into count: Int) { log.events.append("\(zone):\(count)") }
    func choose(_ action: WindowLayoutAction, for zone: WindowEdgeSnapZone, part: Int) {
        log.events.append("\(zone):\(part):\(action)")
    }
    // Insert menu

    mutating func run(_ suite: TestSuite) {
        layout.setPartCount(2, for: .top)
        let edge = menu(for: .top, part: 1)
        let corner = menu(for: .topLeft, part: 0)
        guard case .item("edge", false, let enable) = edge.first,
              case .item("corner", true, let disable) = corner.first,
              case .item("marginMaximize", false, _) = corner.last,
              case .submenu("halves", true, let halves) = edge[2],
              case .item("rightHalf", true, _) = halves[1],
              case .item("leftHalf", false, let select) = halves[0],
              case .submenu("count", false, let counts) = edge.last,
              counts.count == 4, case .item("2", true, _) = counts[1],
              case .item("4", false, let split) = counts.last else {
            return suite.expect(false, "toggle, group, inline commands, count and placement checks")
        }
        suite.expect(edge.count == corner.count + 2 && log.events.isEmpty, "only edges offer split controls")
        enable()
        disable()
        select()
        split()
        suite.expect(log.events == ["top:true", "topLeft:false", "top:1:leftHalf", "top:4"],
                     "callbacks retain the initiating edge and part")
    }
}

let suite = TestSuite()
Activation.run(suite)
var desktop = Desktop()
desktop.run(suite)
var picker = Picker()
picker.run(suite)
suite.finish()
