// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Separate payload decoding and subscription state.

import AppKit

/// WindowServer can deliver on a worker queue while the feature stops on main.
final class SwitcherNotificationLifetime {
    private let lock = NSLock()
    private var active: UUID?
    var current: UUID? { lock.withLock { active } }
    func start() { lock.withLock { active = UUID() } }
    func stop() { lock.withLock { active = nil } }
}

struct SwitcherWindowWatch {
    private var accepted: Set<CGWindowID>?

    mutating func update(to ids: Set<CGWindowID>, request: (Set<CGWindowID>) -> Bool) -> Bool {
        if ids == accepted { return true }
        let success = request(ids)
        accepted = success ? ids : nil
        return success
    }
}

/// Bridges private WindowServer notifications to switcher events on main.
final class SwitcherWindowEvents {
    static let shared = SwitcherWindowEvents()

    enum Event {
        case changed(CGWindowID)
        case destroyed(CGWindowID)
        case focused(CGWindowID)
        case membershipChanged
        case spacesChanged
    }

    // Private API signatures and subscription semantics:
    // https://github.com/lwouis/alt-tab-macos/blob/ec4f94a8b98a5b9df152af64f74aa4f9f811dd18/src/macos/api-wrappers/SkyLight.framework.swift#L197-L229
    private typealias NotificationCallback = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, UInt32) -> Void
    private typealias RegisterNotification = @convention(c) (UInt32, NotificationCallback, UInt32, UnsafeMutableRawPointer?) -> CGError
    private typealias RequestWindowNotifications = @convention(c) (UInt32, UnsafeMutablePointer<CGWindowID>?, Int32) -> CGError

    // Event IDs: https://github.com/lwouis/alt-tab-macos/blob/ec4f94a8b98a5b9df152af64f74aa4f9f811dd18/src/windowserver/WsEventRouting.swift#L8-L21
    private enum Notification: UInt32, CaseIterable {
        case windowCreated = 811
        case windowDestroyed = 804
        case windowMoved = 806
        case windowResized = 807
        case windowOrderedIn = 815
        case windowOrderedOut = 816
        case windowFocused = 808
        case windowAddedToSpace = 1325
        case windowRemovedFromSpace = 1326
        case spaceCurrentChanged = 1329
        case activeSpaceChanged = 1401
    }
    private var handler: ((Event) -> Void)?
    private var unregistered = Notification.allCases
    private let lifetime = SwitcherNotificationLifetime()
    private var watchState = SwitcherWindowWatch()

    private static func symbol(_ name: String) -> UnsafeMutableRawPointer? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    }

    private let connection: UInt32 = {
        typealias Function = @convention(c) () -> UInt32
        guard let address = SwitcherWindowEvents.symbol("CGSMainConnectionID") else { return 0 }
        return unsafeBitCast(address, to: Function.self)()
    }()

    private let registerNotification: RegisterNotification? = {
        guard let address = SwitcherWindowEvents.symbol("SLSRegisterConnectionNotifyProc") else { return nil }
        return unsafeBitCast(address, to: RegisterNotification.self)
    }()

    private let requestWindowNotifications: RequestWindowNotifications? = {
        guard let address = SwitcherWindowEvents.symbol("SLSRequestNotificationsForWindows") else { return nil }
        return unsafeBitCast(address, to: RequestWindowNotifications.self)
    }()

    // Read only the scalar we need while WindowServer owns the buffer.
    static func decode(_ code: UInt32, data: UnsafeRawPointer?, length: Int) -> Event? {
        guard let kind = Notification(rawValue: code) else { return nil }
        func number() -> CGWindowID {
            guard let data, length >= MemoryLayout<CGWindowID>.size else { return 0 }
            return data.loadUnaligned(as: CGWindowID.self)
        }
        switch kind {
        case .windowAddedToSpace, .windowRemovedFromSpace: return .membershipChanged
        case .spaceCurrentChanged, .activeSpaceChanged: return .spacesChanged
        case .windowFocused: return .focused(number())
        case .windowDestroyed: return .destroyed(number())
        case .windowCreated, .windowMoved, .windowResized, .windowOrderedIn, .windowOrderedOut:
            return .changed(number())
        }
    }

    private static let notificationCallback: NotificationCallback = { code, data, length, _, _ in
        let owner = SwitcherWindowEvents.shared
        guard let generation = owner.lifetime.current,
              let event = SwitcherWindowEvents.decode(code, data: data, length: length) else { return }
        DispatchQueue.main.async {
            guard owner.lifetime.current == generation else { return }
            owner.handler?(event)
        }
    }

    static func matchesWindowNumber(_ number: Int, windowID: CGWindowID) -> Bool {
        number > 0 && CGWindowID(exactly: number) == windowID
    }

    func start(handler: @escaping (Event) -> Void) -> Bool {
        self.handler = handler
        lifetime.start()
        guard connection != 0, let registerNotification, requestWindowNotifications != nil else { return false }
        // Successful registrations survive stop/start. Retry failures in
        // declaration order without installing a callback twice.
        unregistered = unregistered.filter { kind in
            registerNotification(connection, Self.notificationCallback, kind.rawValue, nil) != .success
        }
        return unregistered.isEmpty
    }

    @discardableResult
    func watch(_ windowIDs: Set<CGWindowID>) -> Bool {
        guard let requestWindowNotifications else { return false }
        let connection = self.connection
        return watchState.update(to: windowIDs) { ids in
            var windows = Array(ids)
            return windows.withUnsafeMutableBufferPointer { buffer in
                requestWindowNotifications(connection, buffer.baseAddress, Int32(buffer.count)) == .success
            }
        }
    }

    func stop() {
        lifetime.stop()
        watch([])
        handler = nil
    }
}
