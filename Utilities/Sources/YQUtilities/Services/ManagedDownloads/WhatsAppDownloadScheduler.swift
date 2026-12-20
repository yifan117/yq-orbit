// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import Combine
import Foundation

/// Runs one lightweight pass per day while automatic WhatsApp cleanup is on.
/// Missed passes are recovered after launch/wake, and nothing remains alive
/// when either the feature or the automation is off.
final class WhatsAppDownloadScheduler: ObservableObject {
    static let shared = WhatsAppDownloadScheduler()

    @Published private(set) var nextFire: Date?

    private var timer: Timer?
    private var subscriptions = Set<AnyCancellable>()
    private var runObserver: AnyCancellable?

    private init() {}

    private var enabled: Bool {
        let defaults = UserDefaults.standard
        return AppFeature.cleaner.isAvailable && WhatsAppDownloadSupport.isEnabled
            && defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAutomaticEnabled)
            && defaults.bool(forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed)
    }

    func syncWithPreferences() {
        guard enabled else {
            stop()
            return
        }
        let defaults = UserDefaults.standard
        if defaults.double(forKey: DefaultsKey.whatsAppDownloadsAutomaticStartDate) <= 0,
           !defaults.bool(forKey: DefaultsKey.whatsAppDownloadsIncludeExisting) {
            defaults.set(Date().timeIntervalSince1970,
                         forKey: DefaultsKey.whatsAppDownloadsAutomaticStartDate)
        }
        installObservers()
        scheduleNext()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        subscriptions.removeAll()
        runObserver = nil
        nextFire = nil
    }

    private func installObservers() {
        guard subscriptions.isEmpty else { return }
        func watch(_ center: NotificationCenter, _ event: Notification.Name) {
            let token = center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleNext()
            }
            AnyCancellable { center.removeObserver(token) }.store(in: &subscriptions)
        }
        watch(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        watch(.default, .NSSystemTimeZoneDidChange)
        watch(.default, .NSSystemClockDidChange)
    }

    private func scheduleNext() {
        guard enabled else { return }
        let now = Date()
        let timestamp = UserDefaults.standard.double(forKey: DefaultsKey.whatsAppDownloadsLastAutoRun)
        if timestamp > 0, WhatsAppDownloadSupport.missedAutomaticCheck(
            now: now, lastRun: Date(timeIntervalSince1970: timestamp)
        ) {
            schedule(at: now.addingTimeInterval(120))
        } else if let upcoming = WhatsAppDownloadSupport.nextAutomaticCheck(after: now) {
            schedule(at: upcoming)
        }
    }

    private func retryLater() {
        schedule(at: Date().addingTimeInterval(600))
    }

    private func schedule(at date: Date) {
        timer?.invalidate()
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            self?.runAutomaticCleanup()
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        nextFire = date
    }

    private func runAutomaticCleanup() {
        let manager = WhatsAppDownloadManager.shared
        guard runObserver == nil, !WhatsAppDownloadOrganizer.shared.isBusy else {
            retryLater()
            return
        }
        switch manager.phase {
        case .cleaning, .scanning:
            retryLater()
        case .results where manager.reviewVisible:
            retryLater()
        default:
            runObserver = manager.$phase.dropFirst().receive(on: DispatchQueue.main)
                .sink { [weak self] phase in self?.advance(phase, manager: manager) }
            manager.scan()
        }
    }

    private func advance(_ phase: WhatsAppDownloadManager.Phase, manager: WhatsAppDownloadManager) {
        switch phase {
        case .results where manager.reviewVisible:
            // Review took ownership during the scan. Leave the selection intact.
            runObserver = nil
            retryLater()
        case .results:
            manager.selectAutomaticRules()
            if manager.selectedCount > 0 {
                manager.cleanSelected(automatic: true)
            } else {
                manager.completeAutomaticWithoutCleaning()
            }
        case .done(let moved, let bytes, let failed):
            finishRun(moved: moved, bytes: bytes, failed: failed)
        case .failed:
            finishRun(moved: 0, bytes: 0, failed: 1, notify: false)
        case .scanning, .cleaning, .idle:
            break
        }
    }

    private func finishRun(moved: Int, bytes: Int64, failed: Int, notify: Bool = true) {
        runObserver = nil
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: DefaultsKey.whatsAppDownloadsLastAutoRun)
        if notify, UserDefaults.standard.bool(forKey: DefaultsKey.whatsAppDownloadsNotify) {
            let strings = FeatureStrings.whatsAppDownloads(L10n.shared.language)
            let body = String(format: strings.notificationFormat, moved,
                              ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file), failed)
            Notifier.post(title: strings.notificationTitle, body: body)
        }
        scheduleNext()
    }
}
