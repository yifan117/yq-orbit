// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum OrbitPaletteRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Catalog = CommandBarSelectionTests.Catalog
        let bar = FeatureStrings.commandBar(.ja)
        let text = "aB\t👩🏽‍💻"
        let exact = "\n" + text + "  "
        let rows = Catalog.selectionEntries(text, exactly: exact, bar: bar, useInSearch: { _ in })
        suite.expect(rows.map(\.id) == ["selection.copy", "selection.search", "selection.upper",
                                       "selection.lower", "selection.titleCase", "selection.count"],
                     "selection actions retain their order for mixed case and a composed character")
        suite.expect(rows.filter(\.keepsBarOpen).map(\.id) == ["selection.search"]
                     && rows.filter { !$0.countsUsage }.map(\.id) == ["selection.search", "selection.count"],
                     "only search stays open and neither search nor counting contributes to ranking")

        let typed = Catalog.typed, copied = Catalog.copied
        defer { Catalog.typed = typed; Catalog.copied = copied }
        rows.first { $0.id == "selection.lower" }?.run(nil)
        rows.first { $0.id == "selection.titleCase" }?.run(nil)
        suite.expect(Catalog.typed == typed + [exact.localizedLowercase, exact.localizedCapitalized],
                     "each case action uses its own transform and preserves the original whitespace")
        let expected = String(format: bar.selectionCountFormat, 2, 4)
        let count = rows.first { $0.id == "selection.count" }
        count?.run(nil)
        suite.expect(count?.answerValue == "4" && count?.subtitle == expected && Catalog.copied == copied + [expected],
                     "the count row copies the localised summary and counts trimmed grapheme clusters")
        for size in [5_000, 5_001] {
            let selection = String(repeating: "e\u{301}", count: size)
            let actions = Catalog.selectionEntries(selection, bar: bar, useInSearch: { _ in })
            suite.expect(actions.contains { $0.id == "selection.upper" } == (size == 5_000)
                         && !actions.contains { $0.id == "selection.lower" },
                         "the typing bound counts characters and omits unchanged case at \(size)")
        }

        let decoder = JSONDecoder()
        func decode(_ json: String) throws -> ClipboardHistoryEntry {
            try decoder.decode(ClipboardHistoryEntry.self, from: Data(json.utf8))
        }
        do {
            let legacy = try decode(#"{"text":"👩🏽‍💻","kind":null,"filePaths":null,"characterCount":99}"#)
            suite.expect(legacy.kind == .text && legacy.filePaths.isEmpty && legacy.characterCount == 1
                         && legacy.pinnedAt == nil && legacy.sourceBundleID == nil && legacy.note == nil,
                         "legacy history defaults missing metadata and derives the count from the text")
            var item = ClipboardHistoryEntry(id: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
                                             text: "", copiedAt: Date(timeIntervalSinceReferenceDate: 4),
                                             pinnedAt: Date(timeIntervalSinceReferenceDate: 6), kind: .image,
                                             imageFile: "test.png", imageHash: "fixture", imageWidth: 31,
                                             imageHeight: 17, note: "  label  ")
            item.sourceBundleID = "example.fixture"
            let restored = try decoder.decode(ClipboardHistoryEntry.self, from: JSONEncoder().encode(item))
            suite.expect(restored == item, "restoring an image keeps its identity, origin, dates and untrimmed note")
            let files = try decode(#"{"text":"","kind":"files","filePaths":["/test/b","/test/a"]}"#)
            suite.expect(files.kind == .files && files.filePaths == ["/test/b", "/test/a"],
                         "file history preserves the original path order")
        } catch {
            suite.expect(false, "valid history failed to decode: \(error)")
        }
        for json in ["{}", #"{"text":null}"#, #"{"text":"","kind":"other"}"#,
                     #"{"text":"","imageWidth":"bad"}"#, #"{"text":"","sourceBundleID":false}"#] {
            suite.expect((try? decode(json)) == nil, "invalid history must fail decoding: \(json)")
        }
    }
}
