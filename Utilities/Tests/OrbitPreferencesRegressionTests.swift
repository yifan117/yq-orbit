// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitPreferencesRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Backup = SettingsBackupSupport
        suite.expect(Backup.command(in: [Backup.importFlag, Backup.exportFlag]) == .conflictingFlags,
                     "Conflicting commands take precedence over a missing path")
        let invalid: [String: Any] = [
            DefaultsKey.appVolumes: ["first": 0.5, "second": true] as [String: Any],
            DefaultsKey.appVolumesArePositions: true,
            DefaultsKey.onboardingStep: 1.0,
            DefaultsKey.hasOnboarded: true
        ]
        let filtered = Backup.configOverrides(from: invalid)
        suite.expect(Set(filtered.keys) == [DefaultsKey.hasOnboarded],
                     "A damaged volume group loses its unit and levels together, and a floating step is invalid")
        let key = DefaultsKey.screenshotWatermarkStyle
        suite.expect(Backup.matchesPortableValue(#"{"x":2,"y":1}"#, local: #"{"y":1,"x":2}"#, key: key),
                     "Portable JSON objects compare by value")
        suite.expect(!Backup.matchesPortableValue("bad", local: "worse", key: key),
                     "Two failed decodes are not an equal portable value")
        let paths = Backup.portableSettings([DefaultsKey.windowLayoutIgnoredApps: ["/private/tool"],
                                             DefaultsKey.switcherPreviewExcludedApps: ["/bin/tool", "org.example"]])
        suite.expect(paths[DefaultsKey.windowLayoutIgnoredApps] as? [String] == []
                     && paths[DefaultsKey.switcherPreviewExcludedApps] as? [String] == ["org.example"],
                     "Removing local paths preserves explicit empty selections")
        suite.expect(Defaults.sanitizedPanelItemOrder("b,b,x,c", defaultOrder: ["a", "b", "a", "c"])
                     == ["b", "c", "a"], "Panel order consumes each allowed identifier once")
        suite.expect(Defaults.sanitizedMenuBarMetricOrder("gpuTemperature,temperature,cpu")
            .prefix(4).elementsEqual(["gpuTemperature", "cpuTemperature", "batteryTemperature", "cpu"]),
                     "An explicit metric keeps its position when expanding legacy temperature")
        suite.expect(Defaults.sanitizedDiskExclusionList([" Work ", "work", "DATA", "data"]) == ["Work", "DATA"],
                     "Disk exclusions retain the first spelling")

        for mask in 0..<16 {
            let flags = GlobalShortcutModifiers(rawValue: mask)
            suite.expect(GlobalShortcutModifiers(cgFlags: flags.cgFlags) == flags,
                         "Modifier mask \(mask) round trips through event flags")
        }
        var recorder = ModifierShortcutRecording()
        _ = recorder.flagsChanged([.control, .option])
        _ = recorder.flagsChanged([.shift, .command])
        suite.expect(recorder.flagsChanged([]) == [.control, .option], "Equal-sized chords keep the first peak")
        _ = recorder.flagsChanged(.shift)
        recorder.keyPressed()
        _ = recorder.flagsChanged(.command)
        suite.expect(recorder.flagsChanged([]) == nil, "A key cancels the whole chord until release")
        _ = recorder.flagsChanged(.command)
        suite.expect(recorder.flagsChanged([]) == .command, "Release rearms modifier recording")

        let id = FinderNewFileKind.text.itemID
        let collision = FinderNewFileItem(id: id, title: "Custom")
        var builtIn = FinderNewFileItem.defaults(nil)[0]
        builtIn.title = "Note"
        let rows = FinderNewFileItem.items(FinderNewFileItem.encode([collision, builtIn, builtIn]))
        suite.expect(rows.first == builtIn && rows.count == FinderNewFileKind.allCases.count,
                     "A custom row cannot reserve a built-in ID or suppress missing defaults")
        let now = Date(timeIntervalSinceReferenceDate: 1234)
        let request = FinderNewFileRequest(choosingDirectoryFor: id, id: id, createdAt: now)
        suite.expect(request.isValid(now: now.addingTimeInterval(-2))
                     && request.isValid(now: now.addingTimeInterval(60))
                     && !request.isValid(now: now.addingTimeInterval(61)),
                     "Finder requests accept both time boundaries")
        let log = "## [Unreleased]\nDraft\n## [dev] - now\nIntro\n### Links\n- hidden\n### Added\n- [Item](url)\n  extra\n## [bad"
        let notes = ReleaseNotes.notes(for: "dev", changelog: log)
        suite.expect(notes.date == "now" && notes.sections.map(\.title) == ["Summary", "Added"]
                     && notes.sections.last?.bulletItems == ["Item extra"],
                     "Exact release wins over draft and malformed headings stop continuations")
        suite.expect(AppLanguage.systemLanguage(for: "zh_Hant_HK") == .zhHK
                     && AppLanguage.systemLanguage(for: "zh-Hans-HK") == .zhHans,
                     "Chinese script takes precedence over the final region")
        let active = AppFeature.activeFeatures(using: .filesAndFolders,
                                              isAvailable: { $0 == .notchDownloads || $0 == .notch },
                                              boolFor: { _ in true }, stringFor: { _ in "downloads" },
                                              dataFor: { _ in Data() })
        suite.expect(!active.contains(.notchDownloads), "A hidden Downloads module ignores its bookmark")
    }
}
