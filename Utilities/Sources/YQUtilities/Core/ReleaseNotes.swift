// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Share changelog boundaries and parse each section independently.

import Foundation

struct ReleaseNotes {
    let version: String
    let date: String?
    let sections: [ReleaseNoteSection]

    static var current: ReleaseNotes {
        let direct = notes(for: AppInfo.version)
        if !direct.sections.isEmpty { return direct }
        let unreleased = notes(for: "Unreleased")
        if !unreleased.sections.isEmpty { return unreleased }
        return direct
    }

    static func notes(for version: String, changelog: String? = bundledChangelog()) -> ReleaseNotes {
        guard let changelog,
              let parsed = parse(version: version, changelog: changelog) else {
            return ReleaseNotes(version: version, date: nil, sections: [])
        }
        return parsed
    }

    /// Every version listed in the changelog, in document order (newest first).
    /// Used to surface the releases a user skipped between updates.
    static func allVersions(changelog: String? = bundledChangelog()) -> [String] {
        guard let changelog else { return [] }
        return changelog
            .components(separatedBy: .newlines)
            .compactMap { header(in: $0)?.version }
            .filter { $0 != "Unreleased" }
    }

    /// Raw markdown body of a version's changelog section (everything between its
    /// `## [version]` header and the next one), so the Developer build can feed
    /// the update preview real notes. Empty when the version is absent.
    static func rawNotes(for version: String, changelog: String? = bundledChangelog()) -> String {
        guard let changelog else { return "" }
        let fallback = version == "dev" || version == AppInfo.version
        return entry(for: version, in: changelog, fallback: fallback)?
            .lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func inAppUpdateNotes(from releaseBody: String?) -> String? {
        guard let releaseBody else { return nil }
        let lines = releaseBody
            .components(separatedBy: .newlines)
            .filter { !isDistributionFooter($0) }
        let cleaned = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    static func bundledChangelog() -> String? {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private struct Entry {
        let version: String
        let date: String?
        let lines: ArraySlice<String>
    }

    private static func entry(for version: String, in document: String, fallback: Bool = false) -> Entry? {
        let lines = document.components(separatedBy: .newlines)
        var draft: Entry?
        for (offset, line) in lines.enumerated() {
            guard let heading = header(in: line) else { continue }
            let exact = heading.version == version
            guard exact || (fallback && draft == nil && heading.version == "Unreleased") else { continue }
            let body = lines.dropFirst(offset + 1).prefix { !$0.hasPrefix("## [") }
            let match = Entry(version: heading.version, date: heading.date, lines: body)
            if exact { return match }
            draft = match
        }
        return draft
    }

    private static func parse(version: String, changelog: String) -> ReleaseNotes? {
        guard let match = entry(for: version, in: changelog) else { return nil }
        var sections = [ReleaseNoteSection]()
        var remaining = match.lines
        var title = ""
        while !remaining.isEmpty {
            let lines = remaining.prefix { !$0.hasPrefix("### ") }
            if shouldDisplaySection(title), let section = section(title, lines: lines) {
                sections.append(section)
            }
            remaining = remaining.dropFirst(lines.count)
            guard let next = remaining.popFirst() else { break }
            title = next.dropFirst(4).trimmingCharacters(in: .whitespaces)
        }
        return ReleaseNotes(version: match.version, date: match.date, sections: sections)
    }

    private static func section(_ heading: String, lines: ArraySlice<String>) -> ReleaseNoteSection? {
        var title = heading
        var items = [ReleaseNoteItem]()
        var prose = ""
        // The final blank terminates any paragraph still open at the end.
        for raw in lines + [""] {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let item: ReleaseNoteItem?
            if line.hasPrefix("- ") {
                item = .bullet(clean(String(line.dropFirst(2))))
            } else {
                item = image(in: line).map(ReleaseNoteItem.image)
            }
            if item == nil && !line.isEmpty {
                if raw.hasPrefix("  "), case let .bullet(previous)? = items.last {
                    items[items.count - 1] = .bullet(previous + " " + clean(line))
                } else {
                    if title.isEmpty { title = "Summary" }
                    if !prose.isEmpty { prose += " " }
                    prose += line
                }
                continue
            }
            if !prose.isEmpty {
                let text = clean(prose)
                if !text.isEmpty { items.append(.paragraph(text)) }
                prose = ""
            }
            if let item { items.append(item) }
        }
        return items.isEmpty ? nil : ReleaseNoteSection(title: title, items: items)
    }

    private static func header(in line: String) -> (version: String, date: String?)? {
        guard line.hasPrefix("## [") else { return nil }
        let fields = line.dropFirst(4).split(separator: "]", maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2 else { return nil }
        let suffix = fields[1]
        let date = suffix.range(of: " - ").map { suffix[$0.upperBound...].trimmingCharacters(in: .whitespaces) }
        return (String(fields[0]), date)
    }

    private static func clean(_ text: String) -> String {
        var result = text
        while let labelStart = result.range(of: "["),
              let labelEnd = result[labelStart.upperBound...].range(of: "]"),
              let linkStart = result[labelEnd.upperBound...].range(of: "("),
              linkStart.lowerBound == labelEnd.upperBound,
              let linkEnd = result[linkStart.upperBound...].range(of: ")") {
            let label = String(result[labelStart.upperBound..<labelEnd.lowerBound])
            result.replaceSubrange(labelStart.lowerBound..<linkEnd.upperBound, with: label)
        }
        return result.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func image(in line: String) -> ReleaseNoteImage? {
        guard line.hasPrefix("![") else { return nil }
        let label = line.dropFirst(2).prefix { $0 != "]" }
        let rest = line.dropFirst(2 + label.count)
        guard rest.hasPrefix("](") else { return nil }
        let path = rest.dropFirst(2).prefix { $0 != ")" }
        guard !path.isEmpty, path.endIndex != rest.endIndex else { return nil }
        return ReleaseNoteImage(alt: String(label), path: String(path))
    }

    private static func shouldDisplaySection(_ title: String) -> Bool {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized != "website" && normalized != "links"
    }

    private static func isDistributionFooter(_ line: String) -> Bool {
        let normalized = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized == "Signed with an Apple Developer ID and notarized by Apple, so it downloads and opens normally. Requires macOS 14 or later. Open the .dmg below and drag YQUtilities to Applications."
    }
}

struct ReleaseNoteSection {
    let title: String
    let items: [ReleaseNoteItem]

    var bulletItems: [String] {
        items.compactMap {
            if case let .bullet(text) = $0 { return text }
            return nil
        }
    }

    var paragraphItems: [String] {
        items.compactMap {
            if case let .paragraph(text) = $0 { return text }
            return nil
        }
    }
}

enum ReleaseNoteItem: Equatable {
    case paragraph(String)
    case bullet(String)
    case image(ReleaseNoteImage)
}

struct ReleaseNoteImage: Equatable {
    let alt: String
    let path: String
}
