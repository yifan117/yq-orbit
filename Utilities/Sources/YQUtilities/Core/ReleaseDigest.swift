// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.
// Modified by YQ Software Solutions, 20 December 2026. Check pending release boundaries before advancing the start.

import Foundation

/// How one change reads in the post-update window. The changelog section the
/// entry sits in decides it.
enum ReleaseChangeKind: Int, CaseIterable, Comparable {
    case new, changed, fixed

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// nil leaves the section out: the summary and credits, and sections that
    /// only restate notes found elsewhere ("Everything from 3.3.3", "Details").
    init?(section title: String) {
        let name = title.trimmingCharacters(in: .whitespaces).lowercased()
        if ["summary", "contributors", "docs", "details", "website", "links"].contains(name)
            || name.hasPrefix("everything from") {
            return nil
        }
        if name.hasPrefix("added") || name.hasSuffix("highlights") || name == "highlight" {
            self = .new
        } else if name == "fixed" || name == "hotfix" || name == "safety and reliability" {
            self = .fixed
        } else {
            self = .changed
        }
    }
}

/// One changelog entry with the features it is about.
struct ReleaseChange: Hashable {
    let text: String
    let kind: ReleaseChangeKind
    let version: String
    /// Empty for a change to the app as a whole.
    let features: [AppFeature]
    /// Names features and also something every person sees, such as the
    /// menu bar panel, so it is not hidden from people without the features.
    var alsoAppWide = false

    var isAppWide: Bool { features.isEmpty || alsoAppWide }

    /// The entry without its closing "Settings → …" path, and that path, so
    /// the window can show where an option lives on a line of its own. A path
    /// inside a sentence stays where it is.
    var parts: (text: String, settingsPath: String?) {
        Self.splitSettingsPath(text)
    }

    static func splitSettingsPath(_ text: String) -> (text: String, settingsPath: String?) {
        guard let start = text.range(of: "Settings →", options: .backwards) else { return (text, nil) }
        let before = text[..<start.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !before.isEmpty, before.hasSuffix(".") else { return (text, nil) }
        var path = text[start.lowerBound...].trimmingCharacters(in: .whitespaces)
        if path.hasSuffix(".") { path.removeLast() }
        return (before, path)
    }
}

/// The changes between two installed versions, from the bundled changelog.
struct ReleaseDigest {
    let previousVersion: String?
    let version: String
    /// Versions whose notes are included, newest first.
    let versions: [String]
    /// The newest summary paragraph among those versions.
    let summary: String?
    /// Newest version first, in changelog order within a version.
    let changes: [ReleaseChange]

    /// Someone who skipped a long run of releases still gets a readable list.
    static let maximumVersions = 10

    /// Versions after `previous` up to and including `current`, newest first.
    /// A stable release restates its betas in short form, so a stable update
    /// reads only stable sections, and a beta update skips a stable section
    /// whose betas it already reads here or read before.
    static func versions(from previous: String, to current: String, among listed: [String]) -> [String] {
        typealias Version = UpdateServiceSupport.SemanticVersion
        guard let floor = Version(raw: previous), let ceiling = Version(raw: current), floor < ceiling
        else { return [] }

        // Index the cores covered by betas before picking stable entries.
        // A stable heading can precede all its beta headings in the file.
        func core(_ value: Version) -> [Int] { [value.major, value.minor, value.patch] }
        var covered = Set<[Int]>()
        if floor.isPrerelease { covered.insert(core(floor)) }
        var unique = Set<String>()
        var options: [(String, Version)] = []
        for name in listed where unique.insert(name).inserted {
            guard let value = Version(raw: name), value > floor, value <= ceiling else { continue }
            if value.isPrerelease {
                guard ceiling.isPrerelease else { continue }
                covered.insert(core(value))
            }
            options.append((name, value))
        }
        if ceiling.isPrerelease {
            options.removeAll { !$0.1.isPrerelease && covered.contains(core($0.1)) }
        }
        options.sort { $0.1 > $1.1 }
        return options.prefix(maximumVersions).map { $0.0 }
    }

    /// `includeUnreleased` adds the changelog's work in progress on top, for
    /// the Developer preview.
    static func make(from previous: String?, to current: String, changelog: String,
                     includeUnreleased: Bool = false) -> ReleaseDigest {
        let lines = changelog.components(separatedBy: .newlines)
        var headers: [(name: String, line: Int)] = []
        for (line, content) in lines.enumerated() where content.hasPrefix("## [") {
            let tail = content.dropFirst(4)
            if let end = tail.firstIndex(of: "]") {
                headers.append((String(tail[..<end]), line))
            }
        }
        let names = headers.map(\.name).filter { $0 != "Unreleased" }
        var selected = previous.map { versions(from: $0, to: current, among: names) } ?? []
        if includeUnreleased { selected.insert("Unreleased", at: 0) }

        var included: [String] = []
        var summary: String?
        var changes: [ReleaseChange] = []
        var seen = Set<String>()
        // Only materialise selected blocks. Duplicate headings resolve to
        // their first occurrence, even when it has no displayable sections.
        for version in selected {
            guard let i = headers.firstIndex(where: { $0.name == version }) else { continue }
            let end = i + 1 == headers.count ? lines.count : headers[i + 1].line
            let block = lines[headers[i].line..<end].joined(separator: "\n")
            let notes = ReleaseNotes.notes(for: version, changelog: block)
            guard !notes.sections.isEmpty else { continue }
            included.append(notes.version)
            if summary == nil,
               let paragraphs = notes.sections.first(where: { $0.title.lowercased() == "summary" })?.paragraphItems,
               !paragraphs.isEmpty {
                summary = paragraphs.joined(separator: "\n\n")
            }
            appendChanges(from: notes, seen: &seen, to: &changes)
        }
        return ReleaseDigest(previousVersion: previous, version: current,
                             versions: included, summary: summary, changes: changes)
    }

