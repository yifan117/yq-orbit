// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Separate timer planning from unattended review.

import AppKit
import Combine

/// Runs the safe part of the cleanup on a schedule the user picked: daily or
/// weekly at a chosen time. Only ever cleans what a manual scan would start
/// with already checked (the safe groups), everything still goes to the
/// Trash, and an optional notification reports the outcome. Nothing exists
/// while the schedule is off: no timer, no observers, no cost.
final class CleanerScheduler: ObservableObject {
    static let shared = CleanerScheduler()

    /// When the next automatic pass fires; the interface shows this line so
    /// arming the schedule gives visible confirmation on the spot.
    @Published private(set) var nextFire: Date?

    private var timer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var runObserver: (token: UUID, subscription: AnyCancellable)?
    var isRunning: Bool { runObserver != nil }

    private init() {}

    private var isEnabled: Bool {
        AppFeature.cleaner.isAvailable && settings != nil
    }

    func syncWithPreferences() {
        guard isEnabled else {
            stop()
            return
        }
        observeClockChanges()
        scheduleNext()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        if let token = runObserver?.token {
            runObserver = nil
            // A stop can arrive inside a @Published change, before its new
            // value is stored. Recheck ownership after that change settles.
            DispatchQueue.main.async {
                JunkCleaner.shared.discardUnseenScan(token)
            }
        }
        if nextFire != nil { nextFire = nil }
    }

    private func observeClockChanges() {
        guard observers.isEmpty else { return }
        let changes: [(NotificationCenter, Notification.Name)] = [
            (NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
            (.default, .NSSystemTimeZoneDidChange),
            (.default, .NSSystemClockDidChange)
        ]
        observers = changes.map { center, name in
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.scheduleNext()
            }
            return (center, token)
        }
    }

    private var settings: CleanerSchedule.Rule? {
        let defaults = UserDefaults.standard
        let frequency = defaults.string(forKey: DefaultsKey.cleanerScheduleFrequency) ?? "off"
        return CleanerSchedule.Rule(.sanitized(frequency),
                                    hour: defaults.integer(forKey: DefaultsKey.cleanerScheduleHour),
                                    minute: defaults.integer(forKey: DefaultsKey.cleanerScheduleMinute),
                                    weekday: defaults.integer(forKey: DefaultsKey.cleanerScheduleWeekday))
    }

    private func scheduleNext() {
        guard let rule = settings else { return }
        let stamp = UserDefaults.standard.double(forKey: DefaultsKey.cleanerLastAutoRun)
        let last = stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
        let now = Date()
        let calendar = Calendar.current
        if rule.overdue(since: last, at: now, in: calendar) {
            schedule(at: now.addingTimeInterval(120))
        } else if let date = rule.next(after: now, in: calendar) {
            schedule(at: date)
        }
    }

    private func schedule(at fireDate: Date) {
        timer?.invalidate()
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            self?.runAutomaticCleanup()
        }
        // Tight tolerance: one shot a day costs nothing, and a schedule that
        // fires a minute late reads as broken to anyone testing it.
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if nextFire != fireDate { nextFire = fireDate }
    }

    /// One automatic pass: scan, clean exactly what the scan pre checked
    /// (the safe groups), record the outcome, leave the tool idle again.
    private func runAutomaticCleanup() {
        guard isEnabled else { stop(); return }
        let cleaner = JunkCleaner.shared
        cleaner.presentations.dismissUnseenSuccess(cleaner.endHostedSession)
        guard !cleaner.presentations.hasViewers, cleaner.phase == .idle, runObserver == nil else {
            // The user is in the middle of a manual session: their review
            // wins. Try again in ten minutes instead of losing the day.
            schedule(at: Date().addingTimeInterval(600))
            return
        }

        let token = UUID()
        // Ignore the initial idle value. Install ownership before starting the scan.
        let subscription = cleaner.$phase.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] phase in self?.receive(phase, token: token) }
        runObserver = (token, subscription)
        cleaner.scan(attended: false, token: token)
    }

    private func receive(_ phase: JunkCleaner.Phase, token: UUID) {
        guard runObserver?.token == token else { return }
        let cleaner = JunkCleaner.shared
        switch phase {
        case .results:
            guard isEnabled else { stop(); return }
            // Main queue delivery can lag a manual edit or a replacement scan.
            let ownsResults = cleaner.scanToken == token && cleaner.phase == .results
            guard ownsResults, !cleaner.presentations.hasViewers,
                  cleaner.items.allSatisfy({ $0.recommended == $0.include }) else {
                runObserver = nil
                schedule(at: Date().addingTimeInterval(600))
                return
            }
            if cleaner.selectedCount == 0 {
                finishRun(freed: 0, failed: 0)
            } else {
                cleaner.cleanSelected(escalate: false)
            }
        case let .done(freed, failed) where token == cleaner.scanToken:
            finishRun(freed: freed, failed: failed)
        case .idle, .done:
            runObserver = nil
            scheduleNext()
        case .scanning, .cleaning:
            break
        }
    }

    private func finishRun(freed: Int64, failed: Int) {
        runObserver = nil
        JunkCleaner.shared.reset()
        let defaults = UserDefaults.standard
        defaults.set(Date().timeIntervalSince1970, forKey: DefaultsKey.cleanerLastAutoRun)
        defaults.set(freed, forKey: DefaultsKey.cleanerLastAutoFreed)
        defaults.set(failed, forKey: DefaultsKey.cleanerLastAutoFailed)
        notifyIfWanted(freed: freed, failed: failed)
        scheduleNext()
    }

    /// Reports the outcome when the user asked to be told, through the
    /// app's regular notifier (which drops the note quietly if macOS
    /// notifications are not allowed). Even a run that found nothing posts,
    /// so a fresh schedule gives proof of life on its first pass.
    private func notifyIfWanted(freed: Int64, failed: Int) {
        guard UserDefaults.standard.bool(forKey: DefaultsKey.cleanerScheduleNotify) else { return }
        let strings = L10n.shared.s
        var sentences: [String] = []
        if freed > 0 {
            sentences.append(String(format: strings.cleanerAutoNotificationFormat,
                                    ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)))
        }
        // An unattended pass never escalates, so what it left behind has to
        // be said or a deferred find reads like one that was never there.
        if failed > 0 {
            sentences.append(strings.uninstallerSomeFailed)
        }
        if sentences.isEmpty { sentences.append(strings.cleanerNothingFound) }
        Notifier.post(title: strings.cleanerScheduleTitle, body: sentences.joined(separator: " "))
    }
}
