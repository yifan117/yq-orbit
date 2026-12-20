// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Parse GIF records in place and track the active frame source.
// Modified by YQ Software Solutions on 2026-12-20: Parse each encoded GIF chunk directly from ImageIO storage.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// ImageIO's multi-image GIF encoder builds one palette for a clip and stores
/// only the changed part of each later frame, but it holds every frame until
/// it finalizes. Frames therefore go through it in chunks: each chunk is one
/// multi-image destination, and its frames are appended to the file on disk
/// before the next chunk starts. A clip that fits in one chunk keeps exactly
/// what that encoder made. A longer one starts each chunk on a full picture,
/// and frames whose chunk palette differs from the file's carry it locally,
/// which GIF89a permits for every image.
///
/// We retain the native encoder's palettes, offsets, disposal, transparency
/// and LZW data rather than implementing a color quantizer or compressor.
final class RecorderGIFWriter {
    enum Failure: Error { case invalidFrame, closed, empty }

    /// Small frames keep the native encoder's 300-frame chunks. Large frames
    /// flush sooner to bound pending decoded pixels; ImageIO's working data,
    /// encoded bytes and the previous chunk's final frame are additional.
    static let framesPerChunk = 300
    private static let maximumPendingBytes = 500.0 * 1024 * 1024

    private let file: FileHandle
    private let fps: Int
    private let chunkLength: Int
    private var pending: [CGImage] = []
    private var pendingBytes = 0.0
    /// The last frame of the previous chunk. It is written once the next
    /// chunk shows whether it has to clear the canvas behind it.
    private var held: (picture: Picture, image: CGImage)?
    private struct Canvas: Equatable {
        let width: Int
        let height: Int

        init(_ width: Int, _ height: Int) throws {
            guard (1...65535).contains(width), (1...65535).contains(height) else {
                throw Failure.invalidFrame
            }
            self.width = width
            self.height = height
        }
    }

    private enum Input {
        case empty, raster(Canvas), indexed(Canvas?), closed
    }

    private var input: Input = .empty
    private var globalTable: Data?
    private var headerWritten = false
    private var emitted = 0

    init(url: URL, fps: Int, framesPerChunk: Int = RecorderGIFWriter.framesPerChunk) throws {
        guard (1...100).contains(fps), framesPerChunk > 0 else { throw Failure.invalidFrame }
        self.fps = fps
        chunkLength = framesPerChunk
        // The scratch folder is private. The file keeps the ordinary mode, so
        // the saved copy can be shared like any other export.
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        file = try FileHandle(forWritingTo: url)
    }

    deinit { try? file.close() }

    func append(_ image: CGImage) throws {
        switch input {
        case .closed, .indexed: throw Failure.closed
        case .empty: input = .raster(try Canvas(image.width, image.height))
        case .raster(let size):
            guard image.width == size.width, image.height == size.height else { throw Failure.invalidFrame }
        }
        let bytes = Double(image.bytesPerRow) * Double(image.height)
        if !pending.isEmpty, pendingBytes + bytes > Self.maximumPendingBytes { try flush() }
        pending.append(image)
        pendingBytes += bytes
        if pending.count >= chunkLength || pendingBytes >= Self.maximumPendingBytes { try flush() }
    }

    func finish() throws {
        if case .closed = input { throw Failure.closed }
        try flush()
        guard held != nil || emitted > 0 else { throw Failure.empty }
        if let last = held { try emit(last.picture) }
        held = nil
        try file.write(contentsOf: Data([0x3B]))
        try file.synchronize()
        try file.close()
        input = .closed
    }

    /// Indexed, opaque frames from the fast encoder. Their delta transparency
    /// retains the previous picture; a palette change starts a full picture.
    func appendEncodedFrames(_ chunks: [Chunk]) throws {
        var expected: Canvas?
        switch input {
        case .empty: input = .indexed(nil)
        case .indexed(let size): expected = size
        case .raster, .closed: throw Failure.closed
        }

        for chunk in chunks {
            let size = try Canvas(chunk.width, chunk.height)
            guard chunk.frames.count == 1, let frame = chunk.frames.first, frame.disposal == 1 else {
                throw Failure.invalidFrame
            }
            if let expected {
                guard expected == size else { throw Failure.invalidFrame }
            } else {
                // A delta has no reference until a complete picture arrives.
                guard frame.covers(width: size.width, height: size.height) else { throw Failure.invalidFrame }
                expected = size
                input = .indexed(size)
            }
            if !headerWritten { try writeHeader(chunk) }
            try emit(picture(for: frame, in: chunk))
        }
    }

    static func palette(for thumbnails: [CGImage]) throws -> Data {
        guard !thumbnails.isEmpty, let palette = try encode(thumbnails).globalTable
        else { throw Failure.invalidFrame }
        return palette
    }

