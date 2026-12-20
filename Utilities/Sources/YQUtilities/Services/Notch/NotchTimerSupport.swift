// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 to rework timer sessions and display calculations.

import AppKit
import CoreGraphics
import Foundation

enum NotchTimerMode: String, CaseIterable { case timer, pomodoro, stopwatch }
enum NotchTimerPhase: String { case timer, focus, shortBreak, longBreak, stopwatch }

private func bounded<T: Comparable>(_ value: T, to range: ClosedRange<T>) -> T {
    min(max(value, range.lowerBound), range.upperBound)
}

enum NotchTimerRulerScale {
    static let spacing = 14.0

    static func moving(_ value: Double, by points: Double) -> Double {
        guard value.isFinite, points.isFinite else { return 1 }
        let range = NotchTimerSupport.minuteRange
        return bounded(value - points / spacing, to: Double(range.lowerBound)...Double(range.upperBound))
    }

    static func minute(_ value: Double) -> Int {
        Int(moving(value, by: 0).rounded())
    }

    static func offset(of minute: Int, selected: Int) -> Double {
        (Double(minute) - Double(selected)) * spacing
    }

    /// Keep the ruler filled near either end instead of centering a short
    /// duration over an empty half. The inset fits the hour labels as well.
    static func selectionX(selected: Int, width: Double) -> Double {
        guard width.isFinite, width > 0 else { return 0 }
        let range = NotchTimerSupport.minuteRange
        let span = offset(of: range.upperBound, selected: range.lowerBound)
        let position = offset(of: NotchTimerSupport.timerMinutes(selected), selected: range.lowerBound)
        let center = width / 2
        let margin = min(24, center)
        if width - 2 * margin >= span {
            return (width - span) / 2 + position
        }

        // Keep the selected tick centred until one end reaches its margin.
        let leftmost = width - margin - (span - position)
        let rightmost = margin + position
        return bounded(center, to: leftmost...rightmost)
    }

    static func label(for minute: Int) -> String {
        minute >= 60 ? NotchTimerSupport.hoursText(hours: minute / 60, minutes: minute % 60) : String(minute)
    }
}

/// Preferences describe the next cycle; a running cycle owns an immutable copy.
struct NotchPomodoroConfiguration: Equatable {
    static let focusRange = 1...180
    static let breakRange = 1...60
    static let sessionRange = 1...24
    let focusMinutes: Int
    let shortBreakMinutes: Int
    let longBreakMinutes: Int
    let longBreakInterval: Int
    let totalSessions: Int

    init(focusMinutes: Int = 25, shortBreakMinutes: Int = 5, longBreakMinutes: Int = 15,
         longBreakInterval: Int = 4, totalSessions: Int = 4) {
        self.focusMinutes = bounded(focusMinutes, to: Self.focusRange)
        self.shortBreakMinutes = bounded(shortBreakMinutes, to: Self.breakRange)
        self.longBreakMinutes = bounded(longBreakMinutes, to: Self.breakRange)
        self.longBreakInterval = bounded(longBreakInterval, to: Self.sessionRange)
        self.totalSessions = bounded(totalSessions, to: Self.sessionRange)
    }

    static func load(in defaults: UserDefaults = .standard) -> Self {
        let fallback = Self()
        func read(_ key: String, or value: Int) -> Int {
            defaults.object(forKey: key) as? Int ?? value
        }
        return Self(
            focusMinutes: read(DefaultsKey.notchPomodoroFocusMinutes, or: fallback.focusMinutes),
            shortBreakMinutes: read(DefaultsKey.notchPomodoroShortBreakMinutes, or: fallback.shortBreakMinutes),
            longBreakMinutes: read(DefaultsKey.notchPomodoroLongBreakMinutes, or: fallback.longBreakMinutes),
            longBreakInterval: read(DefaultsKey.notchPomodoroLongBreakInterval, or: fallback.longBreakInterval),
            totalSessions: read(DefaultsKey.notchPomodoroTotalSessions, or: fallback.totalSessions)
        )
    }
}

/// Every value accepted by the saved configuration remains selectable.
enum NotchPomodoroOption: CaseIterable, Identifiable {
    case focus, shortBreak, longBreak, longBreakInterval, totalSessions
    var id: Self { self }

