// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

// A private notification centre and injected samples keep this executable
// independent of the active account, displays and WindowServer connection.
final class NSWorkspace {
    static let shared = NSWorkspace()
    static let didActivateApplicationNotification = Notification.Name("fixture.activate")
    static let activeSpaceDidChangeNotification = Notification.Name("fixture.space")
    let notificationCenter = NotificationCenter()
    var frontmostApplication: NSRunningApplication? { fatalError("Unexpected workspace lookup") }
}

enum NotchAppFullscreen {
    static func onScreenWindows(ownerPID: pid_t) -> [Int] { fatalError("Unexpected live read") }
    static func activeDisplays() -> [Int: CGRect] { fatalError("Unexpected display read") }
}

enum SwitcherSupport {
    static func frontmostAppRaisesFullscreen(windows: [Int], frontmostPID: pid_t,
                                             ownPID: pid_t, displays: [CGRect]) -> Bool? {
        fatalError("Expected the injected reader")
    }
}

func checkPayloads() {
    // Intentionally start one byte into the buffer to exercise unaligned reads.
    var bytes: [UInt8] = [0, 42, 0, 0, 0]
    bytes.withUnsafeMutableBytes { raw in
        let ptr = raw.baseAddress!.advanced(by: 1)
        func decode(_ code: UInt32, _ length: Int = 4) -> SwitcherWindowEvents.Event? {
            SwitcherWindowEvents.decode(code, data: ptr, length: length)
        }
        for code: UInt32 in [806, 807, 811, 815, 816] {
            guard case .changed(42)? = decode(code) else { fatalError("Missing change for \(code)") }
        }
        guard case .focused(42)? = decode(808), case .destroyed(42)? = decode(804),
              case .focused(0)? = decode(808, 3), case .changed(0)? = decode(806, -1),
              case .destroyed(0)? = SwitcherWindowEvents.decode(804, data: nil, length: 4),
              case .membershipChanged? = decode(1325, 0), case .membershipChanged? = decode(1326),
              case .spacesChanged? = decode(1329), case .spacesChanged? = decode(1401),
              case nil = decode(9999) else { fatalError("Unexpected notification mapping") }
    }
    var subscriptions = SwitcherWindowWatch()
    var calls = 0
    func subscribe(_ ids: Set<CGWindowID>) -> Bool {
        calls += 1
        return !ids.isEmpty
    }
    precondition(subscriptions.update(to: [1], request: subscribe))
    precondition(subscriptions.update(to: [1], request: subscribe))
    precondition(!subscriptions.update(to: [], request: subscribe))
    precondition(subscriptions.update(to: [1], request: subscribe) && calls == 3)
}

func checkReads() {
    var owner: pid_t? = 11
    var owners: [pid_t] = []
    var replies: [(Bool?) -> Void] = []
    var delivered: [Bool] = []
    let watch = SwitcherExclusiveFullscreenWatch(frontmostPID: { owner }, read: { pid, reply in
        owners.append(pid)
        replies.append(reply)
    }, onObservation: { delivered.append($0) })

    watch.start()
    watch.start()
    watch.refresh()
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    watch.refresh(environmentChanged: true)
    precondition(owners == [11])
    replies.removeFirst()(true)
    precondition(owners == [11, 11] && delivered.isEmpty)
    owner = 12
    replies.removeFirst()(true)
    precondition(owners == [11, 11, 12] && delivered.isEmpty)
    watch.stop()
    watch.start()
    precondition(replies.count == 1)
    replies.removeFirst()(false)
    precondition(delivered.isEmpty && owners == [11, 11, 12, 12])
    replies.removeFirst()(true)
    watch.refresh()
    replies.removeFirst()(nil)
    watch.refresh()
    watch.stop()
    replies.removeFirst()(false)
    precondition(delivered == [true] && replies.isEmpty)
}

checkPayloads()
checkReads()
print("Orbit switcher event and refresh checks passed")
