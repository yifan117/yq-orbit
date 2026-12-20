// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

// Advance the service's elapsed time without waiting for a real countdown.
// The main queue stays on this call stack until all tasks are cancelled.
struct ContinuousClock {
    static var now = ContinuousClock(seconds: 0)
    let seconds: Int
    func duration(to other: Self) -> Duration { .seconds(other.seconds - seconds) }
}

enum NotchTimerSupport {
    static var enabled = true
    static func isEnabled() -> Bool { enabled }
    static func isSoundEnabled() -> Bool { false }
    static func timerMinutes(_ minutes: Int) -> Int { minutes }
}

final class NotchTimerAlert {
    func start(enabled: Bool) { precondition(!enabled) }
    func suspend() {}
    func stop() {}
}

enum NotchMascotMotion { static let countdownLead: Double = 5 }
enum Reaction { case ready, finished }
enum NotchMascotSupport {
    static func timerReaction(finishing phase: NotchTimerPhase) -> Reaction { .finished }
}

enum L10n {
    static let shared = L10nValue()
    struct L10nValue { let language = "en" }
}

struct FeatureStrings {
    let pomodoroFinished = "Cycle"
    let finished = "Finished"
    func phase(_ phase: NotchTimerPhase) -> String { phase.rawValue }
    static func notchActivities(_ language: String) -> Self { Self() }
}

struct NotchNotice {
    enum Event { case timer }
    let event: Event
    let title: String
    let detail: String
    let symbol: String
    let mascot: Reaction
}

final class NotchService {
    static let shared = NotchService()
    var notices: [NotchNotice] = []
    var retreats: [Bool] = []
    func endMascotCountdown(retreating: Bool) { retreats.append(retreating) }
    func watchMascotCountdown(remaining: Double) { preconditionFailure("unexpected countdown") }
    func reactMascot(_ reaction: Reaction) {}
    func show(_ notice: NotchNotice) { notices.append(notice) }
}

let timer = NotchTimerService.shared
let island = NotchService.shared
timer.start(mode: .timer, minutes: 1)
precondition(!timer.session.hasSession)
timer.syncWithPreferences()
timer.start(mode: .timer, minutes: 1)
precondition(timer.session.deadline == 60)
ContinuousClock.now = .init(seconds: 55)
timer.pauseOrResume()
precondition(timer.session.isPaused && island.retreats.last == true)
ContinuousClock.now = .init(seconds: 90)
timer.pauseOrResume()
precondition(timer.session.deadline == 95)
timer.suspend()
precondition(island.retreats.last == false)
ContinuousClock.now = .init(seconds: 96)
timer.syncWithPreferences()
timer.syncWithPreferences()
precondition(timer.session.completed && island.notices.map(\.detail) == ["timer"])
timer.cancel()
timer.start(mode: .stopwatch, minutes: 1)
precondition(timer.session.isRunning && timer.session.deadline == nil)
NotchTimerSupport.enabled = false
timer.syncWithPreferences()
precondition(!timer.session.hasSession && island.notices.count == 1)
print("Timer lifecycle OK")