    private func flush() throws {
        guard !pending.isEmpty, case .raster(let canvas) = input else { return }
        // ImageIO's autoreleased quantizer and frame data must be released on
        // every chunk, including exports run on a long-lived worker task.
        try autoreleasepool {
            let chunk = try Self.encode(pending)
            guard chunk.width == canvas.width, chunk.height == canvas.height,
                  chunk.frames.count == pending.count else { throw Failure.invalidFrame }
            if !headerWritten { try writeHeader(chunk) }
            if var previous = held {
                // A chunk opens on a full picture. Wherever that picture is
                // transparent, the previous chunk's last frame must not show
                // through, so it becomes a whole picture that clears the
                // canvas once its time is up.
                if !chunk.frames[0].covers(width: canvas.width, height: canvas.height)
                    || Self.hasTransparency(pending[0]) {
                    previous.picture = try clearingPicture(of: previous.image)
                }
                try emit(previous.picture)
            }
            // Each picture is written as soon as it is built, so the chunk's
            // encoded bytes are not copied once more.
            for frame in chunk.frames.dropLast() { try emit(picture(for: frame, in: chunk)) }
            let last = try picture(for: chunk.frames[chunk.frames.count - 1], in: chunk)
            self.held = (last, pending[pending.count - 1])
        }
        pending.removeAll()
        pendingBytes = 0
    }

    private func writeHeader(_ chunk: Chunk) throws {
        var header = Data("GIF89a".utf8)
        header.append(contentsOf: Self.word(chunk.width) + Self.word(chunk.height))
        header.append(chunk.screen)
        if let table = chunk.globalTable { header.append(table) }
        // Infinite animation loop, matching the previous exporter.
        header.append(contentsOf: [0x21, 0xFF, 11])
        header.append(Data("NETSCAPE2.0".utf8))
        header.append(contentsOf: [3, 1, 0, 0, 0])
        try file.write(contentsOf: header)
        globalTable = chunk.globalTable
        headerWritten = true
    }

    private func picture(for frame: Frame, in chunk: Chunk) throws -> Picture {
        var descriptor = frame.descriptor
        var palette = frame.localTable
        if palette == nil {
            guard let inherited = chunk.globalTable else { throw Failure.invalidFrame }
            if inherited != globalTable {
                // Promote the chunk table to a local one, preserving the
                // interlace and sort flags on this particular image.
                let flags = descriptor.startIndex + 9
                guard let screen = chunk.screen.first, descriptor.indices.contains(flags) else {
                    throw Failure.invalidFrame
                }
                descriptor[flags] = 0x80 | (descriptor[flags] & 0x60) | (screen & 7)
                palette = inherited
            }
        }
        return Picture(disposal: frame.disposal, frame: frame, descriptor: descriptor, palette: palette)
    }

    private func clearingPicture(of image: CGImage) throws -> Picture {
        let single = try Self.encode([image])
        guard case .raster(let canvas) = input, single.frames.count == 1,
              single.frames[0].covers(width: canvas.width, height: canvas.height) else {
            throw Failure.invalidFrame
        }
        var cleared = try picture(for: single.frames[0], in: single)
        cleared.disposal = 2
        return cleared
    }

    private func emit(_ picture: Picture) throws {
        // GIF ticks are centiseconds. Quantize the cumulative clock, not
        // each delay, so 12/15 fps do not drift over a long recording.
        // The delay pattern repeats every second. Work within that second
        // using integer half-up rounding even for rates that do not divide 100.
        let phase = emitted % fps
        let roundedStart = (phase * 100 + fps / 2) / fps
        let delay = ((phase + 1) * 100 + fps / 2) / fps - roundedStart
        // Assemble the control record and compressed image in one buffer.
        let frame = picture.frame
        let prefixSize = 8 + picture.descriptor.count + (picture.palette?.count ?? 0)
        var block = Data(capacity: prefixSize + frame.pixels.count)
        let flags = ((picture.disposal & 7) << 2) | frame.transparency
        block.append(contentsOf: [0x21, 0xf9, 4, flags])
        block.append(contentsOf: Self.word(delay))
        block.append(contentsOf: [frame.transparentIndex, 0])
        block.append(picture.descriptor)
        if let palette = picture.palette { block.append(palette) }
        block.append(frame.pixels)
        try file.write(contentsOf: block)
        emitted += 1
    }

    private static func encode(_ images: [CGImage]) throws -> Chunk {
        let storage = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            storage, UTType.gif.identifier as CFString, images.count, nil
        ) else { throw Failure.invalidFrame }
        for frame in images {
            CGImageDestinationAddImage(destination, frame, nil)
        }
        guard CGImageDestinationFinalize(destination) else { throw Failure.invalidFrame }

