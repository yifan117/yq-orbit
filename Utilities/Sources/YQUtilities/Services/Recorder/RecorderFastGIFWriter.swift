// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 — Separate shared pipelines from the per-export render target.
// YQ modification 2026-12-20: Pair previews with sources, refine ordered palettes and distribute compression dynamically.

import AVFoundation
import CoreImage
import Foundation
@preconcurrency import Metal
import RecorderGIFCodec

/// Palette mapping stays on the GPU. Only indexed pixels cross to the CPU,
/// where independent frames compress in parallel and stream out in order.
/// One batch can compress while the producer prepares the next batch.
final class RecorderFastGIFWriter {
    enum Failure: Error { case unavailable, cancelled }

    private let resources: Resources
    private let writer: RecorderGIFWriter
    private let texture: MTLTexture
    private let width: Int
    private let height: Int
    let framesPerBatch: Int
    private let sourceByteLimit: Int
    private let isCancelled: @Sendable () -> Bool
    private struct Source {
        let frame: CIImage
        let preview: CGImage
    }
    private var pending: [Source] = []
    private var pendingSourceBytes = 0
    private var inFlight: Compression?
    private var lastIndexed: (colors: [UInt32], pixels: MTLBuffer)?

    init?(writer: RecorderGIFWriter, size: CGSize, sourceByteLimit: Int = 400_000_000,
          isCancelled: @escaping @Sendable () -> Bool) {
        let side = 1...8192
        guard sourceByteLimit > 0,
              let width = Int(exactly: size.width), side.contains(width),
              let height = Int(exactly: size.height), side.contains(height),
              let resources = Resources.shared,
              let texture = resources.makeTexture(width: width, height: height) else { return nil }

        self.writer = writer
        self.resources = resources
        self.texture = texture
        self.width = width
        self.height = height
        self.sourceByteLimit = sourceByteLimit
        self.isCancelled = isCancelled
        // Each index occupies one byte. The side limits cap a single
        // frame at 8192² bytes, independently of the source buffer budget.
        let indexedBytesPerFrame = width * height
        framesPerBatch = min(16, max(1, 120_000_000 / indexedBytesPerFrame))
    }

    deinit { inFlight?.wait() }

