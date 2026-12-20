// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share cancellable wake scheduling for timer completion and countdown.
// Modified by YQ Software Solutions on 2026-12-20. Share timer start transitions.

import AppKit
import Combine

/// Session state is intentionally memory-only: a settings restore or relaunch
/// must never resurrect a timer from a different day or another Mac.
final class NotchTimerService: ObservableObject {
    static let shared = NotchTimerService()
    @Published private(set) var session = NotchTimerSession()
    private let origin = ContinuousClock.now
    private var completionTask: Task<Void, Never>?
    /// Wakes for the last seconds of a countdown, which the companion watches.
    private var countdownTask: Task<Void, Never>?
    private var suspended = true
    private let alert = NotchTimerAlert()
    private init() {}

    var now: TimeInterval {
        let parts = origin.duration(to: .now).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    func syncWithPreferences() {
        guard NotchTimerSupport.isEnabled() else { stop(); return }
        suspended = false
        finishIfDue()
        if session.completed { alert.start(enabled: NotchTimerSupport.isSoundEnabled()) }
        scheduleCompletion()
    }

    func start(mode: NotchTimerMode, minutes: Int) {
        guard canControl, !session.hasSession else { return }
        begin { session.start(mode: mode, minutes: minutes, now: now, configuration: .load()) }
    }

    func pauseOrResume() {
        guard canControl else { return }
        finishIfDue()
        if session.isRunning { session.pause(at: now) }
        else if session.isPaused { session.resume(at: now) }
        scheduleCompletion()
    }

    func startNext() {
        guard canControl, session.canStartNext else { return }
        begin { session.startNext(at: now) }
    }

    private var canControl: Bool { !suspended && NotchTimerSupport.isEnabled() }

    private func begin(_ transition: () -> Void) {
        alert.stop()
        transition()
        scheduleCompletion()
        NotchService.shared.reactMascot(.ready)
    }

    func cancel() {
        alert.stop()
        clearWakeups()
        session.cancel()
    }

    func suspend() {
        suspended = true
        alert.suspend()
        clearWakeups()
    }

    private func clearWakeups() {
        completionTask?.cancel()
        countdownTask?.cancel()
        completionTask = nil
        countdownTask = nil
        NotchService.shared.endMascotCountdown(retreating: false)
    }

    func stop() { suspend(); cancel() }

    private func finishIfDue() {
        guard session.finishIfDue(at: now) else { return }
        alert.stop()
        // The notice takes the strip it watched from.
        NotchService.shared.endMascotCountdown(retreating: false)
        let text = FeatureStrings.notchActivities(L10n.shared.language)
        let reaction = NotchMascotSupport.timerReaction(finishing: session.phase)
        NotchService.shared.show(NotchNotice(event: .timer,
            title: session.cycleFinished ? text.pomodoroFinished : text.finished,
            detail: text.phase(session.phase), symbol: "timer", mascot: reaction))
        // It takes the news in the notice, or where it is when the notice cannot show.
        NotchService.shared.reactMascot(reaction)
        alert.start(enabled: NotchTimerSupport.isSoundEnabled())
    }

    private func scheduleCompletion() {
        completionTask?.cancel()
        countdownTask?.cancel()
        completionTask = nil
        countdownTask = nil
        guard !suspended, let deadline = session.deadline else {
            NotchService.shared.endMascotCountdown(retreating: true)
            return
        }
        let remaining = deadline - now
        if remaining > 1.5 {
            countdownTask = wake(after: remaining - NotchMascotMotion.countdownLead) { service in
                guard let end = service.session.deadline else { return }
                service.countdownTask = nil
                NotchService.shared.watchMascotCountdown(remaining: end - service.now)
            }
        }
        completionTask = wake(after: deadline - now) { service in
            guard NotchTimerSupport.isEnabled() else { return }
            service.completionTask = nil
            service.finishIfDue()
        }
    }

    /// Each wake owns only its callback while asleep. A pause, stop or
    /// reschedule invalidates both callbacks before they can update the UI.
    private func wake(after delay: TimeInterval, perform: @escaping (NotchTimerService) -> Void) -> Task<Void, Never> {
        let interval = Duration.seconds(max(0, delay))
        return Task { @MainActor [weak self] in
            do { try await Task.sleep(for: interval, clock: .continuous) }
            catch { return }
            guard let self, !Task.isCancelled, !self.suspended else { return }
            perform(self)
        }
    }
}
