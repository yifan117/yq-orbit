// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Exercise clipboard search, selection and editing contracts.

import Foundation

enum OrbitClipboardRefactorTests {
    private typealias Entry = ClipboardHistoryEntry
    private typealias Search = ClipboardHistorySearch
    private typealias Editing = ClipboardHistoryEditing

    static func run(_ suite: TestSuite) {
        ranking(suite)
        invalidationAndSelection(suite)
        editing(suite)
    }

    private static func ranking(_ suite: TestSuite) {
        let text = "👩🏽‍💻 ＣＡＦＥ\u{301} Straße café"
        suite.expect(Search.matches(text, query: "STRASSE\tcafe") && !Search.matches(text, query: "cafe tea"),
                     "every folded query term is required, in any order")
        let hits = Search.highlightRanges(in: text, tokens: ["strasse", "cafe"])
        suite.expect(hits.map { String(text[$0]) } == ["Straße", "ＣＡＦＥ\u{301}", "café"],
                     "highlights follow token order and refer to the original graphemes")

        let rows = ["b ax", "bx a", "b a", "A B", "a b"].enumerated().map {
            ClipboardHistorySearchCandidate(index: $0.offset, text: $0.element, isPinned: $0.offset == 2)
        }
        suite.expect(Search.rankedIndexes(candidates: rows.reversed(), matching: "a b") == [3, 4, 2, 0, 1],
                     "exact phrases beat pinned words and ties use row indexes")
        suite.expect(Search.rankedIndexes(candidates: rows, matching: "a A b") == [2, 3, 4, 1, 0],
                     "repeated terms retain their weight without requiring repeated occurrences")
        suite.expect(Search.rankedIndexes(candidates: rows.reversed(), matching: " \n") == [4, 3, 2, 1, 0],
                     "blank searches keep input order")

        let long = "🐾👨‍👩‍👧‍👦 Café"
        let cut = ClipboardHistorySearchCandidate(index: 7, text: long, isPinned: true, limit: 2)
        let short = ClipboardHistorySearchCandidate(index: 4, text: "iced cafe", isPinned: false)
        suite.expect(cut.normalizedText == "🐾👨‍👩‍👧‍👦" && cut.words == nil,
                     "a partial index ends on a character boundary without claiming whole words")
        var reads: [Int] = []
        let results = Search.rankedIndexes(candidates: [short, cut], matching: "CAFE", completeText: {
            reads.append($0)
            return long
        })
        suite.expect(results == [7, 4] && reads == [7], "only truncated rows request full text by index")
        let cancelled = Search.rankedIndexes(candidates: [short, cut], matching: "cafe", completeText: {
            reads.append($0)
            return long
        }, isCancelled: { reads.count > 1 })
        suite.expect(cancelled.isEmpty && reads == [7, 7], "cancellation during a full read discards earlier hits")
    }

    private static func invalidationAndSelection(_ suite: TestSuite) {
        var cache = ClipboardHistorySearchCache()
        var edited = Entry(text: "draft", note: "first")
        let file = Entry(text: "", kind: .files, filePaths: ["/fixtures/flower.PNG"])
        let kept = Entry(text: "final")
        _ = cache.candidates(for: [edited, file, kept], stamp: 1, imageLabel: "Image")
        edited.note = "final"
        edited.pinnedAt = Date(timeIntervalSince1970: 1)
        let reordered = [kept, file, edited]
        cache.prune(keeping: reordered)
        suite.expect(cache.candidateCount == 0 && cache.cachedEntryCount == 2 && !cache.isCached(id: edited.id),
                     "pruning drops stale notes and positions before another search")
        let first = cache.candidates(for: reordered, stamp: 1, imageLabel: "Image")
        let second = cache.candidates(for: reordered, stamp: 1, imageLabel: "Bild")
        suite.expect(cache.foldCount == 5 && first[2].isPinned && first[2].normalizedText == "final draft",
                     "a reused stamp after pruning rebuilds the edit and reuses unchanged rows")
        suite.expect(Search.rankedIndexes(candidates: second, matching: "bild") == [1]
                     && Search.rankedIndexes(candidates: second, matching: "image").isEmpty,
                     "a label change at the same stamp replaces the image file keyword")
        let visible = Search.rankedIndexes(candidates: second, matching: "final").map { reordered[$0] }
        suite.expect(visible == [kept, edited], "the exact hit precedes the pinned note match")
        suite.expect(ClipboardHistorySelection.previewEntry(preferredID: file.id, visibleEntries: visible,
                                                            selectedEntry: kept) == kept,
                     "a filtered-out preview falls back to the selection")
        suite.expect(ClipboardHistorySelection.previewEntry(preferredID: edited.id, visibleEntries: visible,
                                                            selectedEntry: kept) == edited,
                     "a visible preferred row resolves to the edited value")
        cache.clear()
        suite.expect(cache.candidateCount == 0 && cache.cachedEntryCount == 0 && cache.foldCount == 5,
                     "clearing drops both indexes and preserves the lifetime fold counter")
    }

    private static func editing(_ suite: TestSuite) {
        let note = String(repeating: "é", count: Editing.maxNoteCharacters - 2)
        suite.expect(Editing.normalizedNote("\r\n \(note) \u{2028}\t👩🏽‍💻x") == note + " 👩🏽‍💻",
                     "line joining and the note limit preserve the final emoji")
        suite.expect(!Editing.canSave(original: "é", draft: "e\u{301}") && Editing.canSave(original: "é", draft: "É"),
                     "edits distinguish case and respect canonical equivalence")
        let now = Date(timeIntervalSince1970: 200_000)
        let old = now.addingTimeInterval(-86_401)
        let pin = Entry(text: "é", copiedAt: old, pinnedAt: old)
        let open = Entry(text: "🐾", copiedAt: old)
        let edge = Entry(text: "x", copiedAt: now.addingTimeInterval(-86_400))
        let rows = [Entry(text: "a", copiedAt: old), Entry(text: "123456", copiedAt: now), open, pin, edge]
        let retained = Editing.retainedEntries(rows, recentLimit: 2, retentionDays: 1,
                                               ageExemptIDs: [open.id], now: now, textByteLimit: 7)
        suite.expect(retained == [pin, open, edge],
                     "pins spend bytes first, expired and oversized rows spend no slots, and the cutoff is inclusive")

        let escaped = Entry(text: String(repeating: "\u{0001}", count: 100), copiedAt: now)
        let history = [escaped, edge, pin]
        guard let limit = try? JSONEncoder().encode([pin, edge]).count,
              let saved = Editing.encodedHistory(history, byteLimit: limit) else {
            suite.expect(false, "the bounded history encodes")
            return
        }
        let decoded = try? JSONDecoder().decode([Entry].self, from: saved.data)
        suite.expect(saved.data.count == limit && saved.entries == [pin, edge] && decoded == saved.entries,
                     "escaped entries that cannot fit leave room for later rows including JSON separators")
        suite.expect(Editing.recentEntryFits(edge.id, in: history, byteLimit: limit)
                     && !Editing.recentEntryFits(edge.id, in: history, byteLimit: limit - 1),
                     "edit preflight and saved history agree at the last byte")
    }
}
