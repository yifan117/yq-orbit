// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Exercise history identity, search and original string offsets.

import Foundation

enum OrbitCopyingRegressionTests {
    static func run(_ suite: TestSuite) {
        let text = "🚀 ＡaAa"
        let ranges = ClipboardHistorySearch.highlightRanges(in: text, tokens: ["aa", "", "aaa", "aa"])
        let pair = [NSRange(location: 3, length: 2), NSRange(location: 5, length: 2)]
        let expected = pair + [NSRange(location: 3, length: 3)] + pair
        suite.expect(ranges.map { NSRange($0, in: text) } == expected,
                     "highlights restart per token, retain duplicates and skip overlaps within one token")

        let capture = ClipboardCaptureRestoreTests.Service()
        let bytes = Data([5, 7])
        let paths = ["/sample/a", "/sample/b"]
        let image = ClipboardHistoryEntry(text: "", kind: .image, imageHash: type(of: capture).sha256Hex(bytes))
        let files = ClipboardHistoryEntry(text: "", kind: .files, filePaths: paths)
        let blank = ClipboardHistoryEntry(text: "", note: "first")
        capture.setEntries([image, files, blank, ClipboardHistoryEntry(text: "")])
        suite.expect(capture.matchingEntry(for: .text("", original: "different")) == blank,
                     "text matches the first saved text, skipping empty display fields on media")
        suite.expect(capture.matchingEntry(for: .files(paths)) == files
                     && capture.matchingEntry(for: .files(paths.reversed())) == nil,
                     "file identity includes selection order")
        suite.expect(capture.matchingEntry(for: .image((bytes, 12, 8), containsSensitiveText: true)) == image
                     && capture.matchingEntry(for: .image((Data(), 12, 8))) == nil
                     && capture.matchingEntry(for: .transient) == nil,
                     "image identity is independent of OCR and dimensions, transient content never matches")

        let search = ClipboardPreviewContract.Service()
        search.setEntries([files, blank])
        let panel = ClipboardHistorySearchSurface.view(UUID())
        _ = search.filteredEntries(matching: "first", surface: panel)
        let folds = search.searchCache.foldCount
        let whitespace = " \n\t"
        suite.expect(search.filteredEntries(matching: whitespace) == [files, blank]
                     && search.filterCache[.quick]?.query == whitespace
                     && search.filterCache[panel]?.result == [blank]
                     && search.searchCache.foldCount == folds, "blank quick searches preserve panel results and folds")
        search.setEntries([])
        suite.expect(search.filteredEntries(matching: "first", surface: panel).isEmpty
                     && search.searchCache.cachedEntryCount == 0 && search.filterCache[panel]?.result.isEmpty == true,
                     "a cleared history publishes an empty result and drops folded text")
    }
}
