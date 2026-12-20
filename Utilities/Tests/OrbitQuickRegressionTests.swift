// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Cover scratchpad editing and Quick tools boundaries.

import Foundation

enum OrbitQuickRegressionTests {
    static func run(_ suite: TestSuite) {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let missing = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
        let date = Date(timeIntervalSince1970: 0)
        let document = ScratchpadDocument(pads: [
            .init(id: first, name: " Notes ", text: "keep", modifiedAt: date),
            .init(id: first, name: "Notes 2", text: "duplicate", modifiedAt: date),
            .init(id: second, name: "\n", text: "", modifiedAt: date)
        ], selectedID: missing).sanitized(defaultName: "Notes")
        suite.expect(document.pads.map(\.name) == ["Notes", "Notes 2"] && document.selectedID == first
                     && document.pads.first?.text == "keep" && document.pads.last?.modifiedAt == nil,
                     "duplicate IDs cannot reserve names or replace the first tab during recovery")
        suite.expect(document.selecting(second)?.removing(second)?.selectedID == first,
                     "removing the selected last tab returns to the preceding tab")

        let source = "🍎\r\n\r\n> - [X] **first**\r\n> - [] second"
        let blocks = ScratchpadSupport.markdownPreview(source)
        let locations = ["[X]", "[]"].map { (source as NSString).range(of: $0).location }
        let tasks = blocks.filter { if case .taskListItem = $0.kind { return true }; return false }
        suite.expect(tasks.map(\.kind) == [
            .taskListItem(depth: 1, checked: true, box: locations[0]),
            .taskListItem(depth: 1, checked: false, box: locations[1])
        ] && tasks.allSatisfy { $0.quoteDepth == 1 },
                     "quoted tasks retain their own UTF-16 offsets after an emoji and CRLF")
        suite.expect(tasks.first?.text.runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true,
                     "removing a task marker preserves the first remaining run's style")

        let line = ">  009)\t[X] done"
        let next = ScratchpadSupport.lineBreakEdit(in: line, selection: NSRange(location: line.utf16.count, length: 0))
        suite.expect(next.replacement == "\n>  10)\t[ ] " && next.caret == line.utf16.count + next.replacement.utf16.count,
                     "a continued task advances the counter and keeps quoting and tab spacing")
        let partial = ScratchpadSupport.edit(applying: .bold, to: "🍎 title", selection: NSRange(location: 1, length: 1))
        suite.expect(partial.range == NSRange(location: 1, length: 1) && partial.selection.location == 3,
                     "a partial UTF-16 selection stays within the requested range")

        let link = #"[bad [a\]b](x(y))"#
        let unlinked = ScratchpadSupport.edit(applying: .link, to: link, selection: (link as NSString).range(of: "y"))
        suite.expect(unlinked.replacement == #"a\]b"# && unlinked.range.location == 5,
                     "a missing outer bracket does not hide a balanced inner link")
        let mixed = "  7. One\n\n\t- Two\n"
        let list = ScratchpadSupport.edit(applying: .numbered, to: mixed,
                                          selection: NSRange(location: 0, length: mixed.utf16.count))
        suite.expect(list.replacement == "  1. One\n\n\t2. Two\n",
                     "blank lines keep their spacing without using a number")

        suite.expect(QuickTogglesSupport.isExcluded(volumeName: nil, volumeUUID: nil,
                                                    mountPath: " /Volumes/CARD \n", excludedVolumes: ["card"]),
                     "a mount directory alone can identify an excluded disk")
        let home = QuickTogglesSupport.movedQuitAppsFocus(.row(7), .previous, rows: [1, 2],
                                                         buttons: [.cancel, .all], resting: .all)
        suite.expect(home == .button(.all), "a stale highlight returns to the resting action before navigation")
        let buttons: [QuitAppsButton] = [.cancel, .all]
        for move in [QuitAppsMove.left, .previous] {
            let focus = QuickTogglesSupport.movedQuitAppsFocus(.button(.cancel), move, rows: [],
                                                               buttons: buttons, resting: .cancel)
            suite.expect(focus == .button(move == .previous ? .all : .cancel),
                         "Shift-Tab wraps and a left arrow stops at the same edge")
        }
        suite.expect(QuickToolsSupport.isMediaTextFallback("  blob:clip ")
                     && !QuickToolsSupport.isMediaTextFallback("image name.png")
                     && QuickToolsSupport.openableURL(from: "blob:clip") == nil,
                     "a media reference can suppress plain paste without becoming an openable QR link")
    }
}
