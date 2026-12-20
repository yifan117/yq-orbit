// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit
import ImageIO

final class History {
    struct ClipboardHistoryEntry {
        let id: Int
        let isPinned: Bool
    }
    let entries = [true, false, true, false].enumerated().map(ClipboardHistoryEntry.init)
    var copyInFlight = false
    var lastChangeCount = 0
    var latestPasteboardEntry: ClipboardHistoryEntry?
    static let pasteboardTimeout: TimeInterval = 5
    static var maxImageBytes = 0, maxRawImageBytes = 0
    static func plannedWrite(for list: [ClipboardHistoryEntry]) -> ClipboardHistoryWrite? {
        list.isEmpty ? nil : .text("fixture")
    }
    final class ClipboardHistoryPasteRequest { var isValid = true }
    enum TransientPaste {
        static func confirmOnMain(_ check: @escaping () -> Bool) -> Bool { check() }
    }

    final class NSPasteboard: ClipboardHistoryPasteboard {
        static let general = NSPasteboard()
        typealias Kind = AppKit.NSPasteboard.PasteboardType
        var images = [Kind: Data]()
        var changeCount = 0
        var accepts = true
        func data(forType type: Kind) -> Data? { images[type] }
        func clearContents() -> Int { changeCount += 1; return changeCount }
        func setString(_ string: String, forType type: Kind) -> Bool { accepts }
        func setData(_ data: Data?, forType type: Kind) -> Bool { accepts }
        func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool { accepts }
    }

    // Control delivery and provider completion independently, without timers.
    final class GeneralPasteboardAccess {
        static let shared = GeneralPasteboardAccess()
        typealias Result = ClipboardHistoryWriteResult?
        var perform: (() -> Result)!
        var deliver: ((Result) -> Void)!
        var finish: ((Result) -> Void)!
        func async(timeout: TimeInterval, _ work: @escaping (() -> Bool) -> Result,
                   then: @escaping (Result) -> Void, didFinish: @escaping (Result) -> Void) {
            perform = { work { false } }
            deliver = then
            finish = didFinish
        }
    }

    func check(_ suite: TestSuite) {
        for index in entries.indices {
            let row = entries[index]
            suite.expect(moveDestination(for: row, .up) == (index < 2 ? nil : index - 2),
                         "up stays in the same pin group")
            suite.expect(moveDestination(for: row, .down) == (index >= 2 ? nil : index + 2),
                         "down stays in the same pin group")
        }
        suite.expect(moveDestination(for: .init(id: 0, isPinned: false), .down) == nil,
                     "a stale pin state cannot select a neighbour")

        let lane = GeneralPasteboardAccess.shared, board = NSPasteboard.general
        var received = [Int?]()
        func record(_ value: Int?) { received.append(value) }
        writeToPasteboard([], completion: record)
        writeToPasteboard(entries, completion: record)
        let result = lane.perform()
        lane.finish(result)
        lane.deliver(result)
        suite.expect(received == [nil, 1] && lastChangeCount == 1, "no content then successful manual write")
        let request = ClipboardHistoryPasteRequest()
        latestPasteboardEntry = entries.first
        writeToPasteboard(entries, paste: (1, request, { true }), completion: record)
        let late = lane.perform()
        lane.deliver(nil)
        writeToPasteboard(entries, completion: record)
        suite.expect(copyInFlight && received == [nil, 1, nil, nil], "timeout still excludes a second write")
        request.isValid = false
        lane.finish(late)
        suite.expect(!copyInFlight && lastChangeCount == 2 && latestPasteboardEntry == nil,
                     "cancelled late claim consumes the revision and retires the preview")

        latestPasteboardEntry = entries.first
        board.accepts = false
        writeToPasteboard(entries, paste: (2, .init(), { true }), completion: record)
        let failed = lane.perform()
        lastChangeCount = 4
        lane.finish(failed)
        lane.deliver(failed)
        suite.expect(failed?.changeCount == 3 && lastChangeCount == 4 && latestPasteboardEntry != nil
                     && received == [nil, 1, nil, nil, nil], "partial publication cannot replace a newer capture")
        writeToPasteboard(entries, paste: (3, .init(), { false }), completion: record)
        let stale = lane.perform()
        lane.finish(stale)
        suite.expect(stale == nil && board.changeCount == 3 && !copyInFlight, "lost target prevents clearing")
        writeToPasteboard(entries, paste: (2, .init(), { true }), completion: record)
        let mismatch = lane.perform()
        lane.finish(mismatch)
        suite.expect(mismatch == nil && board.changeCount == 3, "changed pasteboard prevents clearing")
        writeToPasteboard(entries, paste: (3, .init(), { true }), completion: record)
        lane.finish(lane.perform())
        suite.expect(lastChangeCount == 4 && latestPasteboardEntry == nil,
                     "failed publication at the current revision clears the preview")
    }

    static func checkConversion(_ suite: TestSuite, png: Data, tiff: Data) {
        let board = NSPasteboard()
        board.images = [.png: png, .tiff: tiff]
        maxImageBytes = png.count
        maxRawImageBytes = tiff.count
        suite.expect(copiedPNGImage(from: board)?.data == png, "PNG is retained byte for byte at the limit")
        maxImageBytes -= 1
        suite.expect(copiedPNGImage(from: board) == nil, "oversized PNG is rejected")
        board.images[.png] = Data([1, 2])
        suite.expect(copiedPNGImage(from: board) == nil, "bad PNG does not fall back to TIFF")
        board.images[.png] = nil
        maxImageBytes = 100_000
        let converted = copiedPNGImage(from: board)
        suite.expect(converted?.width == 3 && converted?.height == 2 && converted?.data.first == 137,
                     "TIFF at its raw byte limit is converted to PNG")
        maxImageBytes = 1
        suite.expect(copiedPNGImage(from: board) == nil, "converted data must fit the output limit")
        maxImageBytes = 100_000
        maxRawImageBytes -= 1
        suite.expect(copiedPNGImage(from: board) == nil, "oversized raw input rejected")
    }
}
