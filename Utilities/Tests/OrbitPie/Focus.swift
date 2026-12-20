// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

final class Hover {
    typealias DispatchQueue = Queue
    typealias FocusFollowsMouseEvaluation = Int
    let queryQueue = Queue.worker, sessionGeneration = 1
    var isRunning = true, nothingIsHeldDown = true
    var finished = [Bool]()
    struct SessionActivity { static let shared = Self(); let isActive = true }
    struct UserDefaults {
        static let standard = Self()
        func bool(forKey: String) -> Bool { true }
    }
    func AXIsProcessTrusted() -> Bool { true }
    struct Target { let processID: pid_t = 9, windowID: CGWindowID = 2 }
    struct DesktopContext: Equatable {
        struct Finder: Equatable { let isHidden = false, isTerminated = false }
        let finder = Finder()
        let raise: Bool
        static var active = Self(raise: true)
        static func current(generation: Int) -> Self? { active }
    }
    struct DesktopFocus {
        let id: CGWindowID = 1, target = 42
        let listed: Bool
        func verify(afterLoss: Bool) -> (focused: Bool, listed: Bool) {
            precondition(!afterLoss)
            return (true, listed)
        }
        func readAfterLoss(_ reply: @escaping (Bool, Bool) -> Void) { reply(true, listed) }
    }
    enum WindowActivator {
        static var generation = 0
        static func supersedePendingActivations(for pid: pid_t) -> Int { generation += 1; return generation }
        static func isCurrentActivation(_ token: Int) -> Bool { generation == token }
    }
    enum SpaceWindowBridge {
        static var ordered: Bool?, parked = false
        static func isWindowOrderedIn(_ id: CGWindowID) -> Bool? { precondition(id == 2); return ordered }
        static func isParkedOnHiddenSpace(_ id: CGWindowID) -> Bool { parked }
        static func focusWithoutRaise(_ id: CGWindowID, ownerPID: pid_t, replacing desktop: CGWindowID,
                                      readDesktopFocus: (@escaping (Bool, Bool) -> Void) -> Void,
                                      while current: () -> Bool, canFocus: (CGWindowID) -> Bool, completion: (Bool) -> Void) {
            precondition(ownerPID == 9 && desktop == 1 && id == 2 && canFocus(desktop))
            completion(current() && canFocus(id))
        }
    }
    func finishEvaluation(_ token: Int, succeeded: Bool) { finished.append(succeeded) }
    // Insert focus

    func check(_ suite: TestSuite) {
        func start(listed: Bool = true) {
            focusFromDesktop(.init(listed: listed), target: .init(), context: DesktopContext.active,
                             evaluation: 1, isCurrent: { true })
        }
        isRunning = false
        start()
        suite.expect(WindowActivator.generation == 0 && finished == [false], "inactive session claims no activation")
        isRunning = true
        func raise(listed: Bool = true, change: () -> Void = {}) {
            start(listed: listed)
            change()
            queryQueue.step()
            Queue.main.step()
        }
        raise(listed: false)
        raise { WindowActivator.generation += 1 }
        raise { self.nothingIsHeldDown = false }
        nothingIsHeldDown = true
        raise { SpaceWindowBridge.parked = true }
        SpaceWindowBridge.parked = false
        raise()
        suite.expect(raises == 1 && finished == [false, false, false, false, false, true],
                     "only a verified, current, visible target raises, once per evaluation")
        DesktopContext.active = .init(raise: false)
        SpaceWindowBridge.ordered = false
        start()
        SpaceWindowBridge.ordered = true
        start()
        suite.expect(raises == 1 && finished.suffix(2) == [false, true], "silent focus checks ordering only for the target")
    }
}

private var raises = 0
func AXUIElementPerformAction(_ target: Int, _ action: CFString) -> AXError {
    precondition(target == 42 && action as String == kAXRaiseAction)
    raises += 1
    return .success
}
