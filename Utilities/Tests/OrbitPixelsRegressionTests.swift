// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Cover scroll, OCR, file and window boundaries.

import CoreGraphics
import Foundation

enum OrbitPixelsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Support = ScreenshotSupport
        let width = 65, height = 97
        func frame(_ offset: Int) -> Support.ScrollingSample {
            var pixels = [UInt8]()
            for y in 0..<height {
                let row = y + offset
                for x in 0..<width {
                    let value = row * row * 13 + row * (x + 7) + x * 23
                    pixels.append(UInt8(value % 251))
                }
            }
            return .init(width: width, height: height, pixels: pixels)
        }
        let first = frame(0), second = frame(19)
        let slice = 12..<37
        suite.expect(Support.scrollingTransition(previous: first, current: second, contentColumns: slice)
            == .advanced(overlap: 78, direction: .forward, contentColumns: 12..<36),
            "a projected odd-width scroll preserves source columns and ignores a trailing single pixel")
        suite.expect(Support.scrollingTransition(previous: second, current: first, contentColumns: slice)
            == .advanced(overlap: 78, direction: .backward, contentColumns: 12..<36),
            "the reverse scroll uses the same source interval")
        var footer = second.pixels
        let tail = (height - 4) * width
        footer.replaceSubrange(tail..., with: first.pixels[tail...])
        footer[tail - width] = first.pixels[tail - width] ^ 255
        let pinned = Support.ScrollingSample(width: width, height: height, pixels: footer)
        suite.expect(Support.scrollingFixedBottomRows(previous: first, current: pinned, overlap: 5,
                                                      contentColumns: 0..<width) == 4
            && Support.scrollingFixedBottomRows(previous: first, current: pinned, overlap: 4,
                                                 contentColumns: 0..<width) == 0,
            "a fixed footer cannot consume the complete overlap")

        let tiles = Support.recognitionTiles(width: 25_000, height: 513)
        suite.expect(tiles.map { $0.ownedRows } == [0..<448, 448..<513],
                     "one extra row creates a final band with no ownership gap")
        func word(_ text: String, _ y: CGFloat, _ line: Int) -> Support.BandWord {
            let box = CGRect(x: 10, y: y, width: 10, height: 10)
            return .init(text: text, rect: box, lineBox: box, line: line)
        }
        let upper = word("read", 442, 1), lower = word("read", 444, 2)
        let merged = Support.mergedRecognition([[upper], [lower]], tiles: tiles)
        suite.expect(merged.words.map(\.line) == [2] && merged.runs?.count == 2,
                     "an exact seam tie keeps the lower word and both blur estimates")
        let partial = Support.mergedRecognition([[upper], nil], tiles: tiles)
        suite.expect(partial.words.map(\.text) == ["read"] && partial.runs == nil,
                     "a missing band preserves its neighbour and disables text-only masking")

        typealias Policy = ScreenshotCapturePolicy
        let parent = Policy.CaptureWindow(id: 1, ownerPID: 7, frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let child = Policy.CaptureWindow(id: 2, ownerPID: 7, frame: parent.frame.insetBy(dx: 4, dy: 4))
        let border = Policy.CaptureWindow(id: 3, ownerPID: 8, frame: parent.frame.insetBy(dx: -1, dy: -2),
                                          isUntitled: true)
        let stack = [child, border, parent]
        suite.expect(Policy.decorationWindowIDs(frontToBack: stack) == [3]
            && Policy.attachedCapturePlan(target: parent, frontToBack: stack)?.windowIDs == [1, 2],
            "a foreign border can sit between the target and a sheet without joining the capture")

        let date = Date(timeIntervalSince1970: 0)
        suite.expect(Support.expandFileNamePattern("%#\u{301}/%###:%%#", date: date, number: 7)
            == "7\u{301}-007-%7", "a combining accent survives numbering and path sanitisation")
        func file(_ name: String, _ size: Int64) -> Support.CopiedFilePruneCandidate {
            .init(url: URL(fileURLWithPath: "/fixture/" + name), date: date, bytes: size)
        }
        let current = file("z.png", 2), large = file("a.png", .max), small = file("b.png", 1)
        suite.expect(Support.copiedFilePruneVictims([small, current, large], preserving: current.url,
                                                   maximumCount: 2, maximumBytes: 3) == [large.url],
                     "an oversized candidate leaves room for a smaller copy")

        func record(_ id: String, _ seconds: Double, _ token: String) -> ScreenshotShareRecord {
            .init(id: id, endpoint: URL(string: "https://example.invalid")!,
                  expiresAt: date.addingTimeInterval(seconds), deleteToken: token)
        }
        let saved = record("active", 12, "saved")
        let next = record("later", 30, "new")
        let records = [saved, record("active", 12, "duplicate"), record("expired", 0, "old"),
                       record("later", 5, "earlier"), record("removed", 60, "deleted"), next]
        suite.expect(ScreenshotSharingSupport.activeRecords(records, removed: ["removed"], now: date)
            == [saved, next], "link refresh keeps the first token on ties and excludes expired or removed links")
    }
}
