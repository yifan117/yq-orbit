// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit
import Combine

final class ClipboardAutoClearService {
    static let shared = ClipboardAutoClearService()

    private var subscriptions = Set<AnyCancellable>()
    private var engine = ClipboardCleanup()
    private var polling = false
    private var pollPending = false
    private var generation = 0
    private let lock = NSLock()

    private init() {}

    func syncWithPreferences() {
        let epoch = lock.withLock {
            generation &+= 1
            return generation
        }
        subscriptions.removeAll()
        let available = AppFeature.clipboardHistory.isAvailable
        let preferences = UserDefaults.standard
        let wantsTimer = available && preferences.bool(forKey: DefaultsKey.clipboardAutoClearOnDelay)
        // Re-enabling starts a fresh delay, even if the item hasn't changed.
        if wantsTimer != polling { engine = ClipboardCleanup() }
        polling = wantsTimer
        guard available else { return }

        let workspace = NSWorkspace.shared.notificationCenter
        let triggers: [(String, NotificationCenter, Notification.Name)] = [
            (DefaultsKey.clipboardAutoClearOnSleep, workspace, NSWorkspace.willSleepNotification),
            (DefaultsKey.clipboardAutoClearOnDisplaySleep, workspace, NSWorkspace.screensDidSleepNotification),
            (DefaultsKey.clipboardAutoClearOnScreenLock, DistributedNotificationCenter.default(),
             Notification.Name("com.apple.screenIsLocked"))
        ]
        for (key, source, signal) in triggers where preferences.bool(forKey: key) {
            source.publisher(for: signal)
                .sink { [weak self] _ in
                    // Start work immediately for sleep signals delivered on main.
                    if Thread.isMainThread {
                        self?.submit(.system, key: key, epoch: epoch)
                    } else {
                        DispatchQueue.main.async { self?.submit(.system, key: key, epoch: epoch) }
                    }
                }
                .store(in: &subscriptions)
        }
        if wantsTimer {
            Timer.publish(every: 1, tolerance: 0.2, on: .main, in: .common)
                .autoconnect()
                .sink { [weak self] _ in self?.poll(epoch) }
                .store(in: &subscriptions)
            poll(epoch)
        }
    }

    private func poll(_ epoch: Int) {
        guard !pollPending else { return }
        pollPending = true
        let seconds = UserDefaults.standard.integer(forKey: DefaultsKey.clipboardAutoClearDelay)
        let delay = TimeInterval(Defaults.sanitizedClipboardAutoClearDelay(seconds))
        submit(.poll(delay), key: DefaultsKey.clipboardAutoClearOnDelay, epoch: epoch)
    }

    private func submit(_ event: ClipboardCleanup.Event, key: String, epoch: Int) {
        GeneralPasteboardAccess.shared.async(timeout: 5, { [weak self, engine] expired -> Int? in
            guard let self else { return nil }
            return engine.process(event, now: Date(), read: {
                NSPasteboard.general.changeCount
            }, erase: {
                NSPasteboard.general.clearContents()
            }, authorized: {
                guard !expired() else { return false }
                return ClipboardAutoClearSupport.clearIsAuthorized(
                    enqueuedGeneration: epoch, currentGeneration: self.lock.withLock { self.generation },
                    featureIsAvailable: AppFeature.clipboardHistory.isAvailable,
                    triggerIsEnabled: UserDefaults.standard.bool(forKey: key)
                )
            })
        }, then: { _ in
            // An elapsed timeout does not release a pending operation.
        }, didFinish: { [weak self] (revision: Int?) in
            if case .poll = event { self?.pollPending = false }
            if let revision {
                let history = ClipboardHistoryService.shared
                history.ignoreNextChange(upTo: revision)
                history.pasteboardWasCleared()
            }
        })
    }
}