    var range: ClosedRange<Int> {
        switch self {
        case .focus: return NotchPomodoroConfiguration.focusRange
        case .shortBreak, .longBreak: return NotchPomodoroConfiguration.breakRange
        case .longBreakInterval, .totalSessions: return NotchPomodoroConfiguration.sessionRange
        }
    }

    var isDuration: Bool {
        switch self {
        case .focus, .shortBreak, .longBreak: return true
        case .longBreakInterval, .totalSessions: return false
        }
    }
}

/// Running clocks use a continuous time coordinate. For a countdown the
/// anchor is its deadline, for a stopwatch it is the instant it read zero.
struct NotchTimerSession: Equatable {
    private enum Clock: Equatable {
        case idle
        case running(anchor: TimeInterval)
        case paused(reading: TimeInterval)
        case finished
    }

    private var clock = Clock.idle
    private var timerMinutes = 5
    private(set) var phase = NotchTimerPhase.timer
    private(set) var configuration = NotchPomodoroConfiguration()
    private(set) var sessionNumber = 0

    var mode: NotchTimerMode {
        switch phase {
        case .timer: return .timer
        case .stopwatch: return .stopwatch
        case .focus, .shortBreak, .longBreak: return .pomodoro
        }
    }

    var duration: TimeInterval {
        let minutes: Int
        switch phase {
        case .timer: minutes = timerMinutes
        case .focus: minutes = configuration.focusMinutes
        case .shortBreak: minutes = configuration.shortBreakMinutes
        case .longBreak: minutes = configuration.longBreakMinutes
        case .stopwatch: return 0
        }
        return TimeInterval(minutes * 60)
    }

    var anchor: TimeInterval? {
        guard case let .running(value) = clock else { return nil }
        return value
    }

    var pausedReading: TimeInterval? {
        guard case let .paused(value) = clock else { return nil }
        return value
    }

    var countsUp: Bool { phase == .stopwatch }
    var isRunning: Bool { anchor != nil }
    var isPaused: Bool { pausedReading != nil }
    var hasSession: Bool { clock != .idle }
    var completed: Bool { clock == .finished }
    var deadline: TimeInterval? { countsUp ? nil : anchor }

    // Focus and its following break share a number. Only an unfinished
    // focus is on screen before it has earned its place in the total.
    var completedFocuses: Int {
        if phase == .focus && !completed { return sessionNumber - 1 }
        return sessionNumber
    }

    var cycleFinished: Bool {
        completed && phase == .focus && sessionNumber == configuration.totalSessions
    }

    var canStartNext: Bool { completed && mode == .pomodoro && !cycleFinished }

    var nextPhase: NotchTimerPhase {
        guard phase == .focus else { return .focus }
        return completedFocuses.isMultiple(of: configuration.longBreakInterval) ? .longBreak : .shortBreak
    }

    func reading(at now: TimeInterval) -> TimeInterval {
        switch clock {
        case .idle: return duration
        case .finished: return 0
        case let .paused(value): return value
        case let .running(anchor):
            let interval = countsUp ? now - anchor : anchor - now
            return max(0, interval)
        }
    }

    mutating func start(mode: NotchTimerMode, minutes: Int, now: TimeInterval,
                        configuration: NotchPomodoroConfiguration = NotchPomodoroConfiguration()) {
        guard clock == .idle, now.isFinite else { return }
        self.configuration = configuration
        switch mode {
        case .timer:
            timerMinutes = NotchTimerSupport.timerMinutes(minutes)
            begin(.timer, at: now)
        case .pomodoro: begin(.focus, at: now)
        case .stopwatch: begin(.stopwatch, at: now)
        }
    }

    private mutating func begin(_ phase: NotchTimerPhase, at now: TimeInterval) {
        self.phase = phase
        if phase == .focus { sessionNumber += 1 }
        clock = .running(anchor: countsUp ? now : now + duration)
    }

    @discardableResult
    mutating func finishIfDue(at now: TimeInterval) -> Bool {
        guard now.isFinite, let deadline, deadline <= now else { return false }
        clock = .finished
        return true
    }

    mutating func pause(at now: TimeInterval) {
        guard now.isFinite, isRunning, !finishIfDue(at: now) else { return }
        clock = .paused(reading: reading(at: now))
    }