    private static func appendChanges(from notes: ReleaseNotes, seen: inout Set<String>,
                                      to changes: inout [ReleaseChange]) {
        func heading(_ section: ReleaseNoteSection) -> String {
            section.title.trimmingCharacters(in: .whitespaces).lowercased()
        }
        let hasDetails = notes.sections.contains {
            let title = heading($0)
            return title.hasPrefix("added") || title == "dynamic island"
        }
        for section in notes.sections {
            let title = heading(section)
            if title.hasPrefix("everything from") { return }
            if hasDetails && (title == "highlight" || title.hasSuffix("highlights")) { continue }
            guard let kind = ReleaseChangeKind(section: title) else { continue }
            for bullet in section.bulletItems where seen.insert(bullet).inserted {
                let matches = ReleaseChangeAliases.features(inBullet: bullet, section: section.title)
                let global = ReleaseChangeAliases.mentionsAppWide(bullet)
                changes.append(ReleaseChange(text: bullet, kind: kind, version: notes.version,
                                             features: matches, alsoAppWide: global))
            }
        }
    }
}

/// When the post-update "What's New" window opens, and which features it
/// introduces as new.
enum WhatsNewInfo {
    /// The version the next window starts after, or nil when nothing waits.
    /// A window still waiting keeps its older starting point across a second
    /// update; a downgrade or reinstall drops it. A new one needs a real
    /// update from a known version, past the last one shown here, so a
    /// restored backup's older version cannot replay what was already seen.
    static func pendingVersion(current: String, previous: String?,
                               seen: String?, pending: String?) -> String? {
        typealias Version = UpdateServiceSupport.SemanticVersion
        guard let end = Version(raw: current) else { return nil }
        // Once queued, the starting release stays fixed through subsequent upgrades.
        if let pending, let queued = Version(raw: pending) { return queued < end ? pending : nil }
        guard let previous, let installed = Version(raw: previous), installed < end else { return nil }
        guard let seen, let shown = Version(raw: seen), installed < shown else { return previous }
        return shown < end ? seen : nil
    }

    /// The later of a stored version and the running one; one that cannot
    /// be read loses.
    static func later(_ stored: String?, _ current: String) -> String {
        typealias Version = UpdateServiceSupport.SemanticVersion
        guard let stored, let old = Version(raw: stored) else { return current }
        guard let new = Version(raw: current) else { return stored }
        return old > new ? stored : current
    }

    /// Every feature that existed when this window began telling new features
    /// apart. Frozen on purpose: a feature added later is new to anyone who
    /// updates from a version that never recorded what it knew.
    static let featuresBeforeTracking: Set<String> = [
        "switcher", "dockPreview", "dockClick", "windowMaximizer", "windowLayout", "autoQuit", "spacesOrder",
        "scrollInverter", "scrollHorizontal", "focusFollowsMouse", "smoothScroll", "linearScroll",
        "mouseAcceleration", "mouseNavigation", "mouseButtonShortcuts", "middleClick", "mouseClickDebounce",
        "keyboardDebounce", "textSnippets", "superKey", "quitWindowProtection",
        "clipboardHistory", "pastePlain", "finderCutPaste", "finderRename", "shelf", "urlCleaner",
        "diskImageInstaller",
        "mixer", "soundOutputSwitcher", "audioPriority", "micMute", "musicBlock",
        "keepAwake", "brightness", "extraBrightness", "bluetoothSleep",
        "quickLauncher", "quickToggles", "colorPicker", "screenOCR", "cleaningMode", "mediaTools",
        "cleaner", "uninstaller", "homebrew", "appUpdates", "screenshot", "cameraPreview", "radialMenu",
        "scratchpad", "commandBar", "screenRecorder", "wallpaper", "killProcess", "portManager",
        "notch", "notchCalendar", "notchNotifications", "notchGestures", "notchTimer", "notchAccessories",
        "notchLyrics", "notchQueue", "notchLiveEqualizer", "notchDownloads", "notchAgents", "notchWatch",
        "notchMascot",
        "monitorCPU", "monitorGPU", "monitorMemory", "monitorNetwork", "monitorDisk", "monitorPower",
        "connectedDevices", "fanControl",
    ]

    /// What to store once the window is done: every feature this version has.
    static var knownFeaturesValue: String {
        AppFeature.allCases.map(\.rawValue).joined(separator: ",")
    }

    /// Features this version added since the stored list, in catalog order.
    static func newFeatures(known: String?, isSupported: (AppFeature) -> Bool) -> [AppFeature] {
        let names = known.map { Set($0.split(separator: ",").map(String.init)) } ?? featuresBeforeTracking
        return AppFeature.allCases.filter { !names.contains($0.rawValue) && isSupported($0) }
    }
}
