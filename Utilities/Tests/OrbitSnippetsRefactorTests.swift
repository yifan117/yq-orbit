// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitSnippetsRefactorTests {
    private typealias Support = TextSnippetSupport

    static func run(_ suite: TestSuite) {
        triggers(suite)
        tokens(suite)
        pasteAndDeletion(suite)
        library(suite)
    }

    private static func triggers(_ suite: TestSuite) {
        let emoji = "👩🏽‍💻"
        let full = String(repeating: emoji, count: 40)
        suite.expect(Support.sanitizedTrigger(" \t" + full + "\u{2003}x") == full,
                     "trigger limit counts whole graphemes after whitespace removal")
        let buffer = Support.bufferAppending(String(repeating: "a", count: 64), typed: full)
        suite.expect(buffer == String(repeating: "a", count: 24) + full,
                     "sliding buffer never splits an emoji")

        let winner = TextSnippet(trigger: "É" + emoji, expansion: .immediate,
                                 ignoresCase: true, showsInLibrary: false)
        let tied = TextSnippet(trigger: "é" + emoji, expansion: .immediate)
        let short = TextSnippet(trigger: emoji, expansion: .immediate)
        let typed = "e\u{301}"
        let match = Support.expansionMatch(buffer: "x" + typed + emoji, expansion: .immediate,
                                           snippets: [short, winner, tied], swallowed: emoji)
        suite.expect(match?.snippet == winner, "first longest trigger wins even when hidden in the library")
        suite.expect(match?.deleteCount == 1 && match.map { Array($0.typedTrigger.utf16) } == Array(typed.utf16),
                     "swallowed emoji leaves the original decomposed spelling for the field probe")
        suite.expect(!Support.completes("ß", trigger: "SS", ignoresCase: true),
                     "case folding cannot justify deleting an extra character")
        let single = Support.expansionMatch(buffer: emoji, expansion: .immediate,
                                            snippets: [short], swallowed: emoji)
        suite.expect(single?.deleteCount == 0 && single?.typedTrigger == "",
                     "an entirely swallowed trigger leaves nothing to erase")
        suite.expect(Support.match(buffer: "", expansion: .afterDelimiter, snippets: [TextSnippet()]) == nil,
                     "an empty stored trigger cannot fire")
    }

    private static func tokens(_ suite: TestSuite) {
        let prefix = "🪐e\u{301}{{date:}}{{date-tz(Missing/Zone):yyyy}}{{broken "
        let first = "{{time-tz(UTC):HH:mm}}"
        let source = prefix + first + "{{date-tz(UTC):yyyy}}"
        let expanded = Support.expand(source, date: Date(timeIntervalSince1970: 0),
                                      clipboard: nil, locale: Locale(identifier: "en_US_POSIX"))
        suite.expect(expanded == prefix + "00:001970", "malformed tags preserve later adjacent variables")
        let range = Support.selectionRange(in: source, offsets: prefix.count..<(prefix.count + first.count))
        let found = Support.dateToken(in: source, at: source.index(after: range.lowerBound))
        suite.expect(found?.kind == .time && found?.pattern == "HH:mm" && found?.timeZoneIdentifier == "UTC"
                     && found?.offsets == prefix.count..<(prefix.count + first.count),
                     "editor recognises exactly the same valid token in character offsets")
        suite.expect(Support.dateToken(in: source, at: range.upperBound) == nil,
                     "the caret between adjacent variables belongs to neither")
        let broken = String(repeating: "{{date-tz(", count: 256)
        suite.expect(Support.dateToken(in: broken, at: broken.endIndex) == nil,
                     "unclosed variables stay literal")
        let recovered = Support.expand(broken + first, date: Date(timeIntervalSince1970: 0),
                                       clipboard: nil, locale: Locale(identifier: "en_US_POSIX"))
        suite.expect(recovered == broken + "00:00", "unfinished zone headers cannot hide a valid inner token")
        suite.expect(Support.resolvedTimeZoneIdentifier(for: "asia/tokyo", matches: []) == "Asia/Tokyo",
                     "an exact identifier takes precedence over supplied suggestions")
        let zones = Support.matchingTimeZoneIdentifiers(for: "st")
        suite.expect(!zones.isEmpty && zones.count == Set(zones).count,
                     "time zone aliases and identifier hits produce distinct suggestions")
    }

    private static func pasteAndDeletion(_ suite: TestSuite) {
        let clip = "{{clipboard}}\r\n{{time-tz(UTC):HH}}\u{2028}"
        let text = Support.expand("{{clipboard}}|{{clipboard}}", date: Date(timeIntervalSince1970: 0),
                                  clipboard: clip)
        suite.expect(Support.requiresPaste(text) && Support.requiresPaste("a\u{2028}b"),
                     "clipboard line endings and Unicode line separators require paste")
        suite.expect(Support.pastePayload(text: text, trailingText: "\r") == clip + "|" + clip + "\n",
                     "clipboard variables remain literal and only the trailing Return is normalised")
        suite.expect(!Support.needsClipboard("{{clipboard:}} {{Clipboard}} {{clipboard}"),
                     "near misses never request clipboard access")

        var reads: [NSRange] = []
        let count = Support.triggerDeleteCount(1, typed: "e\u{301}",
                                               focusedSelection: (NSRange(location: 4, length: 3), 7)) {
            reads.append($0)
            return "É"
        }
        suite.expect(count == 2 && reads == [NSRange(location: 2, length: 2)],
                     "verified autocomplete uses the original UTF-16 width and one extra backspace")
        let invalid = Support.triggerDeleteCount(1, typed: "x",
                                                 focusedSelection: (NSRange(location: NSNotFound, length: 2), 7)) {
            reads.append($0)
            return "x"
        }
        suite.expect(invalid == 1 && reads.count == 1, "invalid selection cannot trigger a read or extra deletion")
    }

    private static func library(_ suite: TestSuite) {
        let first = TextSnippet(trigger: "Item 2", replacement: "Café", folder: "Work")
        let second = TextSnippet(name: "Item 2", trigger: "cafe", folder: "Work")
        let loose = TextSnippet(name: "Cafe", trigger: "x")
        let hidden = TextSnippet(trigger: "cafe", showsInLibrary: false)
        let rows = [loose, first, hidden, second]
        let stored = Support.decode(Support.encode(rows))
        suite.expect(stored == rows, "storage preserves visibility, ids and creation order")
        let sections = Support.librarySections(stored, query: "  cafe\n")
        suite.expect(Support.libraryRows(sections) == [first, second, loose],
                     "filtered title ties keep storage order and keyboard navigation ends with unfiled rows")
        suite.expect(Support.decode(Data("[{}]".utf8)).isEmpty, "invalid records never become active triggers")
    }
}
