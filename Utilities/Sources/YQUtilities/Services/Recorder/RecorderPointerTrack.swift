// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Read and write packed words with bounded record counts.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Where the pointer went, when it was pressed, and which pointer it was,
/// stored next to the master.
///
/// Packed binary rather than JSON because it is written while a recording is
/// running: ten minutes at 125 Hz is 75 000 samples, which is a megabyte here
/// and several as text. Positions are normalized to the recorded area, so a
/// later crop or a different export size cannot invalidate the track.
struct RecorderPointerTrack: Equatable {

    /// One pointer image the recording actually showed. Kept as PNG so the
    /// whole track is one file, and decoded only when something draws it.
    struct CursorShape: Equatable {
        var png: Data
        /// Where inside the image the pointer points, in the bitmap's own
        /// pixels from the top-left, which is what the window server reports
        /// and what AppKit gets wrong for the I-beam.
        var hotSpot: CGPoint
        /// The bitmap's size, which is also its size in screen points: the
        /// window server draws the base representation one pixel per point.
        var pointSize: CGSize

        var image: CGImage? {
            guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
    }

    var samples: [RecorderMotion.Sample]
    var clicks: [RecorderMotion.Click]
    var shapes: [CursorShape]
    /// The pointer size the window server was applying, straight from it
    /// rather than from a preference, so a large pointer is neither missed
    /// nor counted twice.
    var systemScale: Double
    /// Pixels per point of the recorded display, so a pointer measured in
    /// points can be drawn at the size it really occupied.
    var displayScale: Double

    init(samples: [RecorderMotion.Sample] = [],
         clicks: [RecorderMotion.Click] = [],
         shapes: [CursorShape] = [],
         systemScale: Double = 1,
         displayScale: Double = 2) {
        self.samples = samples
        self.clicks = clicks
        self.shapes = shapes
        self.systemScale = systemScale
        self.displayScale = displayScale
    }

    var isEmpty: Bool { samples.isEmpty }

    func shape(at index: Int) -> CursorShape? {
        shapes.indices.contains(index) ? shapes[index] : shapes.first
    }

    // MARK: - Encoding

    // VRPT v3 is a stream of little-endian 32-bit words interleaved
    // with unpadded PNGs. The version occupies only half of its word.
    private static let signature: UInt32 = 0x5450_5256
    private static let version: UInt32 = 3

    func encoded() -> Data {
        let fixed = 28 + 16 * samples.count + 8 * clicks.count
        var data = Data(capacity: shapes.reduce(fixed) { $0 + 20 + $1.png.count })

        func put(_ word: UInt32) {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        func number(_ value: Double) { put(Float(value).bitPattern) }

        put(Self.signature)
        put(Self.version)
        number(systemScale)
        number(displayScale)
        put(UInt32(samples.count))
        put(UInt32(clicks.count))
        put(UInt32(shapes.count))
        for sample in samples {
            number(sample.time)
            number(sample.point.x)
            number(sample.point.y)
            let index = UInt32(UInt16(clamping: sample.shapeIndex))
            put(sample.isPointerVisible ? index | 0x10000 : index)
        }
        for click in clicks {
            number(click.time)
            put(click.isDown ? 1 : 0)
        }
        for shape in shapes {
            number(shape.hotSpot.x)
            number(shape.hotSpot.y)
            number(shape.pointSize.width)
            number(shape.pointSize.height)
            put(UInt32(shape.png.count))
            data.append(shape.png)
        }
        return data
    }

    static func decoded(_ data: Data?) -> RecorderPointerTrack {
        guard let data, data.count >= 28 else { return Self() }
        return data.withUnsafeBytes { buffer in
            var reader = Reader(buffer: buffer)
            return reader.track()
        }
    }

    private struct Reader {
        let buffer: UnsafeRawBufferPointer
        var cursor = 0
        var remaining: Int { buffer.count - cursor }

        // The caller checks the complete record before consuming its words.
        // A PNG can leave the following shape at any byte alignment.
        mutating func word() -> UInt32 {
            defer { cursor += 4 }
            return UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))
        }

        mutating func number() -> Double { Double(Float(bitPattern: word())) }

        mutating func scale(or fallback: Double) -> Double {
            let value = number()
            return value.isFinite && value > 0 ? value : fallback
        }

        mutating func track() -> RecorderPointerTrack {
            guard word() == signature, word() & 0xffff == version else { return .init() }
            var result = RecorderPointerTrack(systemScale: scale(or: 1), displayScale: scale(or: 2))
            let motionCount = Int(word()), clickCount = Int(word()), shapeCount = Int(word())

            // Bound reservations by bytes present, including for partial flushes.
            let motions = min(motionCount, remaining / 16)
            result.samples.reserveCapacity(motions)
            for _ in 0..<motions {
                let time = number(), x = number(), y = number()
                let flags = word()
                if time.isFinite && x.isFinite && y.isFinite {
                    result.samples.append(.init(time: time, point: CGPoint(x: x, y: y),
                                                shapeIndex: Int(flags & 0xffff),
                                                isPointerVisible: flags >> 16 != 0))
                }
            }
            let clicks = min(clickCount, remaining / 8)
            result.clicks.reserveCapacity(clicks)
            for _ in 0..<clicks {
                let time = number()
                let pressed = word() != 0
                if time.isFinite { result.clicks.append(.init(time: time, isDown: pressed)) }
            }
            for _ in 0..<shapeCount {
                guard remaining >= 20 else { break }
                let x = number(), y = number(), width = number(), height = number()
                let length = Int(word())
                guard length > 0, length <= remaining else { break }
                let start = cursor
                cursor += length
                guard x.isFinite, y.isFinite, width > 0, height > 0 else { continue }
                result.shapes.append(.init(png: Data(buffer[start..<cursor]),
                                           hotSpot: CGPoint(x: x, y: y),
                                           pointSize: CGSize(width: width, height: height)))
            }
            return result
        }
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
