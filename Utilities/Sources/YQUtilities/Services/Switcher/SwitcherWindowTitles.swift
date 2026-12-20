// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Separate registration work from main-thread title subscriptions.

import AppKit
import ApplicationServices

final class SwitcherWindowTitles {
    private var observers: [pid_t: AXObserver] = [:]
    private var elements: [pid_t: [CGWindowID: AXUIElement]] = [:]
    private var pending: [pid_t: UUID] = [:]
    private var observed: [pid_t: Set<CGWindowID>] = [:]
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.switcher.titles", qos: .utility)
    private let lifecycleLock = NSLock()
    private var generation: UUID?
    // Only observed changes belong to a window's burst. A new subscription
    // or an on-demand read must reconcile the owner immediately.
    var onChange: ((pid_t, CGWindowID?) -> Void)?

    private static let callback: AXObserverCallback = { observer, element, _, context in
        guard let context else { return }
        let watcher = Unmanaged<SwitcherWindowTitles>.fromOpaque(context).takeUnretainedValue()
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, watcher.observers[pid] === observer else { return }
        let id = watcher.elements[pid]?.first { CFEqual($0.value, element) }?.key
        watcher.onChange?(pid, id)
    }

    func update(_ current: [CGWindowID: AXUIElement]) {
        let session = lifecycleLock.withLock {
            let active = generation ?? UUID()
            generation = active
            return active
        }
        var owners: [pid_t: [CGWindowID: AXUIElement]] = [:]
        for (id, element) in current {
            var pid: pid_t = 0
            if AXUIElementGetPid(element, &pid) == .success { owners[pid, default: [:]][id] = element }
        }
        for pid in Array(elements.keys) where owners[pid] == nil { remove(pid: pid) }
        for (pid, windows) in owners {
            if let old = elements[pid], old.count == windows.count,
               old.allSatisfy({ id, element in windows[id].map { CFEqual(element, $0) } == true }) { continue }
            elements[pid] = windows
            let ticket = UUID()
            pending[pid] = ticket
            queue.async { [self] in
                guard let result = subscribe(pid, windows: windows, session: session) else { return }
                DispatchQueue.main.async { [self] in
                    guard generation == session, pending[pid] == ticket else { return }
                    install(result, for: pid)
                }
            }
        }
    }

    private struct Subscription {
        var observer: AXObserver?
        var ids: Set<CGWindowID> = []
    }

    // A failed registration still replaces the previous observer. A stopped
    // session discards its work entirely.
    private func subscribe(_ pid: pid_t, windows: [CGWindowID: AXUIElement], session: UUID) -> Subscription? {
        func active() -> Bool { lifecycleLock.withLock { generation == session } }
        func attempt(_ body: () -> AXError) -> AXError {
            let first = body()
            return first == .cannotComplete && active() ? body() : first
        }
        guard active() else { return nil }
        var observer: AXObserver?
        guard attempt({ AXObserverCreate(pid, Self.callback, &observer) }) == .success, let observer
        else { return Subscription() }

        let context = Unmanaged.passUnretained(self).toOpaque()
        var result = Subscription(observer: observer)
        for (id, element) in windows {
            guard active() else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.1)
            let status = attempt {
                AXObserverAddNotification(observer, element, kAXTitleChangedNotification as CFString, context)
            }
            switch status {
            case .success, .notificationAlreadyRegistered: result.ids.insert(id)
            default: break
            }
        }
        return result
    }

    private func install(_ subscription: Subscription, for pid: pid_t) {
        detach(pid: pid)
        pending[pid] = nil
        let previous = observed.updateValue(subscription.ids, forKey: pid) ?? []
        guard !subscription.ids.isEmpty, let observer = subscription.observer else { return }
        observers[pid] = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        // Only newly covered IDs need reconciliation. Replacing an AX handle
        // for the same window must not start another read.
        if !subscription.ids.subtracting(previous).isEmpty { onChange?(pid, nil) }
    }

    /// WindowServer can list a window before AX supplies an element for it.
    /// Reread its owner on demand, just as for a refused or pending subscription.
    func refreshUnobserved(in items: [SwitcherItem], accessibilityGranted: Bool) {
        guard generation != nil, accessibilityGranted else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var refresh = Set<pid_t>()
        for item in items where item.pid != ownPID {
            let owner = item.windowOwnerPID
            guard owner != ownPID, let id = item.windowID, !refresh.contains(owner) else { continue }
            if pending[owner] == nil, observed[owner]?.contains(id) == true { continue }
            refresh.insert(owner)
        }

        // A callback can change the subscriptions for subsequent owners.
        for owner in refresh { onChange?(owner, nil) }
    }

    func stop() {
        lifecycleLock.withLock { generation = nil }
        for pid in Array(elements.keys) { remove(pid: pid) }
    }

    private func remove(pid: pid_t) {
        pending.removeValue(forKey: pid)
        observed.removeValue(forKey: pid)
        elements.removeValue(forKey: pid)
        detach(pid: pid)
    }

    private func detach(pid: pid_t) {
        if let observer = observers.removeValue(forKey: pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
}
