// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Model pending and superseded reads.

import AppKit

/// A game can change its window level or size without activating a new app,
/// Space or display mode. Watch independently of switcher sessions and their
/// filtered window lists. Only the WindowServer read runs off the main thread.
final class SwitcherExclusiveFullscreenWatch {
    typealias Read = (pid_t, @escaping (Bool?) -> Void) -> Void

    private let frontmostPID: () -> pid_t?
    private let read: Read
    private let onObservation: (Bool) -> Void
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?
    private enum Sample {
        case idle
        case reading
        case superseded
    }
    private var sample: Sample = .idle

    init(frontmostPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         read: @escaping Read = SwitcherExclusiveFullscreenWatch.readWindowServer,
         onObservation: @escaping (Bool) -> Void) {
        self.frontmostPID = frontmostPID
        self.read = read
        self.onObservation = onObservation
    }

    deinit { stop() }

    private static func readWindowServer(for pid: pid_t, completion: @escaping (Bool?) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result = SwitcherSupport.frontmostAppRaisesFullscreen(
                windows: NotchAppFullscreen.onScreenWindows(ownerPID: pid),
                frontmostPID: pid, ownPID: ProcessInfo.processInfo.processIdentifier,
                displays: Array(NotchAppFullscreen.activeDisplays().values))
            DispatchQueue.main.async { completion(result) }
        }
    }

    func start() {
        guard timer == nil else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let notifications: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.didActivateApplicationNotification),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification),
            (.default, NSApplication.didChangeScreenParametersNotification)
        ]
        observers = notifications.map { center, name in
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh(environmentChanged: true)
            }
            return (center, token)
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.3
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh(environmentChanged: true)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        // A stopped watch may still own a worker. Restart waits for it and
        // discards its reply even if the active process has not changed.
        if sample != .idle { sample = .superseded }
    }

    func refresh(environmentChanged: Bool = false) {
        guard timer != nil else { return }
        switch sample {
        case .superseded:
            return
        case .reading:
            if environmentChanged { sample = .superseded }
        case .idle:
            guard let owner = frontmostPID() else { return }
            sample = .reading
            read(owner) { [weak self] value in self?.complete(value, owner: owner) }
        }
    }

    private func complete(_ value: Bool?, owner: pid_t) {
        let expired = sample == .superseded
        sample = .idle
        guard timer != nil else { return }
        guard !expired, frontmostPID() == owner else {
            refresh()
            return
        }
        if let value { onObservation(value) }
    }
}
