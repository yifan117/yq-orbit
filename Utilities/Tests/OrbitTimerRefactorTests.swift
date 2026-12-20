// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Added Notch timer regression tests.

import Foundation

enum OrbitTimerRefactorTests {
    static func run(_ suite: TestSuite) {
        countdown(suite)
        stopwatch(suite)
        cycle(suite)
        restoredOptions(suite)
    }

    private static func countdown(_ suite: TestSuite) {
        var timer = NotchTimerSession()
        for invalid in [Double.nan, .infinity, -.infinity] {
            timer.start(mode: .timer, minutes: 1, now: invalid)
            suite.expect(timer == NotchTimerSession(), "an invalid start leaves the idle preview intact")
        }
        timer.start(mode: .timer, minutes: .min, now: 0.25)
        timer.pause(at: 60)
        suite.expect(timer.pausedReading == 0.25 && timer.deadline == nil,
                     "pausing in the last second keeps the exact fraction and disarms the deadline")
        let paused = timer
        timer.resume(at: .nan)
        timer.start(mode: .stopwatch, minutes: 1, now: 72)
        suite.expect(!timer.finishIfDue(at: 500) && timer == paused, "a stale callback cannot finish a paused timer")
        timer.resume(at: 900)
        suite.expect(timer.deadline == 900.25 && NotchTimerSupport.clockText(for: timer, at: 900) == "00:01"
                     && NotchTimerSupport.tickScheduleOffset(for: timer, at: 900) == -0.75,
                     "the next tick and rounded display match the resumed deadline")
        suite.expect(!timer.finishIfDue(at: 900.25.nextDown), "the last representable instant is still running")
        timer.pause(at: 900.25)
        timer.resume(at: 901)
        suite.expect(timer.completed && !timer.isPaused && !timer.finishIfDue(at: 902),
                     "pause at expiry completes exactly once and cannot resume")
    }

    private static func stopwatch(_ suite: TestSuite) {
        var watch = NotchTimerSession()
        watch.start(mode: .stopwatch, minutes: .max, now: 8)
        watch.pause(at: 8)
        suite.expect(watch.isPaused && watch.pausedReading == 0, "a zero elapsed reading is a valid pause")
        watch.resume(at: 30)
        watch.pause(at: 30.875)
        watch.resume(at: 4_000)
        suite.expect(NotchTimerSupport.secondBoundaryOffset(for: watch, at: 4_000) == 0.125
                     && NotchTimerSupport.clockText(for: watch, at: 4_000.125) == "00:01",
                     "a stopwatch keeps subsecond progress across repeated pauses")
        watch.pause(at: 404_000)
        suite.expect(watch.pausedReading == 400_000.875
                     && NotchTimerSupport.clockText(for: watch, at: 500_000) == "99:59:59",
                     "the two-digit hour limit applies only to the displayed reading")
        watch.resume(at: 500_000)
        suite.expect(watch.reading(at: 500_001) == 400_001.875 && watch.deadline == nil,
                     "a saturated stopwatch still resumes at its true elapsed time")
    }

    private static func cycle(_ suite: TestSuite) {
        let options = NotchPomodoroConfiguration(focusMinutes: 1, shortBreakMinutes: 2, longBreakMinutes: 3,
                                                longBreakInterval: 2, totalSessions: 6)
        var timer = NotchTimerSession()
        var now = 0.0
        timer.start(mode: .pomodoro, minutes: 180, now: now, configuration: options)
        for round in 1...6 {
            suite.expect(timer.phase == .focus && timer.sessionNumber == round && timer.completedFocuses == round - 1,
                         "focus progress advances only on entering a new round")
            timer.pause(at: now + 60)
            let finished = timer
            timer.startNext(at: .infinity)
            now += 86_400
            suite.expect(!timer.finishIfDue(at: now) && timer == finished && timer.completedFocuses == round,
                         "a delayed callback and an invalid continuation leave one completed focus")
            timer.startNext(at: now)
            if round == 6 {
                suite.expect(timer == finished && timer.cycleFinished && !timer.canStartNext,
                             "the final focus takes precedence over the third long break")
                break
            }
            let long = round == 2 || round == 4
            let length = long ? 180.0 : 120.0
            suite.expect(timer.phase == (long ? .longBreak : .shortBreak) && timer.deadline == now + length,
                         "each break starts at the explicit continuation time with the expected cadence")
            timer.pause(at: now + 0.5)
            timer.startNext(at: now + 1)
            timer.resume(at: now + 10.5)
            now += length + 10
            suite.expect(timer.finishIfDue(at: now) && timer.sessionNumber == round && timer.completedFocuses == round,
                         "resuming and finishing a break preserves its focus number")
            timer.startNext(at: now)
        }
        timer.cancel()
        suite.expect(timer == NotchTimerSession(), "cancelling clears the configuration and progress together")
    }

    private static func restoredOptions(_ suite: TestSuite) {
        let defaults = UserDefaults(suiteName: "com.yqsoftware.utilities.tests.orbit-timer.\(UUID().uuidString)")!
        // Exercise the same defaults lookup as a restored backup without writing preferences to disk.
        defaults.setVolatileDomain([
            DefaultsKey.notchTimerMode: "pomodoro",
            DefaultsKey.notchPomodoroFocusMinutes: "12",
            DefaultsKey.notchPomodoroShortBreakMinutes: 0,
            DefaultsKey.notchPomodoroLongBreakMinutes: 61,
            DefaultsKey.notchPomodoroLongBreakInterval: -1,
            DefaultsKey.notchPomodoroTotalSessions: 25
        ], forName: UserDefaults.argumentDomain)
        let options = NotchPomodoroConfiguration.load(in: defaults)
        suite.expect(NotchTimerSupport.savedMode(in: defaults) == .pomodoro && options.focusMinutes == 25,
                     "a mistyped focus duration falls back independently of the saved mode")
        suite.expect(options.shortBreakMinutes == 1 && options.longBreakMinutes == 60
                     && options.longBreakInterval == 1 && options.totalSessions == 24,
                     "restored break and session values stay within the menu bounds")
        var timer = NotchTimerSession()
        timer.start(mode: .pomodoro, minutes: 10, now: 0, configuration: options)
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        timer.finishIfDue(at: 1_500)
        timer.startNext(at: 1_500)
        suite.expect(timer.configuration == options && timer.phase == .longBreak && timer.duration == 3_600,
                     "the running cycle retains its restored interval and duration after settings change")
    }
}
