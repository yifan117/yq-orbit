// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Add synthetic calendar regression cases.

import Foundation

enum OrbitCalendarRefactorTests {
    private typealias Support = NotchCalendarSupport

    static func run(_ suite: TestSuite) {
        let invalidStart = Date(timeIntervalSinceReferenceDate: .infinity)
        suite.expect(NotchCalendarSupport.countdownText(until: invalidStart, now: Date()) == "0:00",
                     "an invalid start time cannot overflow the countdown display")
        localDays(suite)
        ordering(suite)
        overlappingCalls(suite)
        clock(suite)
    }

    private static func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false) -> NotchCalendarEvent {
        NotchCalendarEvent(id: id, title: id, calendar: "Fixture", start: start, end: end,
                           allDay: allDay, location: "", countdownKey: id)
    }

    private static func localDays(_ suite: TestSuite) {
        var sydney = Calendar(identifier: .gregorian)
        sydney.timeZone = TimeZone(identifier: "Australia/Sydney")!
        var utc = sydney
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_GB")
        for (month, day, hours) in [(4, 5, 25), (10, 4, 23)] {
            func midnight(_ offset: Int) -> Date {
                sydney.date(from: DateComponents(year: 2026, month: month, day: day + offset))!
            }
            let today = midnight(0)
            let tomorrow = midnight(1)
            let late = tomorrow.addingTimeInterval(-30)
            let holiday = event("holiday", today, tomorrow, allDay: true)
            let night = event("night", late, tomorrow.addingTimeInterval(60))
            let entries = [night, holiday]
            suite.expect(tomorrow.timeIntervalSince(today) == Double(hours * 3600), "fixture spans a DST change")
            suite.expect(Support.events(entries, on: late, calendar: sydney) == [holiday, night],
                         "the last seconds of a \(hours)-hour day include both events")
            suite.expect(Support.events(entries, on: tomorrow, calendar: sydney) == [night],
                         "only the event crossing midnight continues into Monday")
            suite.expect(Support.events(entries, on: tomorrow, calendar: utc) == [holiday, night],
                         "in UTC both events overlap the day containing Sydney midnight")
            suite.expect(Support.nextRefresh([holiday], now: late, calendar: sydney) == tomorrow,
                         "refresh at local midnight after a clock change")
            suite.expect(Support.readInterval(month: nil, now: today, calendar: sydney).end == midnight(7),
                         "the tile horizon covers seven local days")
            let onEdge = event("edge", midnight(7), midnight(8))
            let inside = event("inside", midnight(7).addingTimeInterval(-1), midnight(8))
            suite.expect(Support.tileEvent([onEdge], now: today, calendar: sydney) == nil
                         && Support.tileEvent([inside], now: today, calendar: sydney) == inside,
                         "the last second belongs to this week and the following midnight does not")
            suite.expect(Support.tileStartText(tomorrow, now: late, locale: locale, calendar: sydney) == "Mon 00:00"
                         && Support.tileStartText(tomorrow, now: late, locale: locale, calendar: utc)
                            == (hours == 25 ? "14:00" : "13:00"),
                         "the weekday and the displayed time use the same zone")
        }
    }

    private static func ordering(_ suite: TestSuite) {
        let start = Date(timeIntervalSinceReferenceDate: 43_200)
        let short = event("z", start, start.addingTimeInterval(60))
        let long = event("a", start, start.addingTimeInterval(120))
        let duplicate = event("z", start, start.addingTimeInterval(5))
        let invalid = event("a", start, start)
        let infinite = event("z", start, Date(timeIntervalSinceReferenceDate: .infinity))
        let rows = [invalid, infinite, long, short, duplicate]
        suite.expect(Support.ordered(rows) == [short, long], "only valid events can claim an identifier")
        suite.expect(Support.upcoming(rows, now: short.end) == [long], "ends are exclusive")
        suite.expect(Support.next([short, event("z", long.end, long.end.addingTimeInterval(30))],
                                  now: short.end) == nil, "deduplicate before removing finished events")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        suite.expect(Support.events([short, long], on: start, calendar: utc) == [long, short],
                     "day rows with the same start use ID order even when the shorter event sorts last")
        suite.expect(Support.countdown(rows, now: start.addingTimeInterval(-1), starts: true, ends: false,
                                       leadTime: 1)?.event == short, "equal starts use agenda order for the clock")
    }

    private static func overlappingCalls(_ suite: TestSuite) {
        let now = Date(timeIntervalSinceReferenceDate: 100_000)
        let end = now.addingTimeInterval(7200)
        var call = event("call", now, end)
        call.meetingURL = URL(string: "https://example.invalid/call")
        var earlier = event("earlier", now.addingTimeInterval(-60), end)
        earlier.meetingURL = call.meetingURL
        let soon = event("soon", now.addingTimeInterval(90), end)
        let entries = [call, soon, earlier]
        suite.expect(Support.countdown(entries, now: now, starts: false, ends: true, joins: true,
                                       chosen: ["soon"], leadTime: 120)?.event == earlier,
                     "equal live call ends prefer the earlier start, ahead of a chosen start")
        suite.expect(Support.countdownTransition(entries, now: now, starts: false, ends: true, joins: true,
                                                 chosen: ["soon"], leadTime: 60) == now.addingTimeInterval(30),
                     "even a lower priority start wakes the schedule at the lead boundary")
        suite.expect(Support.countdown(entries, now: now, starts: false, ends: true, chosen: ["soon"],
                                       leadTime: 90)?.event == soon, "without Join the chosen event opens exactly on time")
        let day = event("day", now, end, allDay: true)
        suite.expect(Support.countdownTransition([day], now: now, starts: true, ends: true,
                                                 chosen: ["day"], leadTime: 90) == nil,
                     "all-day events never schedule a clock change")
    }

    private static func clock(_ suite: TestSuite) {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let deadline = now.addingTimeInterval(60.01)
        suite.expect(Support.countdownText(until: deadline, now: now) == "1:01"
                     && Support.countdownText(until: now, now: deadline) == "0:00",
                     "round up fractional seconds and clamp elapsed time")
        let locale = Locale(identifier: "en_GB")
        suite.expect(Support.countdownAccessibilityText(until: deadline, now: now, locale: locale)
                     == Support.countdownAccessibilityText(until: now.addingTimeInterval(61), now: now, locale: locale),
                     "VoiceOver follows the same second as the visible clock")
        suite.expect(Support.countdownShape(leadTime: 99 * 60) == "00:00"
                     && Support.countdownShape(leadTime: 99 * 60 + 1) == "000:00",
                     "the clock reserves three minute digits when the lead rounds up to 100 minutes")
    }
}
