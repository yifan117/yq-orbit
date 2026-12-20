// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitFoundationRegressionTests {
    static func run(_ suite: TestSuite) {
        releaseMatching(suite)
        colours(suite)
        keyboard(suite)
        statusItem(suite)
        suite.expect(NotchDecorativeClock.swing(-2.75) == NotchDecorativeClock.swing(1.25),
                     "a negative half-cycle offset repeats on the same two-step period")
    }

    private static func releaseMatching(_ suite: TestSuite) {
        typealias Aliases = ReleaseChangeAliases
        suite.expect(Aliases.features(inBullet: "Wheel notch, timer, Activity Monitor", section: "Fixed").isEmpty,
                     "an ignored notch does not establish island context")
        suite.expect(Aliases.features(inBullet: "CPU and GPU temperatures", section: "System monitor")
                        == [.monitorCPU, .monitorGPU],
                     "a shared alias expands both features and suppresses the broader family")
        suite.expect(Aliases.features(inBullet: "éWatch WatchⅣ watch", section: "Changed").isEmpty,
                     "Unicode letters and numbers prevent whole-word matches, and case matters")
        suite.expect(Aliases.features(inBullet: "Calendar, timer and Command Bar", section: "Dynamic Island")
                        == [.notch, .notchCalendar, .notchTimer],
                     "island context applies across the section and excludes outside tools")
        suite.expect(Aliases.mentionsAppWide("A SETTINGS WINDOW.") && !Aliases.mentionsAppWide("settings windows"),
                     "app-wide aliases accept case changes and require a word boundary")

        let listed = ["1.4.0", "1.3.0", "1.2.0", "1.4.0-beta.1", "1.3.0", "1.5.0-beta.1"]
        suite.expect(ReleaseDigest.versions(from: "1.2.0-beta.2", to: "1.5.0-beta.1", among: listed)
                        == ["1.5.0-beta.1", "1.4.0-beta.1", "1.3.0"],
                     "a later beta listing suppresses the stable recap even when the stable heading came first")
        let log = """
        ## [1.1.0]
        ### Fixed
        - Camera preview.
        ### Everything from 1.0.0
        - Older change.
        ## [1.1.0]
        ### Added
        - Duplicate heading.
        ## [1.0.0]
        ### Summary
        Earlier overview.
        ### Changed
        - Camera preview.
        - Disk usage.
        """
        let digest = ReleaseDigest.make(from: "0.9.0", to: "1.1.0", changelog: log)
        suite.expect(digest.summary == "Earlier overview." && digest.changes.map(\.text) == ["Camera preview.", "Disk usage."]
                        && digest.changes.first?.kind == .fixed,
                     "only the first block and newest copy count, with the latest available summary")
    }

    private static func colours(_ suite: TestSuite) {
        suite.expect(ColorValue(text: "#1F83") == ColorValue(text: "#11FF8833"),
                     "short hex expands each channel including opacity")
        suite.expect(ColorValue(text: "hsla(-120deg / 100% 50%,25%)") == ColorValue(red: 0, green: 0, blue: 1, alpha: 0.25),
                     "negative hue wraps and CSS accepts mixed separators")
        suite.expect(ColorValue(text: "RgB(100% / 127.5,0 / 25%)") == ColorValue(red: 1, green: 0.5, blue: 0, alpha: 0.25),
                     "per-channel scales are independent")
        for invalid in ["#1x2", "rgb(256 0 0)", "hsl(inf 0% 0%)", "rgba(1, 2, 3, nan)",
                        "Color(green: 0, red: 1, blue: 0)", "Color(red: 1, green: 0, blue: 0, opacity: 90%)"] {
            suite.expect(ColorValue(text: invalid) == nil, "reject invalid colour \(invalid)")
        }
        for byte in 0...255 {
            let text = ColorValue.string(red: 1, green: 0, blue: 0, alpha: Double(byte) / 255, format: .rgb)
            let restored = ColorValue(text: text).map { Int(($0.alpha * 255).rounded()) }
            suite.expect(restored == byte, "CSS preserves alpha byte \(byte)")
        }
    }

    private static func keyboard(_ suite: TestSuite) {
        typealias Source = InputSourceSelection.Snapshot
        let input = [Source(id: "shared", isLayout: false, isASCIICapable: true),
                     Source(id: "first", isLayout: true, isASCIICapable: true),
                     Source(id: "shared", isLayout: true, isASCIICapable: true)]
        suite.expect(InputSourceSelection.asciiLayoutID(currentID: "shared", snapshots: input) == "first",
                     "the first matching source decides whether the active ID needs switching")
        suite.expect(InputSourceSelection.asciiLayoutID(currentID: "first", snapshots: input) == nil,
                     "the active ASCII layout is never borrowed again")
        for bits in 0..<16 {
            for modifier in QuitProtectionExtraModifier.allCases {
                let expected = modifier == .control ? 3 : (modifier == .option ? 5 : 9)
                let matches = QuitProtectionSupport.isExtraShortcut(
                    keyCharacter: "w", keyCode: 13, commandLabel: "Q",
                    command: bits & 1 != 0, control: bits & 2 != 0, option: bits & 4 != 0,
                    shift: bits & 8 != 0, shortcut: .quit, extraModifier: modifier)
                suite.expect(matches == (bits == expected), "only Command and exactly \(modifier) qualify for \(bits)")
            }
        }
        let row = LiveSystemShortcut(id: 1, keyCode: 12, flags: [.maskCommand, .maskSecondaryFn], enabled: true)
        suite.expect(!QuitProtectionSupport.opensNativeSwitcher(keyCode: 12, flags: .maskCommand, entries: [row])
                        && QuitProtectionSupport.opensNativeSwitcher(keyCode: 12, flags: [.maskCommand, .maskSecondaryFn],
                                                                    entries: [row]),
                     "a remapped switcher shortcut keeps its Fn requirement")
    }

    private static func statusItem(_ suite: TestSuite) {
        let location = ["bundle": ["_0": "test.utility"]]
        let missing: [String: Any] = ["location": location]
        let allowed: [String: Any] = ["location": location, "isAllowed": true]
        let records: [Any] = [0, location, missing, allowed]
        suite.expect(MenuBarAllowanceSupport.allowance(forBundleID: "test.utility", trackedApplications: records) == .unknown,
                     "a later flag never overrides a first matching record without one")
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: [location, allowed] as [Any],
                                                          format: .binary, options: 0)
            let outer = try PropertyListSerialization.data(fromPropertyList: ["trackedApplications": data],
                                                           format: .xml, options: 0)
            suite.expect(MenuBarAllowanceSupport.allowance(forBundleID: "test.utility", groupContainerPlist: outer) == .allowed,
                         "the nested binary list accepts bare markers before records")
        } catch { suite.expect(false, "could not encode synthetic allowance data") }
        let sender = ReopenRequestSupport.Sender(bundleIdentifier: "COM.APPLE.WORKFLOWKIT",
                                                  executablePath: nil, isApplication: true)
        suite.expect(!ReopenRequestSupport.isPersonOpeningApp(sender), "Apple automation identity is case insensitive")
    }
}
