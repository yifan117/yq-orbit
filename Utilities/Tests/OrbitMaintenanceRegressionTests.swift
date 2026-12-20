// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Cover maintenance scheduling and window evidence.

import ApplicationServices
import Foundation

enum OrbitMaintenanceRegressionTests {
    static func run(_ suite: TestSuite) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let sunday = Date(timeIntervalSince1970: 3 * 86400)
        suite.expect(CleanerSchedule.nextFireDate(after: sunday, frequency: .weekly, hour: -4,
                                                 minute: -2, weekday: 0, calendar: calendar)
                     == sunday.addingTimeInterval(7 * 86400),
                     "a weekly fire exactly at the lower bounds advances a full week")
        let due = sunday.addingTimeInterval(7 * 86400 - 60)
        for seconds in [-1, 0, 1] {
            let missed = CleanerSchedule.missedRun(now: due.addingTimeInterval(Double(seconds)),
                                                   lastRun: sunday, frequency: .weekly,
                                                   hour: 24, minute: 60, weekday: 8, calendar: calendar)
            suite.expect(missed == (seconds >= 0), "catch-up starts exactly at the clamped Saturday fire")
        }

        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 10, day: 4))!
        let firstValid = calendar.date(bySettingHour: 3, minute: 0, second: 0, of: start)
        suite.expect(CleanerSchedule.nextFireDate(after: start, frequency: .daily, hour: 2, minute: 30,
                                                 weekday: 7, calendar: calendar) == firstValid,
                     "the spring clock change advances a skipped cleanup to the first valid time")

        var bundleReads = 0
        func appBundle() -> String? {
            bundleReads += 1
            return "test.editor"
        }
        let helper = AutoQuitSupport.isStandardWindow(minimized: true, role: "AXLayoutArea", subrole: "AXDialog",
                                                      ownerPID: 42, appPID: 7, bundleIdentifier: appBundle())
        suite.expect(helper == false && bundleReads == 0, "a helper layout area cannot borrow the host's identity")
        let unknown = AutoQuitSupport.isStandardWindow(minimized: true, role: "AXLayoutArea", subrole: "AXDialog",
                                                       ownerPID: nil, appPID: 7, bundleIdentifier: appBundle())
        suite.expect(unknown == nil && bundleReads == 0, "a missing layout owner leaves the quit decision uncertain")

        func row(_ owner: Int, _ id: Int, visible: Bool) -> [String: Any] {
            [kCGWindowOwnerPID as String: owner, kCGWindowNumber as String: id,
             kCGWindowIsOnscreen as String: visible, kCGWindowLayer as String: 0,
             kCGWindowBounds as String: ["Width": 80, "Height": 80]]
        }
        let windows = [row(9, 1, visible: true), row(9, 2, visible: true),
                       row(7, 3, visible: false), row(7, 4, visible: false), row(7, 5, visible: false)]
        var events: [String] = []
        let veto = AutoQuitSupport.windowListHasUserWindow(
            windows, pid: 7, countsEverythingShown: true,
            processDrawsForApp: { events.append("owner \($0)"); return false },
            windowIsMinimized: { events.append("tag \($0)"); return $0 == 5 ? nil : false },
            visibleSpaces: { events.append("spaces"); return [1] },
            windowSpaces: { events.append("window \($0)"); return [1] })
        suite.expect(veto && events == ["owner 9", "tag 3", "spaces", "window 3", "tag 4", "window 4", "tag 5"],
                     "one lookup per helper and one Space snapshot suffice before an unknown tag vetoes quit")

        var queries = 0
        let retained = AutoQuitSupport.windowListHasUserWindow(
            [row(7, 3, visible: false), row(7, 4, visible: false)], pid: 7, countsEverythingShown: false,
            processDrawsForApp: { _ in false }, windowIsMinimized: { _ in false },
            visibleSpaces: { queries += 1; return nil }, windowSpaces: { $0 == 3 ? [] : [2] })
        suite.expect(retained && queries == 1, "an unavailable Space snapshot is cached for the whole check")
    }
}
