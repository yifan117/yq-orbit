// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Added battery and lid policy regression tests.

import Foundation

enum OrbitPowerRegressionTests {
    static func run(_ suite: TestSuite) {
        powerReadings(suite)
        timeEstimates(suite)
        dimming(suite)
        lidSleep(suite)
    }

    private static func powerReadings(_ suite: TestSuite) {
        // Each row describes the same sample with and without a reported battery.
        let readings: [(Bool, Bool, BatteryPowerSupport.State, BatteryPowerSupport.State)] = [
            (false, false, .onBattery, .unavailable),
            (false, true, .externalPower, .externalPower),
            (true, false, .charging, .charging),
            (true, true, .charging, .charging)
        ]
        for (charging, adapter, present, absent) in readings {
            for hasBattery in [true, false] {
                let state = BatteryPowerSupport.state(isCharging: charging, externalConnected: adapter,
                                                       hasBattery: hasBattery)
                suite.expect(state == (hasBattery ? present : absent),
                             "power state for charging=\(charging), adapter=\(adapter), battery=\(hasBattery)")
            }
            let time = BatteryTimeSupport.remainingSeconds(timeToEmptyMinutes: 1,
                                                           externalConnected: adapter, isCharging: charging)
            suite.expect(time == (present == .onBattery ? 60 : nil), "only battery power has a countdown")
            for (percent, level) in [(Int.min, 0), (9, 0), (10, 25), (34, 25), (35, 50),
                                     (59, 50), (60, 75), (84, 75), (85, 100), (Int.max, 100)] {
                let symbol = BatteryPowerSupport.menuBarSymbol(percent: percent, isCharging: charging,
                                                                externalConnected: adapter)
                let expected = present == .onBattery ? "battery.\(level)" : "battery.100.bolt"
                suite.expect(symbol == expected, "symbol for \(present) at \(percent)%")
            }
        }
    }

    private static func timeEstimates(_ suite: TestSuite) {
        let estimates: [(Int?, TimeInterval?)] = [
            (nil, nil), (.min, nil), (0, nil), (10_079, 604_740), (10_080, nil), (.max, nil)
        ]
        for (minutes, expected) in estimates {
            let seconds = BatteryTimeSupport.remainingSeconds(timeToEmptyMinutes: minutes,
                                                              externalConnected: false, isCharging: false)
            suite.expect(seconds == expected, "reject missing estimates and durations outside the first week")
        }

        let displays: [(TimeInterval, String?)] = [
            (.leastNonzeroMagnitude, "0h 1m"), (120.nextDown, "0h 1m"), (120, "0h 2m"),
            (3600.nextDown, "0h 59m"), (604_800, "168h 0m"), (0, nil), (-1, nil),
            (.nan, nil), (.infinity, nil), (-.infinity, nil), (Double(Int.max) * 60, nil)
        ]
        for (seconds, expected) in displays {
            suite.expect(BatteryTimeSupport.formatted(seconds: seconds) == expected,
                         "battery time label for \(seconds) seconds")
        }
    }

    private static func dimming(_ suite: TestSuite) {
        let unusable: [Double?] = [nil, -1, -.infinity, .nan, 0, -0.0]
        for reading in unusable {
            suite.expect(LidDimmingSupport.lidClosed(currentBrightness: reading) == .none,
                         "an unlit or unreadable screen must not replace the saved brightness")
        }
        for level in [Double.leastNonzeroMagnitude, 0.625, 1.25] {
            suite.expect(LidDimmingSupport.lidClosed(currentBrightness: level) == .dim(save: level),
                         "dimming remembers the exact level")
            suite.expect(LidDimmingSupport.restoring(saved: level) == .restore(level),
                         "restoration preserves the saved level")
        }
        suite.expect(LidDimmingSupport.restoring(saved: nil) == .none, "no restoration is pending")
        suite.expect(LidDimmingSupport.restoring(saved: 0) == .restore(0), "a saved zero is still a value")
    }

    private static func lidSleep(_ suite: TestSuite) {
        let reports: [(String, Bool)] = [
            ("SleepDisabled 0\nSleepDisabled\t1", true), ("SleepDisabled\r\n 1", true),
            ("SleepDisabled\u{a0}1", true), ("SleepDisabled1", false),
            ("sleepdisabled 1", false), ("SleepDisabled = 1", false), ("SleepDisabled 01", false),
            ("SleepDisabled 1\u{301}", false), ("SleepDisabled 1\u{301} SleepDisabled 1", true),
            // Preserve the existing substring match even in a nonstandard report.
            ("prefixSleepDisabled 10", true)
        ]
        for (report, expected) in reports {
            suite.expect(SudoersSupport.sleepDisabled(inPmsetOutput: report) == expected,
                         "pmset flag in \(report.debugDescription)")
        }
        let commands = "/usr/bin/pmset disablesleep 1, /usr/bin/pmset disablesleep 0"
        for uid in [uid_t.min, uid_t.max] {
            suite.expect(SudoersSupport.clamshellRule(uid: uid) == "#\(uid) ALL=(root) NOPASSWD: \(commands)",
                         "only the two fixed lid commands are granted to UID \(uid)")
        }
    }
}
