// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Resolve date components independently and clamp editor offsets by bounded indexing.
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

/// One text snippet: typing the trigger inserts the replacement. Stored as
/// JSON in defaults; ids and raw values are persisted, so keep them stable.
struct TextSnippet: Codable, Identifiable, Equatable {
    /// When the replacement fires relative to the trigger.
    enum Expansion: String, Codable, CaseIterable {
        /// The moment the last trigger character is typed.
        case immediate
        /// Only when space, Tab or Return follows the trigger (the delimiter
        /// itself is kept, typed after the replacement).
        case afterDelimiter
    }

    var id = UUID()
    var name = ""
    var trigger = ""
    var replacement = ""
    var expansion = Expansion.afterDelimiter
    var enabled = true
    var ignoresCase = false
    /// Plain folder name for the library; empty means no folder. Folders are
    /// derived from the snippets themselves, so there is no folder entity to
    /// migrate or orphan.
    var folder = ""
    var showsInLibrary = true

    enum CodingKeys: String, CodingKey {
        case id, name, trigger, replacement, expansion, enabled, ignoresCase, folder, showsInLibrary
    }
}

extension TextSnippet {
    /// Snippets stored before an option existed have no key for it; each one
    /// falls back to the behavior of its day (exact matching, no folder,
    /// visible in the library).
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // Require every field from the original format. Later additions
        // inherit the model defaults when a legacy row omits them.
        try self.init(id: values.decode(UUID.self, forKey: .id),
                      name: values.decode(String.self, forKey: .name),
                      trigger: values.decode(String.self, forKey: .trigger),
                      replacement: values.decode(String.self, forKey: .replacement),
                      expansion: values.decode(Expansion.self, forKey: .expansion),
                      enabled: values.decode(Bool.self, forKey: .enabled))
        ignoresCase = try values.decodeIfPresent(Bool.self, forKey: .ignoresCase) ?? ignoresCase
        folder = try values.decodeIfPresent(String.self, forKey: .folder) ?? folder
        showsInLibrary = try values.decodeIfPresent(Bool.self, forKey: .showsInLibrary) ?? showsInLibrary
    }
}

/// The pure half of the snippets engine: buffer bookkeeping, trigger
/// matching and variable expansion, all deterministic and injectable so the
/// harness can pin the behavior down.
enum TextSnippetSupport {
    /// Keystrokes the buffer remembers; longer triggers cannot match.
    static let bufferLimit = 64
    static let maxTriggerLength = 40

    /// Characters that fire an afterDelimiter snippet.
    static let delimiters: Set<Character> = [" ", "\t", "\r", "\n"]

    static let systemSoundsPath = "/System/Library/Sounds"

    /// The file behind a name from `alertSoundNames`: the same directory the
    /// picker was listed from, so what it offers is what plays.
    static func soundFileURL(for name: String) -> URL {
        URL(fileURLWithPath: systemSoundsPath)
            .appendingPathComponent(name)
            .appendingPathExtension("aiff")
    }

