// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Add recorder effects regression fixtures.

import Foundation
import CoreGraphics

enum OrbitEffectsRegressionTests {
    static func run(_ suite: TestSuite) {
        gifBlocks(suite)
        pointerRecords(suite)
        timeline(suite)
        sprites(suite)
    }

    private static func gifBlocks(_ suite: TestSuite) {
        // A local table and a comment between the control and its image.
        let header = Array("GIF87a".utf8) + [2, 0, 1, 0, 0, 0, 0]
        let control: [UInt8] = [0x21, 0xf9, 4, 9, 7, 0, 1, 0]
        let comment: [UInt8] = [0x21, 0xfe, 2, 0x2c, 0x3b, 1, 0x21, 0]
        let frame: [UInt8] = [0x2c, 1, 0, 0, 0, 1, 0, 1, 0, 0xc0,
                              255, 0, 0, 0, 0, 255, 2, 2, 0x44, 1, 0]
        var bytes = Data([99])
        bytes.append(contentsOf: header + control + comment)
        bytes.append(contentsOf: frame + frame + [0x3b])
        let data = bytes.dropFirst()
        guard let parsed = try? RecorderGIFWriter.chunk(from: data), parsed.frames.count == 2 else {
            suite.expect(false, "GIF reader accepts local tables and sliced data")
            return
        }
        suite.expect(parsed.globalTable == nil && parsed.frames[0].localTable?.count == 6,
                     "a local palette does not become the global palette")
        suite.expect(parsed.frames.map(\.disposal) == [2, 0] && parsed.frames.map(\.transparency) == [1, 0],
                     "a comment preserves the next graphic control and only one image consumes it")
        suite.expect(parsed.frames[1].descriptor.last == 0xc0 && parsed.frames[0].pixels == Data(frame.suffix(5)),
                     "interlace and compressed bytes survive parsing")
        for index in [header.count + 6, header.count + control.count + comment.count + 1, data.count - 5] {
            var damaged = Data(data)
            damaged[index] = 255
            suite.expect((try? RecorderGIFWriter.chunk(from: damaged)) == nil,
                         "reject out-of-bounds palette index, offset or block length at \(index)")
        }
    }

    private static func pointerRecords(_ suite: TestSuite) {
        let shape = RecorderPointerTrack.CursorShape(png: Data([9, 8, 7]), hotSpot: .zero,
                                                     pointSize: CGSize(width: 5, height: 7))
        let track = RecorderPointerTrack(
            samples: [.init(time: .nan, point: .zero),
                      .init(time: 1.5, point: CGPoint(x: 0.25, y: 1), shapeIndex: 70000, isPointerVisible: false)],
            clicks: [.init(time: 2, isDown: false)], shapes: [shape, shape],
            systemScale: -1, displayScale: .infinity)
        let bytes = track.encoded()
        suite.expect(bytes.count == 114 && bytes.prefix(8) == Data([86, 82, 80, 84, 3, 0, 0, 0]),
                     "VRPT v3 keeps its fixed-width records and length-prefixed PNGs")
        let slice = (Data([0]) + bytes).dropFirst()
        let restored = RecorderPointerTrack.decoded(slice)
        suite.expect(restored.samples == [.init(time: 1.5, point: CGPoint(x: 0.25, y: 1),
                                                shapeIndex: 65535, isPointerVisible: false)],
                     "bad motion records do not shift later samples or visibility flags")
        suite.expect(restored.systemScale == 1 && restored.displayScale == 2,
                     "invalid scales fall back independently")
        suite.expect(restored.shapes == [shape, shape] && restored.clicks == track.clicks,
                     "an odd-length payload can precede another cursor header")
        let partial = RecorderPointerTrack.decoded(slice.dropLast())
        suite.expect(partial.shapes == [shape] && partial.shape(at: 123) == shape,
                     "a partial PNG preserves the last complete cursor and its fallback")
    }

    private static func timeline(_ suite: TestSuite) {
        let caption = RecorderTextOverlay(text: String(repeating: "👩🏽‍💻", count: 201), start: -4, end: 2, size: .nan)
        let result = caption.sanitized(duration: 1)
        suite.expect(result?.text.count == 200 && result?.start == 0 && result?.end == 1
                     && result?.size == 0.06 && result?.id == caption.id, "caption clipping preserves graphemes and identity")
        let logo = RecorderImageOverlay(path: "/logo ", start: -2, end: 3, size: .infinity, opacity: .nan)
        let mark = logo.sanitized(duration: 0.2)
        suite.expect(mark?.path == logo.path && mark?.opacity == 1 && mark?.size == 0.18,
                     "a minimum-length image keeps the exact path and replaces non-finite settings")
        let blur = RecorderBlurRegion(start: -1, end: 4, rect: CGRect(x: -0.25, y: 0.5, width: 0.5, height: 1))
        let clipped = blur.sanitized(duration: 2)
        suite.expect(clipped?.covers(2) == true && clipped?.pixelRect(in: CGSize(width: 17, height: 11))
                     == CGRect(x: 0, y: 0, width: 5, height: 6), "blur covers the last instant and rounds outwards")
        for (i, anchor) in RecorderTextOverlay.Anchor.allCases.enumerated() {
            let origin = anchor.origin(of: CGSize(width: 20, height: 10), in: CGSize(width: 200, height: 100))
            suite.expect(origin == CGPoint(x: 5 + 85 * (i % 3), y: 85 - 40 * (i / 3)),
                         "anchor \(anchor) respects the inset and flipped vertical axis")
        }
    }

    private static func sprites(_ suite: TestSuite) {
        let first = RecorderCursorSprite.arrow(pixelSize: 28)
        let ring = RecorderCursorSprite.ring(radius: 12, lineWidth: 2, alpha: 0.5)
        suite.expect(first?.width == 28 && first?.height == 40 && ring?.width == 28 && ring?.height == 28,
                     "equal widths do not cause a ring to reuse the arrow")
        suite.expect(first === RecorderCursorSprite.arrow(pixelSize: 28.1), "rounded arrow sizes share pixels")
        RecorderCursorSprite.clearCache()
        suite.expect(first !== RecorderCursorSprite.arrow(pixelSize: 28), "clearing sprites drops the cached image")
    }
}