        // Read ImageIO's buffer directly. GIFReader copies the fields retained by Chunk.
        return try withExtendedLifetime(storage) {
            let bytes = UnsafeRawBufferPointer(start: storage.bytes, count: storage.length)
            var reader = GIFReader(bytes: bytes)
            return try reader.read()
        }
    }

    /// Whether any pixel is less than opaque. Only the opening picture of a
    /// chunk is checked, once per chunk.
    private static func hasTransparency(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        // Unknown is treated as transparent: clearing is always correct.
        guard drawn else { return true }
        return stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] < 255 }
    }

    private struct Picture {
        var disposal: UInt8
        let frame: Frame
        let descriptor: Data
        let palette: Data?
    }

    struct Frame {
        let disposal: UInt8
        let transparency: UInt8
        let transparentIndex: UInt8
        let left: Int
        let top: Int
        let width: Int
        let height: Int
        /// The ten-byte image descriptor, from the separator to its flags.
        let descriptor: Data
        let localTable: Data?
        /// LZW minimum code size, data sub-blocks and their terminator.
        let pixels: Data

        func covers(width: Int, height: Int) -> Bool {
            left == 0 && top == 0 && self.width == width && self.height == height
        }
    }

    struct Chunk {
        let width: Int
        let height: Int
        /// Logical screen flags, background index and aspect ratio.
        let screen: Data
        let globalTable: Data?
        let frames: [Frame]
    }

    /// Parses native ImageIO GIF output. Reject missing palettes, frames
    /// outside the canvas and truncated sub-blocks rather than publishing a
    /// broken animation. The compressed bytes and interlace flag are kept
    /// verbatim.
    static func chunk(from data: Data) throws -> Chunk {
        try data.withUnsafeBytes { bytes in
            var reader = GIFReader(bytes: bytes)
            return try reader.read()
        }
    }

    /// Borrow the encoded buffer only during parsing. Copy just the fields
    /// that escape, including when the encoder owns the underlying memory.
    private struct GIFReader {
        let bytes: UnsafeRawBufferPointer
        var position = 0

        struct Control {
            var flags: UInt8 = 0
            var index: UInt8 = 0
        }

        mutating func read() throws -> Chunk {
            let signature = try take(6)
            guard signature == Data("GIF89a".utf8) || signature == Data("GIF87a".utf8) else {
                throw Failure.invalidFrame
            }
            let canvas = try Canvas(word(), word())
            let screen = try take(3)
            let global = try table(screen[0])
            var control = Control()
            var images = [Frame]()
            while true {
                switch try byte() {
                case 0x3b:
                    guard !images.isEmpty, position == bytes.count else { throw Failure.invalidFrame }
                    return Chunk(width: canvas.width, height: canvas.height, screen: screen,
                                 globalTable: global, frames: images)
                case 0x21:
                    if try byte() == 0xf9 {
                        let record = try take(6)
                        guard record[0] == 4, record[5] == 0 else { throw Failure.invalidFrame }
                        control = Control(flags: record[1], index: record[4])
                    } else {
                        try skipPayload()
                    }
                case 0x2c:
                    images.append(try image(on: canvas, global: global, control: control))
                    control = Control()
                default: throw Failure.invalidFrame
                }
            }
        }

        mutating func image(on canvas: Canvas, global: Data?, control: Control) throws -> Frame {
            let start = position - 1
            let x = try word(), y = try word()
            let size = try Canvas(word(), word())
            guard x + size.width <= canvas.width, y + size.height <= canvas.height else {
                throw Failure.invalidFrame
            }
            let packed = try byte()
            let descriptor = Data(bytes[start..<position])
            let local = try table(packed)
            let transparent = control.flags & 1
            let payload = position
            guard let colors = local ?? global,
                  transparent == 0 || Int(control.index) < colors.count / 3,
                  (2...8).contains(try byte()) else { throw Failure.invalidFrame }
            try skipPayload()
            return Frame(disposal: (control.flags >> 2) & 7, transparency: transparent,
                         transparentIndex: control.index, left: x, top: y,
                         width: size.width, height: size.height, descriptor: descriptor,
                         localTable: local, pixels: Data(bytes[payload..<position]))
        }

        mutating func byte() throws -> UInt8 {
            guard position < bytes.count else { throw Failure.invalidFrame }
            defer { position += 1 }
            return bytes[position]
        }

        mutating func word() throws -> Int {
            let low = try byte()
            return try Int(low) + 256 * Int(byte())
        }

        mutating func take(_ length: Int) throws -> Data {
            guard length <= bytes.count - position else { throw Failure.invalidFrame }
            defer { position += length }
            return Data(bytes[position..<(position + length)])
        }

        mutating func table(_ packed: UInt8) throws -> Data? {
            guard packed & 0x80 != 0 else { return nil }
            return try take(6 << Int(packed & 7))
        }

        mutating func skipPayload() throws {
            while true {
                let count = try Int(byte())
                if count == 0 { return }
                guard count <= bytes.count - position else { throw Failure.invalidFrame }
                position += count
            }
        }
    }

    private static func word(_ value: Int) -> [UInt8] {
        [UInt8(value & 255), UInt8((value >> 8) & 255)]
    }
}
