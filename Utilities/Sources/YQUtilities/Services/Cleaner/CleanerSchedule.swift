// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Share a calendar rule between the timer and catch-up checks.

import Foundation

/// When the automatic cleanup runs. Pure calendar math, kept away from the
/// timer so the tests can pin every boundary.
enum CleanerSchedule {
    enum Frequency: String, CaseIterable, Identifiable {
        case off, daily, weekly

        var id: String { rawValue }

        static func sanitized(_ raw: String) -> Frequency {
            Frequency(rawValue: raw) ?? .off
        }
    }

    /// Keep one wall-clock rule for both the previous run and the next timer.
    /// Calendar resolves skipped local times, including daylight saving gaps.
    struct Rule {
        private let match: DateComponents

        init?(_ frequency: Frequency, hour: Int, minute: Int, weekday: Int) {
            guard frequency != .off else { return nil }
            match = DateComponents(hour: min(23, max(0, hour)), minute: min(59, max(0, minute)),
                                   weekday: frequency == .weekly ? min(7, max(1, weekday)) : nil)
        }

        func next(after date: Date, in calendar: Calendar) -> Date? {
            calendar.nextDate(after: date, matching: match, matchingPolicy: .nextTime)
        }

        func overdue(since lastRun: Date?, at now: Date, in calendar: Calendar) -> Bool {
            // Enabling a schedule for the first time starts a fresh interval.
            guard let lastRun, let due = next(after: lastRun, in: calendar) else { return false }
            return due <= now
        }
    }

    static func nextFireDate(after date: Date, frequency: Frequency, hour: Int, minute: Int,
                             weekday: Int, calendar: Calendar = .current) -> Date? {
        Rule(frequency, hour: hour, minute: minute, weekday: weekday)?.next(after: date, in: calendar)
    }

    /// Twelve hour clock conversions for the schedule pickers, pinned by
    /// tests because midnight and noon trip everyone up.
    static func hour24(hour12: Int, isPM: Bool) -> Int {
        let clamped = min(max(hour12, 1), 12)
        return (clamped % 12) + (isPM ? 12 : 0)
    }

    static func hour12Components(fromHour24 hour: Int) -> (hour12: Int, isPM: Bool) {
        let clamped = min(max(hour, 0), 23)
        let hour12 = clamped % 12 == 0 ? 12 : clamped % 12
        return (hour12, clamped >= 12)
    }

    /// Whether a scheduled run was missed while the Mac was off or asleep:
    /// the fire that followed the last run is already in the past.
    static func missedRun(now: Date,
                          lastRun: Date?,
                          frequency: Frequency,
                          hour: Int,
                          minute: Int,
                          weekday: Int,
                          calendar: Calendar = .current) -> Bool {
        Rule(frequency, hour: hour, minute: minute, weekday: weekday)?
            .overdue(since: lastRun, at: now, in: calendar) ?? false
    }
}
