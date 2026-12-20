// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

enum MouseNavigationKeys {
    struct NSMenuItem {
        let keyEquivalent: String
        let keyEquivalentModifierMask: NSEvent.ModifierFlags
    }
    // Insert keys
    static func key(_ value: String, _ flags: NSEvent.ModifierFlags) -> Shortcut? {
        shortcut(of: .init(keyEquivalent: value, keyEquivalentModifierMask: flags))
    }
}

final class MouseNavigationService {
    typealias DispatchQueue = Queue
    struct Tap { var isInstalled = true }
    var eventTap: Tap? = Tap()
    var webHandlerRefreshWork: DispatchWorkItem?
    var webHandlerRefreshGeneration = 0
    var webURLHandlers = Set<String>()
    static var lookups = 0
    static func registeredWebURLHandlers() -> Set<String> {
        lookups += 1
        return ["handler"]
    }

    typealias AXUIElement = Int
    struct SwallowedPress { let isCurrent: Bool }
    struct NSRunningApplication { let processIdentifier: pid_t = 3 }
    var enabled = true, answered = true, actions = [Int]()
    var result = AXError.failure
    func AXUIElementCreateApplication(_ pid: pid_t) -> Int { Int(pid) }
    func AXUIElementSetMessagingTimeout(_ root: Int, _ seconds: Double) { precondition(root == 3 && seconds == 0.35) }
    func AXUIElementPerformAction(_ item: Int, _ action: CFString) -> AXError {
        precondition(action as String == kAXPressAction)
        actions.append(item)
        return result
    }
    private func attribute(_ key: String, from: Int, search: inout MenuSearch) -> Int? {
        search.answeredInFull = answered
        return answered ? 4 : nil
    }
    private func findMenuItems(in bar: Int, depth: Int, search: inout MenuSearch) {
        precondition(depth == 0 && bar == 4)
        if enabled { search.enabledMatches[1] = 5 } else { search.disabledMatches[0] = [6] }
    }
    // Insert menu

    func check(_ suite: TestSuite) {
        let first = MouseNavigationKeys.key("[", .command)!
        let second = MouseNavigationKeys.key("Ö", [.control, .option])!
        suite.expect(first.menuModifiers == 0 && second.menuModifiers == 15
                     && MouseNavigationKeys.key(" ", .command) == nil, "implicit Shift and absent Command survive the menu read")
        func press(_ current: Bool = true) -> MenuPressOutcome {
            pressMenuItem(shortcuts: [first, second], in: .init(), press: .init(isCurrent: current))
        }
        guard case .missed(.unanswered) = press(false), actions.isEmpty,
              case .pressFailed(second) = press() else { fatalError("only the matched enabled shortcut can retry") }
        enabled = false
        guard case .missed(.disabled) = press() else { fatalError("disabled item must not retry") }
        result = .success
        guard case .pressed = press() else { fatalError("disabled reports may be stale") }
        answered = false
        guard case .missed(.unanswered) = press() else { fatalError("timeout lost") }
        suite.expect(actions == [5, 6, 6], "only current, matched menu actions are pressed")

        scheduleWebHandlerRefresh()
        let firstWork = webHandlerRefreshWork!
        scheduleWebHandlerRefresh()
        Queue.main.step()
        suite.expect(firstWork.isCancelled && Queue.worker.empty, "superseded timer never starts discovery")
        Queue.main.step()
        Queue.worker.step()
        scheduleWebHandlerRefresh()
        Queue.main.step()
        suite.expect(webURLHandlers.isEmpty && webHandlerRefreshWork != nil, "stale result cannot replace the next timer")
        Queue.main.step()
        Queue.worker.step()
        Queue.main.step()
        suite.expect(webURLHandlers == ["handler"] && webHandlerRefreshWork == nil, "current refresh publishes")
        scheduleWebHandlerRefresh()
        eventTap = nil
        Queue.main.step()
        suite.expect(Queue.worker.empty && Self.lookups == 2, "removed tap rejects delayed work")
    }
}

enum Panel {
    typealias CFTypeRef = Any
    enum ReadError: Error { case unavailable }
    final class AXUIElement {
        var owner: pid_t = 7
        var configured = 0
    }
    static func read(_ value: Any?, hosted: Bool = false, timeout: AXError = .success) throws -> AXUIElement? {
        let pid: pid_t = 7
        func attribute(_ name: String, of parent: AXUIElement) throws -> Any? { value }
        func CFGetTypeID(_ value: Any) -> Int { value is AXUIElement ? 1 : 0 }
        func AXUIElementGetTypeID() -> Int { 1 }
        func AXUIElementGetPid(_ item: AXUIElement, _ owner: inout pid_t) -> AXError { owner = item.owner; return .success }
        func AXUIElementSetMessagingTimeout(_ item: AXUIElement, _ seconds: Double) -> AXError {
            precondition(seconds == 0.03)
            item.configured += 1
            return timeout
        }
        // Insert element
        return try element("focus", of: AXUIElement(), hostedControl: hosted)
    }
    static func check(_ suite: TestSuite) {
        let item = AXUIElement()
        suite.expect(try! read(item) === item, "local panel element accepted")
        func rejected(_ value: Any, hosted: Bool = false, timeout: AXError = .success) -> Bool {
            do { _ = try read(value, hosted: hosted, timeout: timeout); return false } catch { return true }
        }
        suite.expect(rejected(42) && rejected(item, timeout: .failure), "wrong type and failed timeout reject the read")
        item.owner = 0
        suite.expect(rejected(item, hosted: true), "unknown owner cannot be treated as hosted")
        item.owner = 8
        suite.expect((try! read(item, hosted: true)) == nil && rejected(item) && item.configured == 2,
                     "only hosted controls may be ignored, foreign elements never get configured")
    }
}

enum Keyboard {
    struct IOHIDServiceClient {
        let conforms: Bool, page: Int?, usage: Int?
    }
    static var services: [IOHIDServiceClient]?
    static let kHIDPage_GenericDesktop = 1, kHIDUsage_GD_Keyboard = 6
    static let kIOHIDPrimaryUsagePageKey = "page", kIOHIDPrimaryUsageKey = "usage"
    static func IOHIDEventSystemClientCreateSimpleClient(_ allocator: CFAllocator?) -> Int { 1 }
    static func IOHIDEventSystemClientCopyServices(_ client: Int) -> Any? { services }
    static func IOHIDServiceClientConformsTo(_ service: IOHIDServiceClient, _ page: UInt32, _ usage: UInt32) -> Int {
        precondition(page == 1 && usage == 6)
        return service.conforms ? 1 : 0
    }
    static func IOHIDServiceClientCopyProperty(_ service: IOHIDServiceClient, _ key: CFString) -> Any? {
        precondition(service.conforms)
        return key as String == "page" ? service.page : service.usage
    }
    // Insert keyboard
    static func check(_ suite: TestSuite) {
        let unknown = IOHIDServiceClient(conforms: true, page: 2, usage: nil)
        let keyboard = IOHIDServiceClient(conforms: true, page: 1, usage: 6)
        suite.expect(hasKeyboardService() == nil, "no service snapshot is inconclusive")
        services = [.init(conforms: false, page: nil, usage: nil), .init(conforms: true, page: 1, usage: 2)]
        suite.expect(hasKeyboardService() == false, "mouse with keyboard buttons does not qualify")
        services = [unknown, keyboard]
        suite.expect(hasKeyboardService() == nil, "incomplete primary usage stops the search")
        services = [keyboard, unknown]
        suite.expect(hasKeyboardService() == true, "confirmed keyboard ends the search")
    }
}
