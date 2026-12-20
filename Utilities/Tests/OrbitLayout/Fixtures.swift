// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit
import Combine

// run.sh appends the selected methods to this file. All effects stay in memory.
enum WindowLayoutGeometry {}
final class Pointer {
    struct NSScreen {
        let frame: CGRect
        let displayID: CGDirectDisplayID
        static var screens: [Self] = []
    }
    enum NSEvent { static var mouseLocation = CGPoint.zero }
    var moves: [CGPoint] = []
    var associations = 0
    func CGDisplayBounds(_ id: CGDirectDisplayID) -> CGRect {
        precondition(id == 2)
        return CGRect(x: -800, y: 80, width: 800, height: 600)
    }
    func CGWarpMouseCursorPosition(_ point: CGPoint) { moves.append(point) }
    func CGAssociateMouseAndMouseCursorPosition(_ enable: Int) {
        precondition(enable == 1 && moves.count == associations + 1)
        associations += 1
    }

    static func verify() {
        let lower = CGRect(x: 0, y: 0, width: 1000, height: 900)
        let upper = lower.offsetBy(dx: 0, dy: 900)
        let pointer = Pointer()
        NSScreen.screens = [.init(frame: upper, displayID: 2), .init(frame: lower, displayID: 1)]
        NSEvent.mouseLocation = CGPoint(x: 500, y: 900)
        pointer.moveToNextDisplay()
        precondition(pointer.moves == [CGPoint(x: -400, y: 380)] && pointer.associations == 1)
        NSScreen.screens[0] = .init(frame: upper, displayID: 0)
        pointer.moveToNextDisplay()
        NSScreen.screens.removeFirst()
        pointer.moveToNextDisplay()
        precondition(pointer.moves.count == 1 && pointer.associations == 1)
    }
}

enum SpaceWindowBridge {
    static let connection: UInt32 = 1
    static var rows: [[String: Any]] = []
    static let copyManagedDisplaySpaces: ((UInt32) -> Unmanaged<CFArray>?)? = { _ in
        Unmanaged.passRetained(rows as CFArray)
    }
    static func topology() -> Topology? { topology(displayIDsByUUID: ["A": 1]) }
    static func isParkedOnHiddenSpace(_ id: CGWindowID, visibleSpaces: Set<UInt64>) -> Bool {
        !visibleSpaces.contains(9)
    }
    static func verify() {
        rows = [["Spaces": [["type": 4]]]]
        precondition(topology() == nil)
        rows += [
            ["Spaces": [["id64": 3], ["id64": 4, "type": 4]], "Display Identifier": "A",
             "Current Space": ["id64": 4]],
            ["Spaces": [["id64": 8]], "Display Identifier": "unknown"]
        ]
        let map = topology()!
        precondition(map.orderedSpacesPerDisplay == [[3, 4], [8]] && map.visibleSpaces == [4])
        precondition(map.displays[1].displayID == nil && map.fullscreenSpaces == [4])
        precondition(map.isFullscreen(on: 1, separateSpaces: true))
        precondition(!map.isFullscreen(on: 2, separateSpaces: true))
        precondition(map.isFullscreen(on: 2, separateSpaces: false))
    }
}

final class Hop {
    static let arrivalPollInterval = 0.05, arrivalTimeout = 1.2
    let windowID: CGWindowID = 100
    var cancelled = false
    var queue: [() -> Void] = []
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) {
        precondition(delay == Self.arrivalPollInterval)
        queue.append(work)
    }
    static func verify() {
        let hop = Hop()
        var replies: [TravelOutcome] = []
        func poll(_ current: Int) {
            SpaceWindowBridge.rows = [["Spaces": [["id64": current]], "Current Space": ["id64": current]]]
            hop.queue.removeFirst()()
        }
        hop.waitForTravel(from: [4], deadline: .distantFuture) { replies.append($0) }
        poll(4)
        precondition(replies.isEmpty && hop.queue.count == 1)
        poll(5)
        for destination in [9, 4] {
            hop.waitForTravel(from: [4], deadline: .now()) { replies.append($0) }
            poll(destination)
        }
        hop.waitForTravel(from: [4]) { replies.append($0) }
        hop.cancelled = true
        poll(9)
        precondition(replies == [.landedShort, .arrived, .stalled] && hop.queue.isEmpty)
    }
}

enum Defaults {}
enum DefaultsKey { static let windowLayoutIgnoredApps = "ignored" }
enum MouseAppExceptionSupport {}
final class UserDefaults {
    static let standard = UserDefaults()
    var ids = [" test.app ", "test.app", ""]
    var writes = 0
    func stringArray(forKey key: String) -> [String]? { ids }
    func set(_ value: [String], forKey key: String) { writes += 1; ids = value }

    static func verify() {
        let list = WindowLayoutIgnoredApps.shared
        precondition(list.apps == ["test.app"] && standard.writes == 1)
        list.add(" test.app ")
        list.add("  ")
        list.remove(" test.app ")
        precondition(standard.writes == 1)
        list.add("/fake/tool ")
        list.remove("test.app")
        precondition(list.apps == ["/fake/tool "] && standard.ids == list.apps && standard.writes == 3)
    }
}