    func append(_ image: CIImage, sourceBytes: Int) throws {
        try checkCancellation()
        // A lazy CIImage retains its pixel buffer, including plane padding.
        // Flush before retaining a frame that would exceed the source budget.
        guard sourceBytes >= 0, sourceBytes <= sourceByteLimit else { throw Failure.unavailable }
        if pendingSourceBytes > sourceByteLimit - sourceBytes { try flush() }
        let scale = min(1, 128 / CGFloat(max(width, height)))
        let bounds = CGRect(x: 0, y: 0, width: max(1, Int(CGFloat(width) * scale)),
                            height: max(1, Int(CGFloat(height) * scale)))
        let picture = autoreleasepool {
            resources.context.createCGImage(
                image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)), from: bounds)
        }
        guard let picture else { throw Failure.unavailable }
        pending.append(Source(frame: image, preview: picture))
        pendingSourceBytes += sourceBytes
        if pending.count >= framesPerBatch { try flush() }
    }

    func finish() throws {
        try flush()
        try drain()
        try checkCancellation()
        try writer.finish()
    }

    private func checkCancellation() throws {
        if isCancelled() { throw Failure.cancelled }
    }

    private func drain() throws {
        // A failed write can leave a partial batch on disk. Never retry it.
        defer { inFlight = nil }
        guard let frames = try inFlight?.frames() else { return }
        try checkCancellation()
        try writer.appendEncodedFrames(frames)
    }

    private func flush() throws {
        guard !pending.isEmpty else { return }
        try autoreleasepool { try flushBatch() }
    }

    /// Indices 0...254 are opaque. Keep discovery order even when ImageIO
    /// pads a table with repeated colours. A superset from the last batch
    /// can be reused without invalidating its pixel indices.
    private struct Palette {
        private(set) var colors: [UInt32]
        private var used: Set<UInt32>

        init(table: Data, previous: [UInt32]?) throws {
            guard (6...768).contains(table.count), table.count.isMultiple(of: 3) else {
                throw Failure.unavailable
            }
            var ordered: [UInt32] = []
            var seen = Set<UInt32>()
            var bytes = table.makeIterator()
            while ordered.count < 255, let r = bytes.next(), let g = bytes.next(), let b = bytes.next() {
                let rgb = (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
                if seen.insert(rgb).inserted { ordered.append(rgb) }
            }
            if let previous, seen.isSubset(of: previous) {
                colors = previous
                used = Set(previous)
            } else {
                colors = ordered
                used = seen
            }
        }

        /// A nonzero bin holds RGB + 1. Only the first pass may grow
        /// the table. The second must prove all colours meet tolerance.
        mutating func refine(_ bins: UnsafeBufferPointer<UInt32>, retry: Bool) throws -> Bool {
            guard bins.first == 0 else { throw Failure.unavailable }
            let original = colors.count
            for value in bins.dropFirst() where value != 0 {
                guard !retry, colors.count < 255, used.insert(value - 1).inserted else {
                    throw Failure.unavailable
                }
                colors.append(value - 1)
            }
            return colors.count > original
        }

        mutating func codecTable() -> Data {
            if colors.count == 1 { colors.append(colors[0]) }
            var table = Data(capacity: colors.count * 3)
            for color in colors {
                table.append(UInt8(truncatingIfNeeded: color >> 16))
                table.append(UInt8(truncatingIfNeeded: color >> 8))
                table.append(UInt8(truncatingIfNeeded: color))
            }
            return table
        }
    }

    private func flushBatch() throws {
        try checkCancellation()
        guard let table = try? RecorderGIFWriter.palette(for: pending.map(\.preview)) else {
            throw Failure.unavailable
        }
        var palette = try Palette(table: table, previous: lastIndexed?.colors)
        var lookup = try makeLookup(palette.colors)
        let indexed = try pending.map { source in
            try checkCancellation()
            return try autoreleasepool {
                try indices(for: source.frame, palette: &palette, lookup: &lookup)
            }
        }
        pending.removeAll(keepingCapacity: true)
        pendingSourceBytes = 0
        let bytes = palette.codecTable()

        // Keep at most one compression job alive and commit in producer order.
        try drain()
        try checkCancellation()
        let reference = lastIndexed.flatMap { palette.colors.starts(with: $0.colors) ? $0.pixels : nil }
        inFlight = Compression(buffers: indexed, previous: reference, width: width, height: height,
                               palette: bytes, isCancelled: isCancelled)
        if let last = indexed.last { lastIndexed = (palette.colors, last) }
    }

    private func makeLookup(_ palette: [UInt32]) throws -> MTLBuffer {
        guard let colors = palette.withUnsafeBytes({ data in
            resources.device.makeBuffer(bytes: data.baseAddress!, length: data.count, options: .storageModeShared)
        }), let lookup = resources.device.makeBuffer(length: 262_144 * MemoryLayout<UInt32>.stride,
                                                      options: .storageModePrivate),
              let command = resources.queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { throw Failure.unavailable }
        encoder.setComputePipelineState(resources.lookup)
        encoder.setBuffer(colors, offset: 0, index: 0)
        encoder.setBuffer(lookup, offset: 0, index: 1)
        var count = UInt32(palette.count)
        encoder.setBytes(&count, length: MemoryLayout<UInt32>.size, index: 2)
        encoder.dispatchThreads(MTLSize(width: 262_144, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw Failure.unavailable }
        return lookup
    }

    private func indices(for image: CIImage, palette: inout Palette, lookup: inout MTLBuffer) throws -> MTLBuffer {
        // The first word flags transparency. The remaining 8×8×8 bins collect
        // actual colors that the thumbnail palette could not represent.
        let wordCount = 1 + 8 * 8 * 8
        guard let pixels = resources.device.makeBuffer(length: width * height, options: .storageModeShared),
              let misses = resources.device.makeBuffer(length: wordCount * MemoryLayout<UInt32>.stride,
                                                       options: .storageModeShared) else { throw Failure.unavailable }
        let words = UnsafeBufferPointer(start: misses.contents().bindMemory(to: UInt32.self, capacity: wordCount),
                                        count: wordCount)
        for pass in 0...1 {
            try checkCancellation()
            memset(misses.contents(), 0, misses.length)
            guard let command = resources.queue.makeCommandBuffer() else { throw Failure.unavailable }
            if pass == 0 {
                let flipped = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                                                       tx: 0, ty: CGFloat(height)))
                resources.context.render(flipped, to: texture, commandBuffer: command,
                    bounds: CGRect(x: 0, y: 0, width: width, height: height),
                    colorSpace: CGColorSpaceCreateDeviceRGB())
            }
            guard let encoder = command.makeComputeCommandEncoder() else { throw Failure.unavailable }
            encoder.setComputePipelineState(resources.mapping)
            encoder.setTexture(texture, index: 0)
            encoder.setBuffer(lookup, offset: 0, index: 0)
            encoder.setBuffer(pixels, offset: 0, index: 1)
            encoder.setBuffer(misses, offset: 0, index: 2)
            // A sparse palette can afford to recover subtler screen details.
            var tolerance: UInt32 = pass == 0 && palette.colors.count <= 16 ? 4 : 31
            encoder.setBytes(&tolerance, length: MemoryLayout<UInt32>.size, index: 3)
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                   threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else { throw Failure.unavailable }
            guard try palette.refine(words, retry: pass != 0) else { return pixels }
            lookup = try makeLookup(palette.colors)
        }
        throw Failure.unavailable
    }

    /// Immutable Metal/Core Image resources are safe to share between exports.
    private final class Resources: @unchecked Sendable {
        static let shared = Resources()
        let device: MTLDevice
        let queue: MTLCommandQueue
        let context: CIContext
        let lookup: MTLComputePipelineState
        let mapping: MTLComputePipelineState

        private init?() {
            guard let device = MTLCreateSystemDefaultDevice(),
                  let queue = device.makeCommandQueue(),
                  let kernels = try? Self.pipelines(on: device) else { return nil }

            self.device = device
            self.queue = queue
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
            lookup = kernels.lookup
            mapping = kernels.mapping
        }

        private static func pipelines(on device: MTLDevice) throws
            -> (lookup: MTLComputePipelineState, mapping: MTLComputePipelineState) {
            let library = try device.makeLibrary(source: source, options: nil)
            guard let lookup = library.makeFunction(name: "make_lookup"),
                  let mapping = library.makeFunction(name: "map_pixels") else { throw Failure.unavailable }
            return try (device.makeComputePipelineState(function: lookup),
                        device.makeComputePipelineState(function: mapping))
        }

        func makeTexture(width: Int, height: Int) -> MTLTexture? {
            let target = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            target.storageMode = .private
            target.usage = [.shaderRead, .shaderWrite, .renderTarget]
            return device.makeTexture(descriptor: target)
        }

        private static let source = """
        #include <metal_stdlib>
        using namespace metal;
        uint3 channels(uint rgb) {
            return uint3((rgb >> 16) & 255u, (rgb >> 8) & 255u, rgb & 255u);
        }
        kernel void make_lookup(device const uint* colors [[buffer(0)]],
            device uint* lookup [[buffer(1)]], constant uint& count [[buffer(2)]],
            uint i [[thread_position_in_grid]]) {
            if (i >= 262144) return;
            float3 color = float3((i >> 12) & 63, (i >> 6) & 63, i & 63) / 63.0;
            float best = 1e9;
            uint index = 0;
            for (uint j = 0; j < count; ++j) {
                float3 delta = color - float3(channels(colors[j])) / 255.0;
                float error = dot(delta * delta, float3(2, 4, 1));
                if (error < best) { best = error; index = j; }
            }
            lookup[i] = (index << 24) | colors[index];
        }
        kernel void map_pixels(texture2d<float, access::read> source [[texture(0)]],
            device const uint* lookup [[buffer(0)]], device uchar* output [[buffer(1)]],
            device atomic_uint* misses [[buffer(2)]], constant uint& tolerance [[buffer(3)]],
            uint2 p [[thread_position_in_grid]]) {
            if (p.x >= source.get_width() || p.y >= source.get_height()) return;
            float4 pixel = source.read(p);
            if (pixel.a < 1.0) atomic_store_explicit(&misses[0], 1u, memory_order_relaxed);
            uint3 color = uint3(clamp(pixel.rgb, 0.0, 1.0) * 63.0 + 0.5);
            uint match = lookup[(color.r << 12) | (color.g << 6) | color.b];
            output[p.y * source.get_width() + p.x] = uchar(match >> 24);
            uint3 rgb = uint3(pixel.rgb * 255.0 + 0.5);
            // At most 31 of 255 levels per channel. A rare screen detail
            // outside that range must enter the palette or go through ImageIO.
            uint3 chosen = channels(match);
            if (any(max(rgb, chosen) - min(rgb, chosen) > uint3(tolerance))) {
                uint bin = ((rgb.r >> 5) << 6) | ((rgb.g >> 5) << 3) | (rgb.b >> 5);
                uint packed = (rgb.r << 16) | (rgb.g << 8) | rgb.b;
                atomic_fetch_max_explicit(&misses[1 + bin], packed + 1u, memory_order_relaxed);
            }
        }
        """
    }

    /// The worker owns its buffers. A DispatchGroup wait establishes visibility
    /// of its result before the serial producer reads it or releases the batch.
    private final class Compression: @unchecked Sendable {
        // One CPU batch at a time across exports; each batch itself uses up to
        // eight workers. A dedicated queue also keeps this work independent
        // of the cooperative task threads waiting for an ordered result.
        private static let queue = DispatchQueue(label: "recorder.gif.compression", qos: .userInitiated)
        private let group = DispatchGroup()
        // Workers claim the next frame as soon as they finish. This avoids
        // assigning all of the expensive frames to one worker on periodic edits.
        private let lock = NSLock()
        private var next = 0
        private var results: [Result<RecorderGIFWriter.Chunk, Error>?]

        init(buffers: [MTLBuffer], previous: MTLBuffer?, width: Int, height: Int, palette: Data,
             isCancelled: @escaping @Sendable () -> Bool) {
            // Keep the inputs only until all workers join. The producer
            // retains the final indexed frame separately for the next delta.
            let batch = Batch(buffers: buffers, previous: previous, width: width, height: height,
                              palette: palette, isCancelled: isCancelled)
            results = Array(repeating: nil, count: buffers.count)
            Self.queue.async(group: group) { [self] in
                DispatchQueue.concurrentPerform(iterations: min(8, batch.buffers.count)) { _ in
                    while let index = self.claim() {
                        let frame = autoreleasepool { Result { try batch.encode(index) } }
                        self.lock.withLock { self.results[index] = frame }
                    }
                }
            }
        }

        private func claim() -> Int? {
            lock.withLock {
                guard next < results.count else { return nil }
                defer { next += 1 }
                return next
            }
        }

        private struct Batch: @unchecked Sendable {
            let buffers: [MTLBuffer]
            let previous: MTLBuffer?
            let width: Int
            let height: Int
            let palette: Data
            let isCancelled: @Sendable () -> Bool

            func encode(_ index: Int) throws -> RecorderGIFWriter.Chunk {
                if isCancelled() { throw Failure.cancelled }
                let reference = index == 0 ? previous : buffers[index - 1]
                let current = buffers[index].contents().assumingMemoryBound(to: UInt8.self)
                let prior = reference.map { UnsafePointer($0.contents().assumingMemoryBound(to: UInt8.self)) }
                var count = 0
                let output = palette.withUnsafeBytes { raw in
                    RecorderGIFCodecEncode(current, prior, width * height, UInt32(width), UInt32(height),
                                           raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count, &count)
                }
                guard let output, count > 0 else { throw Failure.unavailable }
                let gif = Data(bytesNoCopy: output, count: count, deallocator: .free)
                guard let chunk = try? RecorderGIFWriter.chunk(from: gif) else { throw Failure.unavailable }
                return chunk
            }
        }

        func wait() { group.wait() }

        func frames() throws -> [RecorderGIFWriter.Chunk] {
            wait()
            return try results.map { result in
                guard let result else { throw Failure.unavailable }
                return try result.get()
            }
        }
    }
}