    mutating func resume(at now: TimeInterval) {
        guard now.isFinite, case let .paused(value) = clock else { return }
        clock = .running(anchor: countsUp ? now - value : now + value)
    }

    /// Even after a long sleep the next phase waits for an explicit start.
    mutating func startNext(at now: TimeInterval) {
        guard now.isFinite, canStartNext else { return }
        begin(nextPhase, at: now)
    }

    mutating func cancel() { self = Self() }
}

enum NotchTimerSupport {
    /// Hiding the countdown never disables the session or its completion
    /// alerts, and a finished timer shows in the closed island until it is
    /// dismissed. The expanded timer page remains available.
    static func showsActivity(_ session: NotchTimerSession, in defaults: UserDefaults = .standard) -> Bool {
        session.hasSession && isEnabled(in: defaults)
            && (session.completed || !defaults.bool(forKey: DefaultsKey.notchHideTimerCountdown))
    }

    static func isSoundEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: DefaultsKey.notchTimerSoundEnabled) as? Bool ?? true
    }

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.notchTimer.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchTimerEnabled)
            && NotchSupport.modules(in: defaults).contains(.timer)
    }

    /// The modes read as three words in a row, the current one underlined,
    /// each as wide as its text, where a full top row leaves them room;
    /// beside a camera they are a menu named by the current one, its chevron
    /// `menuSpacing` from the name. The test measures both in every language.
    enum ModePicker {
        static let height: CGFloat = 24
        static let spacing: CGFloat = 14
        static let labelSize: CGFloat = 12
        static let labelPadding: CGFloat = 4
        static let menuSpacing: CGFloat = 3
        /// macOS 15 draws Japanese kana about 4% wider than macOS 26, so the
        /// stopwatch's name needs about 0.74 of its size beside the widest
        /// camera there.
        static let menuMinimumScale: CGFloat = 0.7

        /// Whether the menu beside the camera can name the current mode in
        /// `room`: every mode's name, so choosing another never changes how
        /// the menu reads, at the minimum scale with macOS 15's wider kana.
        /// Where the sections button leaves less, the menu shows the mode's
        /// glyph instead of cutting its name.
        static func menuNamesFit(_ names: [String], in room: CGFloat) -> Bool {
            let font = NSFont.systemFont(ofSize: labelSize, weight: .medium)
            let widest = names.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))?.size.width ?? 8
            return widest * menuMinimumScale * 1.05 + menuSpacing + chevron + labelPadding * 2 <= room
        }

        /// The glyph a menu with no room for the name shows: the closed
        /// island's own, a countdown's timer or the stopwatch.
        static func symbol(for mode: NotchTimerMode) -> String { mode == .stopwatch ? "stopwatch" : "timer" }
    }

    /// The start capsule in the top row; the test measures it against a side
    /// beside the camera, with the pin, in every language.
    enum StartButton {
        static let labelSize: CGFloat = 12
        static let padding: CGFloat = 10
    }

    fileprivate static let minuteRange = 1...180
    static let timerLimit = TimeInterval(minuteRange.upperBound * 60)

    /// A stopwatch keeps counting; its clock saturates at the widest reading
    /// the surface fits, two hour digits.
    static let stopwatchLimit: TimeInterval = 100 * 3600 - 1

    static func timerMinutes(_ value: Int) -> Int { bounded(value, to: minuteRange) }

    static func savedMode(in defaults: UserDefaults = .standard) -> NotchTimerMode {
        NotchTimerMode(rawValue: defaults.string(forKey: DefaultsKey.notchTimerMode) ?? "") ?? .timer
    }

    /// Round the entire reading before splitting it so 59:59.9 can carry
    /// into the hour. Limits apply only to the display.
    private struct ClockDigits {
        let totalSeconds: Int

        init(_ value: TimeInterval, limit: TimeInterval, rounding: FloatingPointRoundingRule) {
            let seconds = value.isFinite ? bounded(value, to: 0...limit) : 0
            totalSeconds = Int(seconds.rounded(rounding))
        }

        var hours: Int { totalSeconds / 3600 }
        var minutes: Int { totalSeconds / 60 % 60 }

        var clock: String {
            let tail = String(format: "%02d:%02d", minutes, totalSeconds % 60)
            return hours == 0 ? tail : "\(hours):\(tail)"
        }

        var compactHours: String {
            NotchTimerSupport.hoursText(hours: hours, minutes: minutes)
        }
    }

    static func clockText(_ remaining: TimeInterval) -> String {
        ClockDigits(remaining, limit: timerLimit, rounding: .up).clock
    }

    static func stopwatchText(_ elapsed: TimeInterval) -> String {
        ClockDigits(elapsed, limit: stopwatchLimit, rounding: .down).clock
    }

    /// Use an h to distinguish hours and minutes from minutes and seconds.
    static func hoursText(hours: Int, minutes: Int) -> String {
        String(format: "%dh%02d", hours, minutes)
    }

    static func compactHoursText(_ remaining: TimeInterval) -> String {
        ClockDigits(remaining, limit: timerLimit, rounding: .down).compactHours
    }

    static func compactStopwatchText(_ elapsed: TimeInterval) -> String {
        let digits = ClockDigits(elapsed, limit: stopwatchLimit, rounding: .down)
        return digits.hours > 0 ? digits.compactHours : digits.clock
    }

    static func clockText(for session: NotchTimerSession, at now: TimeInterval) -> String {
        let value = session.reading(at: now)
        return session.countsUp ? stopwatchText(value) : clockText(value)
    }

    /// What a clock's digits roll on. The closed island can show a clock for
    /// hours, and rolling every second kept it animating a third of the time,
    /// at about ten times the energy of a clock that changes in place. There
    /// the seconds change in place and the rest rolls: "12:04" rolls as "12".
    static func rollingValue(_ value: String, everySecond: Bool) -> String {
        guard !everySecond, let colon = value.lastIndex(of: ":") else { return value }
        return String(value[..<colon])
    }

    static func compactText(for session: NotchTimerSession, at now: TimeInterval, locale: Locale) -> String {
        let reading = session.reading(at: now)
        if session.countsUp { return compactStopwatchText(reading) }
        return reading >= 3600 ? compactHoursText(reading) : compactText(reading, locale: locale)
    }

    /// Seconds until the reading next crosses a whole second. A tick every
    /// second from there lands just after each change; ticks spaced from the
    /// display refresh instead drift across a boundary and skip a value.
    static func secondBoundaryOffset(for session: NotchTimerSession, at now: TimeInterval) -> TimeInterval {
        let reading = session.reading(at: now)
        guard reading.isFinite else { return 0 }
        let fraction = reading - reading.rounded(.down)
        guard fraction != 0 else { return 1 }
        return session.countsUp ? 1 - fraction : fraction
    }

    /// Start of the periodic schedule that ticks the clock, relative to now.
    /// A timeline renders its first entry at once and wakes only at the next,
    /// so the schedule starts at the boundary already behind the reading: the
    /// entry that fires is the boundary ahead, never one skipped past.
    static func tickScheduleOffset(for session: NotchTimerSession, at now: TimeInterval) -> TimeInterval {
        secondBoundaryOffset(for: session, at: now) - 1
    }

    static func compactText(_ remaining: TimeInterval, locale: Locale) -> String {
        let seconds = ClockDigits(remaining, limit: timerLimit, rounding: .up).totalSeconds
        let units: Set<Duration.UnitsFormatStyle.Unit>
        switch seconds {
        case 0..<60: units = [.seconds]
        case 60..<3600: units = [.minutes]
        default: units = [.hours, .minutes]
        }
        return Duration.seconds(seconds).formatted(.units(
            allowed: units, width: .narrow,
            fractionalPart: .hide(rounded: .down)).locale(locale))
    }

    // MARK: Strip

    /// A wing is never narrower than the music strip's; the longest readings
    /// keep the width the strip always had.
    static let stripWingRange: ClosedRange<CGFloat> = 44...64
    /// Air between the camera and what sits beside it.
    static let stripCameraGap: CGFloat = 6

    static func stripTextSize(height: CGFloat) -> CGFloat { min(16, height - 6) }
    /// The mark takes the strip's height less an even gap above and below.
    static func stripIconSize(height: CGFloat) -> CGFloat { min(20, height - NotchLayout.compactEdgeGap * 2) }
    static func stripAgentMarkSize(height: CGFloat, working: Int) -> CGFloat {
        min(working > 1 ? 11 : 14, max(8, height - NotchLayout.compactEdgeGap * 2 - 4))
    }
}
