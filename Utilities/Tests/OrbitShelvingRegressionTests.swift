// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Cover transfer, clipboard and snippet boundary cases.

import Foundation

enum OrbitShelvingRegressionTests {
    static func run(_ suite: TestSuite) {
        restore(suite)
        transfers(suite)
        clipboard(suite)
        let text = "e\u{301}👩🏽‍💻x"
        let range = TextSnippetSupport.selectionRange(in: text, offsets: 1..<99)
        suite.expect(String(text[range]) == "👩🏽‍💻x", "a shortened snippet clamps at the last complete character")
        let before = TextSnippetSupport.selectionRange(in: text, offsets: -8 ..< -1)
        suite.expect(before.isEmpty && before.lowerBound == text.startIndex, "negative offsets stay at the start")
    }

    private static func restore(_ suite: TestSuite) {
        typealias Row = ShelfPersistedItem
        let blank = Row(id: UUID(), kind: .text, title: "empty", text: " \r\n")
        let survivor = Row(id: UUID(), kind: .text, title: "note", text: "unchanged",
                           path: "/ignored", children: [blank])
        let pair = Row(id: UUID(), kind: .batch, title: "pair", children: [blank, survivor])
        let outer = Row(id: UUID(), kind: .batch, title: "group", children: [pair, blank], pinned: true)
        let tail = (0..<ShelfPersistenceSupport.maxLeaves).map {
            Row(id: UUID(), kind: .text, title: String($0), text: "value")
        }
        let saved = ShelfPersistenceSupport.sanitized([outer] + tail, fileExists: { _ in false })
        let expected = Row(id: survivor.id, kind: .text, title: "note", text: "unchanged", pinned: true)
        suite.expect(saved.first == expected, "collapsing two piles propagates the pin and strips unrelated fields")
        suite.expect(saved.dropFirst().elementsEqual(tail.dropLast()), "only accepted leaves spend the shared budget")
    }

    private static func transfers(_ suite: TestSuite) {
        let indices = ShelfPasteboardSupport.mergedItemIndices(
            companionPositions: [4, 1, 4], receiverIndices: [1, 0, 1, -1, 3], promisePositions: [4, 0])
        suite.expect(indices == [3, 5, 1, 0, 2, 4, 6, 7], "ties and unpaired promises keep delivery order")
        let formats = ["org.chromium.chromium-initiated-drag", "public.png",
                       "com.apple.pasteboard.promised-file-content-type", "com.apple.pasteboard.promised-file-url"]
        suite.expect(ShelfPasteboardSupport.chromiumInlineImageType(
            itemTypes: formats + ["public.file-url"], promisedTypes: ["public.png"]) == nil,
                     "a file URL disqualifies an otherwise valid inline promise")
        func name(_ suffix: String) -> String? {
            ShelfPasteboardSupport.inlineImageFileName(sourceURL: URL(string: "https://example.invalid/" + suffix),
                                                       type: "public.jpeg", fallbackBase: "Fallback")
        }
        suite.expect(name("a%2Fb.png") == "Fallback.jpeg" && name("tile.HEIC") == "tile.jpeg"
                     && name("tile.JpG") == "tile.JpG" && name("v1.2") == "v1.2.jpeg",
                     "inline names reject encoded separators and only replace known image extensions")
        typealias Resolution = ShelfFileResolution
        let candidates = ["gone", "uncertain", "kept"].map {
            Resolution.Candidate(id: UUID(), url: URL(fileURLWithPath: "/fixtures/\($0)", isDirectory: false))
        }
        let result = Resolution.resolve(candidates, presence: {
            switch $0 {
            case "/fixtures/gone": return .absent
            case "/fixtures/kept": return .present
            default: return .unknown
            }
        })
        suite.expect(result.livingURLs == [candidates[2].url] && result.missingIDs == [candidates[0].id],
                     "an uncertain path is neither retired nor handed to another app")
        var probes = 0
        let stopped = Resolution.resolve(candidates, presence: { _ in
            probes += 1
            return .present
        }, isCancelled: { probes == candidates.count })
        suite.expect(stopped.cancelled && stopped.living.isEmpty && probes == candidates.count,
                     "cancellation during the last lookup discards every result")
    }

    private static func clipboard(_ suite: TestSuite) {
        typealias Entry = ClipboardHistoryEntry
        let cells = Entry(text: "  one\ttwo\nthree  ")
        suite.expect(cells.cardPreview == "one two\nthree" && cells.preview == "one two three",
                     "only the card keeps the row break")
        let paths = Entry(text: "", kind: .files, filePaths: ["/first", "/second"])
        let broken = Entry(text: "", kind: .image)
        let rich = ClipboardHistoryBatch.pasteMode(for: [broken, paths, cells])
        suite.expect(rich == .rich([.text("/first\n/second"), .text(cells.text)]),
                     "a missing image name keeps rich mode for the remaining parts")
        suite.expect(ClipboardHistoryBatch.pasteMode(for: [broken]) == nil, "an empty rich write has no payload")
        let json = #"{"k":[{},[ ],"\"}",1.00e2],"k":true}"#
        let formatted = """
        {
          "k": [
            {},
            [],
            "\\"}",
            1.00e2
          ],
          "k": true
        }
        """
        suite.expect(ClipboardJSONFormat.pretty(json) == formatted,
                     "JSON keeps escaped punctuation, duplicate keys and original number spelling")
        let large = String(repeating: "a", count: 158) + "9!"
        suite.expect(ClipboardHistorySensitiveText.looksSensitive(large)
                     && !ClipboardHistorySensitiveText.looksSensitive(large + "x"),
                     "the symbol heuristic includes exactly 160 characters")
        suite.expect(ClipboardHistorySensitiveText.looksSensitive("token=sample " + large),
                     "a named assignment is detected before applying length limits")
        suite.expect(ClipboardHistoryPasteboardText.containsHTMLCells("<TABLE><TR><TH>text</TH>")
                     && !ClipboardHistoryPasteboardText.containsHTMLCells("<table><tr><td><svg/>"),
                     "a layout table with an embedded graphic does not override the image")
        let first = CGRect(x: 0, y: 0, width: 100, height: 100)
        let second = first.offsetBy(dx: 100, dy: 0)
        let frame = ClipboardHistoryWindowPlacement.restoredFrame(
            origin: CGPoint(x: 70, y: 0), visibleFrames: [first, second], size: { _ in CGSize(width: 60, height: 40) })
        suite.expect(frame?.minX == 40, "equal overlaps choose the first screen and clamp the window to it")
    }
}
