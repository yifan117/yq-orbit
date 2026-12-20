// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

enum OrbitTransferTests {
    static func finder(_ suite: TestSuite) {
        typealias Progress = CutPasteProgressSupport
        suite.expect(Progress.fraction(finishedBytes: .max - 1, currentBytes: .max, totalBytes: .max) == 1,
                     "an inflated live file size cannot overflow progress")
        suite.expect(Progress.fraction(finishedBytes: -1, currentBytes: 50, totalBytes: 100) == 0.5,
                     "bad completed sizes leave live progress intact")
        suite.expect(Progress.displayPosition(completed: .max, total: 3) == 3,
                     "an out-of-range completion value stays within the batch")
        suite.expect(Progress.displayPosition(completed: .min, total: 0) == 1,
                     "an empty batch never displays a negative position")

        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = root.appendingPathComponent("inbox")
        let source = root.appendingPathComponent("link")
        do {
            try manager.createDirectory(at: target, withIntermediateDirectories: true)
            defer { try? manager.removeItem(at: root) }
            try manager.createSymbolicLink(at: source, withDestinationURL: root.appendingPathComponent("missing"))
            try Data([42]).write(to: target.appendingPathComponent("link"))
            let result = CutPastePrivilegeSupport.reconcile([source], into: target, canceled: true, fm: manager)
            suite.expect(result.moved == 0 && result.failed == 0 && result.stillCut == [source],
                         "an existing dangling link and a name collision do not prove delivery")
        } catch {
            suite.expect(false, "create transfer fixtures \(error)")
        }

        typealias Images = FinderPasteImageSupport
        suite.expect(Images.preferredImageType(in: ["public.png", "public.file-url"]) == nil,
                     "an image preview offered before its file URL stays a file")
        var revision = 2
        var reads = 0
        let lost = Images.read(expectedChangeCount: 2, changeCount: { revision }, types: {
            revision += 1
            return ["public.png"]
        }, data: { _ in reads += 1; return Data() })
        suite.expect(lost == nil && reads == 0, "a change during format lookup prevents a data read")
        let name = Images.fileName(for: Date(timeIntervalSince1970: 0), timeZone: TimeZone(secondsFromGMT: -18000)!)
        suite.expect(name == "Pasted_Image_19691231_190000.png", "the file date follows the local day boundary")

        let center = NotificationCenter()
        let request = ClipboardHistoryPasteRequest(workspace: center, local: center, distributed: center)
        var delivery: Images.PasteDelivery? = .init(changeCount: 1, context: request)
        delivery?.watchLayout(in: center)
        delivery?.watchLayout(in: center)
        delivery = nil
        center.post(name: GlobalShortcut.keyboardLayoutDidChange, object: nil)
        suite.expect(request.isValid, "discarding a prepared paste tears down its layout subscription")
    }

    static func clipboard(_ suite: TestSuite) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("keep", forType: .string)
        let count = board.changeCount
        let rich = ClipboardHistoryWrite.rich(NSAttributedString(string: "style"), plain: "style")
        let unsupported = rich.writeForPaste(to: board, expected: count, isCurrent: { true }, isCancelled: { false })
        suite.expect(unsupported == nil && board.changeCount == count && board.string(forType: .string) == "keep",
                     "a manual-only format cannot clear the clipboard during automatic paste")
        var cancelled = false
        let result = ClipboardHistoryWrite.text("late").writeForPaste(
            to: board, expected: count, isCurrent: { cancelled = true; return true }, isCancelled: { cancelled })
        suite.expect(result == nil && board.changeCount == count && board.string(forType: .string) == "keep",
                     "cancellation during focus validation leaves the original clipboard untouched")
    }
}