    /// The classic macOS alert sounds, used when the sounds directory
    /// cannot be read.
    static let fallbackAlertSoundNames = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse",
        "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"
    ]

    /// The sound names among `entries` (a directory listing), sorted for a
    /// stable picker order. Falls back rather than returning nothing: an
    /// empty picker would leave the preference unsettable.
    static func alertSoundNames(from entries: [String]) -> [String] {
        let names = entries
            .filter { $0.lowercased().hasSuffix(".aiff") }
            .map { String($0.dropLast(".aiff".count)) }
            .sorted()
        return names.isEmpty ? fallbackAlertSoundNames : names
    }

    /// The alert sounds the picker offers. Read from the directory rather
    /// than hardcoded so a sound macOS adds shows up on its own.
    static let alertSoundNames: [String] = alertSoundNames(
        from: (try? FileManager.default.contentsOfDirectory(atPath: systemSoundsPath)) ?? [])

    /// The sound to actually use for a stored preference. A name saved on
    /// another Mac, or one this macOS no longer ships, would otherwise
    /// leave the picker blank and the expansion silent while the toggle
    /// still reads on.
    static func resolvedSoundName(stored: String?,
                                  available: [String] = alertSoundNames,
                                  fallback: String = Defaults.defaultSnippetSoundName) -> String? {
        if let stored, available.contains(stored) { return stored }
        if available.contains(fallback) { return fallback }
        return available.first
    }

    /// Triggers cannot contain whitespace (the buffer resets on it) and stay
    /// within a sane length.
    static func sanitizedTrigger(_ raw: String) -> String {
        String(raw.filter { !$0.isWhitespace }.prefix(maxTriggerLength))
    }

    /// The typing buffer after one insertion. Anything beyond the limit
    /// slides off the front; the buffer only ever needs to hold the longest
    /// possible trigger.
    static func bufferAppending(_ buffer: String, typed: String) -> String {
        let next = buffer + typed
        return String(next.suffix(bufferLimit))
    }

    /// Prefer the longest completed suffix, keeping the first stored snippet
    /// on a tie. Visibility only affects the library.
    static func match(buffer: String,
                      expansion: TextSnippet.Expansion,
                      snippets: [TextSnippet]) -> TextSnippet? {
        var longest = 0
        var winner: TextSnippet?
        for candidate in snippets where candidate.enabled && candidate.expansion == expansion {
            let width = candidate.trigger.count
            guard width > longest,
                  completes(buffer, trigger: candidate.trigger, ignoresCase: candidate.ignoresCase)
            else { continue }
            longest = width
            winner = candidate
        }
        return winner
    }

    /// Take the suffix before case folding. A fold can change the number of
    /// characters, but backspaces must never reach beyond the typed suffix.
    static func completes(_ buffer: String, trigger: String, ignoresCase: Bool) -> Bool {
        if !ignoresCase { return buffer.hasSuffix(trigger) }
        guard let start = buffer.index(buffer.endIndex, offsetBy: -trigger.count,
                                       limitedBy: buffer.startIndex) else { return false }
        return String(buffer[start...]).caseInsensitiveCompare(trigger) == .orderedSame
    }

    /// The part of `trigger` the expansion's backspaces clear, as it was
    /// typed: the end of `buffer` that completed it, less `swallowed`, the key
    /// that completed an immediate trigger and never reached the field. The
    /// stored trigger can differ in case, or in Unicode normalization when it
    /// was pasted in, and so in UTF-16 length.
    static func typedTrigger(_ trigger: String, buffer: String, swallowed: String = "") -> String {
        String(buffer.suffix(trigger.count).dropLast(swallowed.count))
    }

    /// The snippet `buffer` just completed, with the backspaces that clear
    /// its trigger and the text they clear, both decided by `swallowed` in
    /// one place: the key that completed an immediate trigger, or "" after a
    /// delimiter, which never enters the buffer.
    static func expansionMatch(buffer: String,
                               expansion: TextSnippet.Expansion,
                               snippets: [TextSnippet],
                               swallowed: String)
        -> (snippet: TextSnippet, deleteCount: Int, typedTrigger: String)? {
        guard let snippet = match(buffer: buffer, expansion: expansion, snippets: snippets) else { return nil }
        let typed = typedTrigger(snippet.trigger, buffer: buffer, swallowed: swallowed)
        return (snippet, typed.count, typed)
    }

    /// The one variable whose value comes from somewhere that can hang: the
    /// general pasteboard may hold content an app renders only on demand, and
    /// an app that stops answering never answers. Both expansion paths ask
    /// this first, so a replacement without the variable pays nothing.
    static func needsClipboard(_ replacement: String) -> Bool {
        replacement.contains("{{clipboard}}")
    }

    static func requiresPaste(_ text: String) -> Bool {
        text.contains(where: \.isNewline)
    }

    static func pastePayload(text: String, trailingText: String) -> String {
        text + trailingText.replacingOccurrences(of: "\r", with: "\n")
    }

    /// The backspaces that clear the `deleteCount` characters of a trigger,
    /// `typed`, from the focused text. A field that completes as you type
    /// shows the rest selected after the caret: a browser's address bar turns
    /// "gitgra" into "gitgra[ph]". The first backspace then removes only that
    /// selection, so it takes one more, or the trigger keeps its first
    /// character (issue #1377). Only a selection that starts after the
    /// trigger and runs to the end of the text counts, measured in the UTF-16
    /// units Accessibility counts in. A selection elsewhere is not where the
    /// backspaces land: a terminal can keep one in its scrollback while you
    /// type at the prompt.
    ///
    /// Such a selection is then checked against `textBefore`, the field's
    /// text in the range right before it, which has to be the typed trigger:
    /// keys can go to a launcher's panel that never activates its app, while
    /// the field asked belongs to the app behind it. Compared without case,
    /// since a field can capitalize what was typed. A field that does not say,
    /// or does not answer in time, keeps the plain count: the extra backspace
    /// would otherwise go out unchecked exactly when an app is slow. Without
    /// `typed` there is nothing to check, so no selection counts.
    static func triggerDeleteCount(_ deleteCount: Int,
                                   typed: String,
                                   focusedSelection: (range: NSRange, textLength: Int)?,
                                   textBefore: (NSRange) -> String?) -> Int {
        guard deleteCount > 0, deleteCount < Int.max, !typed.isEmpty,
              let (selection, length) = focusedSelection else { return deleteCount }
        let width = typed.utf16.count
        // Subtract only after validating the bounds. An invalid AX range
        // (including NSNotFound) must not overflow or prompt a text read.
        guard selection.location >= width, selection.location < length,
              selection.length == length - selection.location else { return deleteCount }
        let preceding = NSRange(location: selection.location - width, length: width)
        guard textBefore(preceding)?.caseInsensitiveCompare(typed) == .orderedSame else { return deleteCount }
        return deleteCount + 1
    }

    static func expand(_ replacement: String,
                       date: Date,
                       clipboard: String?,
                       locale: Locale = .current) -> String {
        guard replacement.contains("{{") else { return replacement }
        // Resolve built-ins first, including when embedded in a custom pattern.
        func styled(_ dateStyle: DateFormatter.Style, _ timeStyle: DateFormatter.Style) -> String {
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.dateStyle = dateStyle
            formatter.timeStyle = timeStyle
            return formatter.string(from: date)
        }
        lazy var day = styled(.medium, .none)
        lazy var clock = styled(.none, .short)
        var source = replacement
        for kind in DateVariableKind.allCases {
            let marker = "{{\(kind.rawValue)}}"
            guard source.contains(marker) else { continue }
            let value: String
            switch kind {
            case .date: value = day
            case .time: value = clock
            case .datetime: value = day + " " + clock
            }
            source = source.replacingOccurrences(of: marker, with: value)
        }

        var output = ""
        var cursor = source.startIndex
        lazy var formatter = DateFormatter()
        while let token = DateToken.next(in: source, from: cursor) {
            output += source[cursor..<token.range.lowerBound]
            output += formatted(date, pattern: token.pattern, zone: token.identifier,
                                locale: locale, using: formatter)
            cursor = token.range.upperBound
        }
        output += source[cursor...]
        // Insert the clipboard only after all parsing. Its contents are literal.
        return output.replacingOccurrences(of: "{{clipboard}}", with: clipboard ?? "")
    }

    private static func formatted(_ date: Date, pattern: String, zone: String?,
                                  locale: Locale, using formatter: DateFormatter) -> String {
        formatter.locale = locale
        formatter.dateFormat = pattern
        formatter.timeZone = zone.flatMap { TimeZone(identifier: $0) }
        return formatter.string(from: date)
    }

    /// Both editor hit testing and expansion use the same source ranges.
    private struct DateToken {
        let range: Range<String.Index>
        let kind: DateVariableKind
        let pattern: String
        let identifier: String?

        static func next(in text: String, from cursor: String.Index) -> DateToken? {
            var remaining = text[cursor...]
            while let open = remaining.range(of: "{{"),
                  let close = remaining[open.upperBound...].range(of: "}}") {
                // A malformed opening may precede a valid token. Reuse the
                // same closing braces while trying later openings inside it.
                var start = open
                while true {
                    let body = text[start.upperBound..<close.lowerBound]
                    if let token = DateToken(body, range: start.lowerBound..<close.upperBound) {
                        return token
                    }
                    guard let nested = body.range(of: "{{") else { break }
                    start = nested
                }
                remaining = remaining[close.upperBound...]
            }
            return nil
        }

        private init?(_ body: Substring, range: Range<String.Index>) {
            let name = body.prefix { $0 != ":" && $0 != "-" && $0 != "{" }
            guard let kind = DateVariableKind(rawValue: String(name)) else { return nil }
            var suffix = body[name.endIndex...]
            if suffix.hasPrefix("-tz(") {
                suffix = suffix.dropFirst(4)
                // A new opening brace cannot be part of a zone name. Stop
                // there so unfinished zone headers do not rescan later tags.
                guard let end = suffix.firstIndex(where: { $0 == ")" || $0 == "{" }),
                      suffix[end] == ")" else { return nil }
                let zone = String(suffix[..<end])
                guard TimeZone(identifier: zone) != nil else { return nil }
                identifier = zone
                suffix = suffix[suffix.index(after: end)...]
            } else {
                identifier = nil
            }
            guard suffix.first == ":", !suffix.dropFirst().isEmpty else { return nil }
            self.range = range
            self.kind = kind
            pattern = String(suffix.dropFirst())
        }
    }

    // MARK: - Date variable builder

    /// The three shapes a date/time snippet variable can take.
    enum DateVariableKind: String, CaseIterable {
        case date, time, datetime
    }

    /// How a date/time variable's pattern gets chosen: one of the system's
    /// built-in styles, the fixed ISO 8601 shape, or a hand-typed pattern.
    enum DateVariableStyle: String, CaseIterable {
        case short, medium, long, full, iso8601, custom

        /// The styles that resolve through the current locale, so the
        /// pattern saved in the token is the one that locale used at the
        /// time. iso8601 and custom are fixed patterns and carry no such
        /// dependency.
        static let localeDependent: Set<DateVariableStyle> = [.short, .medium, .long, .full]
    }

    private static let isoPatterns: [DateVariableKind: String] = [
        .date: "yyyy-MM-dd",
        .time: "HH:mm:ssXXX",
        .datetime: "yyyy-MM-dd'T'HH:mm:ssXXX"
    ]

    private static func systemStyle(_ style: DateVariableStyle) -> DateFormatter.Style {
        switch style {
        case .short: return .short
        case .medium: return .medium
        case .long: return .long
        case .full: return .full
        case .iso8601, .custom: return .none
        }
    }

    /// The ICU pattern a builder selection resolves to: the raw text for
    /// Custom, a fixed shape for ISO 8601, or whatever DateFormatter reports
    /// for a system style at this locale.
    static func resolvedDatePattern(kind: DateVariableKind,
                                    style: DateVariableStyle,
                                    customPattern: String,
                                    locale: Locale) -> String {
        switch style {
        case .custom:
            return customPattern
        case .iso8601:
            return isoPatterns[kind] ?? ""
        case .short, .medium, .long, .full:
            let formatter = DateFormatter()
            formatter.locale = locale
            let componentStyle = systemStyle(style)
            formatter.dateStyle = kind == .time ? .none : componentStyle
            formatter.timeStyle = kind == .date ? .none : componentStyle
            return formatter.dateFormat
        }
    }

    /// The literal "{{kind:pattern}}" (or "{{kind-tz(id):pattern}}") text a
    /// builder selection inserts into a snippet's replacement.
    static func dateVariableText(kind: DateVariableKind,
                                 style: DateVariableStyle,
                                 customPattern: String,
                                 timeZoneIdentifier: String?,
                                 locale: Locale) -> String {
        let pattern = resolvedDatePattern(kind: kind, style: style,
                                          customPattern: customPattern, locale: locale)
        let tzPart = timeZoneIdentifier.map { "-tz(\($0))" } ?? ""
        return "{{\(kind.rawValue)\(tzPart):\(pattern)}}"
    }

    /// Preview the builder selection using the same format settings as expansion.
    static func dateVariablePreview(kind: DateVariableKind,
                                    style: DateVariableStyle,
                                    customPattern: String,
                                    timeZoneIdentifier: String?,
                                    date: Date,
                                    locale: Locale) -> String {
        let pattern = resolvedDatePattern(kind: kind, style: style,
                                          customPattern: customPattern, locale: locale)
        guard !pattern.isEmpty else { return "" }
        return formatted(date, pattern: pattern, zone: timeZoneIdentifier,
                         locale: locale, using: DateFormatter())
    }

    /// Reconstructs which Style an already-built pattern came from, by
    /// comparing it against what each style would resolve to right now.
    /// Falls back to Custom when nothing matches (e.g. a hand-typed
    /// pattern, or a system style whose OS-resolved text has since
    /// changed).
    static func matchingDateStyle(pattern: String,
                                  kind: DateVariableKind,
                                  locale: Locale) -> DateVariableStyle {
        let candidates: [DateVariableStyle] = [.iso8601, .short, .medium, .long, .full]
        for candidate in candidates {
            if resolvedDatePattern(kind: kind, style: candidate,
                                   customPattern: "", locale: locale) == pattern {
                return candidate
            }
        }
        return .custom
    }

    /// Lowercased with underscores folded to spaces, so "New_York" and
    /// "new york" compare equal: identifiers spell city names with
    /// underscores, but nobody types a timezone query that way.
    private static func normalizedTimeZoneText(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "_", with: " ")
    }

    /// Rank each matching identifier once, including cities surfaced
    /// only through an abbreviation. Keep all results for the picker.
    static func matchingTimeZoneIdentifiers(for query: String) -> [String] {
        guard !query.isEmpty else { return [] }
        let needle = normalizedTimeZoneText(query)
        let aliases = TimeZone.abbreviationDictionary.compactMap { abbreviation, identifier in
            normalizedTimeZoneText(abbreviation).contains(needle) ? identifier : nil
        }
        var candidates = Set(aliases)
        candidates.formUnion(TimeZone.knownTimeZoneIdentifiers.filter {
            normalizedTimeZoneText($0).contains(needle)
        })

        func rank(_ identifier: String) -> Int {
            let path = normalizedTimeZoneText(identifier)
            let city = path.split(separator: "/").last ?? path[...]
            if path == needle { return 0 }
            if city == needle { return 1 }
            if city.hasPrefix(needle) { return 2 }
            if path.hasPrefix(needle) { return 3 }
            return 4
        }
        return candidates.map { (rank($0), $0) }.sorted(by: <).map(\.1)
    }

    /// The single timezone identifier the query unambiguously names, if
    /// any: an exact match on a full identifier or a common abbreviation
    /// (e.g. "PST"), or the one candidate left when the substring search
    /// in matchingTimeZoneIdentifiers(for:) narrows to exactly one result
    /// (e.g. "new york" narrows to only "America/New_York", so it counts
    /// as confirmed even though it isn't a literal identifier spelling).
    /// Never a raw UTC offset: several cities can share one offset, and
    /// daylight saving makes the mapping depend on the date, so an offset
    /// alone doesn't name one timezone.
    /// Pass `matches` when the caller already has the list for this same
    /// query (the picker renders it), so the search is not repeated.
    static func resolvedTimeZoneIdentifier(for query: String,
                                           matches: [String]? = nil) -> String? {
        guard !query.isEmpty else { return nil }
        let needle = normalizedTimeZoneText(query)
        func exact(_ spelling: String) -> Bool {
            normalizedTimeZoneText(spelling) == needle
        }

        // A supplied picker list only controls the fallback. A full name
        // or abbreviation remains authoritative even when the list is empty.
        let named = TimeZone.knownTimeZoneIdentifiers.first(where: exact)
            ?? TimeZone.abbreviationDictionary.first { exact($0.key) }?.value
        if let named { return named }
        let results = matches ?? matchingTimeZoneIdentifiers(for: query)
        guard results.count == 1 else { return nil }
        return results.first
    }

    struct DetectedDateToken: Equatable {
        /// Character offsets, not String.Index: the editor holds this
        /// across the popover's lifetime and uses it to splice the text
        /// afterwards, and an index is only valid against the exact string
        /// it was computed from.
        let offsets: Range<Int>
        let kind: DateVariableKind
        let pattern: String
        let timeZoneIdentifier: String?
    }

    /// Turns the editor's tracked selection offsets into a range of `text`,
    /// clamping them to it. The offsets are recorded against whatever the
    /// text was when the selection last moved, so an edit that shortened
    /// the text since then leaves them pointing past the end; nil means
    /// nothing is tracked yet and the caret belongs at the end.
    static func selectionRange(in text: String, offsets: Range<Int>?) -> Range<String.Index> {
        guard let offsets else { return text.endIndex..<text.endIndex }
        let lower = max(0, offsets.lowerBound)
        let upper = max(lower, offsets.upperBound)
        let start = text.index(text.startIndex, offsetBy: lower, limitedBy: text.endIndex) ?? text.endIndex
        let end = text.index(start, offsetBy: upper - lower, limitedBy: text.endIndex) ?? text.endIndex
        return start..<end
    }

    /// Only a caret strictly inside a tag edits it. At either boundary
    /// the editor inserts a new token.
    static func dateToken(in text: String, at index: String.Index) -> DetectedDateToken? {
        var cursor = text.startIndex
        while cursor < index, let token = DateToken.next(in: text, from: cursor) {
            guard token.range.lowerBound < index else { return nil }
            cursor = token.range.upperBound
            if index < cursor {
                let lower = text.distance(from: text.startIndex, to: token.range.lowerBound)
                let upper = text.distance(from: text.startIndex, to: cursor)
                return DetectedDateToken(offsets: lower..<upper, kind: token.kind,
                                         pattern: token.pattern, timeZoneIdentifier: token.identifier)
            }
        }
        return nil
    }

    // MARK: - Library

    /// One folder worth of library rows. An empty name is the loose group,
    /// rendered without a header.
    struct LibrarySection: Equatable {
        let folder: String
        let snippets: [TextSnippet]
    }

    /// Snippets in the order lists show them: alphabetical by the title rows
    /// display, the trigger standing in for an unnamed snippet, with the stored
    /// order breaking ties. Storage keeps creation order.
    static func sortedForDisplay(_ snippets: [TextSnippet]) -> [TextSnippet] {
        // Swift's stable sort preserves storage order for equal titles.
        func title(_ snippet: TextSnippet) -> String {
            snippet.name.isEmpty ? snippet.trigger : snippet.name
        }
        return snippets.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    }

    /// Search the visible library, keeping title order within each folder.
    /// The unfiled section always follows the named folders.
    static func librarySections(_ snippets: [TextSnippet], query: String) -> [LibrarySection] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = snippets.filter { row in
            guard row.enabled && row.showsInLibrary else { return false }
            return term.isEmpty || [row.name, row.trigger, row.replacement, row.folder].contains {
                $0.localizedStandardContains(term)
            }
        }
        let groups = Dictionary(grouping: sortedForDisplay(matches), by: \.folder)
        return groups.map { LibrarySection(folder: $0.key, snippets: $0.value) }.sorted { left, right in
            if left.folder.isEmpty || right.folder.isEmpty { return !left.folder.isEmpty }
            return left.folder.localizedStandardCompare(right.folder) == .orderedAscending
        }
    }

    /// The same content as one flat list, in reading order, for the keyboard
    /// selection to walk.
    static func libraryRows(_ sections: [LibrarySection]) -> [TextSnippet] {
        sections.flatMap(\.snippets)
    }

    /// Existing folder names for the editor's suggestions, distinct and
    /// alphabetical.
    static func folderSuggestions(_ snippets: [TextSnippet]) -> [String] {
        Set(snippets.map(\.folder).filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Folder names travel inside each snippet; a rename is a plain rewrite
    /// of every member. Whitespace-only names mean no folder.
    static func sanitizedFolder(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Persistence

    static func decode(_ data: Data?) -> [TextSnippet] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([TextSnippet].self, from: data)) ?? []
    }

    static func encode(_ snippets: [TextSnippet]) -> Data? {
        try? JSONEncoder().encode(snippets)
    }
}
