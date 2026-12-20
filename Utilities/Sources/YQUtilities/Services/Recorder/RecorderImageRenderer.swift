// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Share raster allocation and cost accounting across the recorder renderers.

import CoreGraphics
import Foundation

/// Turns an overlay's picture into the pixels a frame composites, once.
///
/// The same bargain the caption renderer makes: the file is read and resized
/// while the plan is built, so every frame after that is a composite of a
/// texture already at the size it is drawn. Sizes repeat as soon as anything
/// else about the edit changes, which is what the cache is for; it is held to
/// a budget in pixels rather than in entries, because one mark covering most
/// of a 4K frame is worth as much memory as a hundred captions.
enum RecorderImageRenderer {

    private struct Source: Hashable {
        let path: String
        let width: Int
        let height: Int
        let bytes: Int
        let modified: Date?
    }

    private static let cache = RecorderRasterCache<Source>(limit: 24_000_000) { $0.width * $0.height }

    static func image(for overlay: RecorderImageOverlay, canvas: CGSize) -> CGImage? {
        let url = URL(fileURLWithPath: overlay.path)
        let fields: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let file = try? url.resourceValues(forKeys: fields), file.isRegularFile == true,
              let source = MediaSupport.imageDisplaySize(at: url),
              let target = RecorderImageOverlay.drawnSize(source: source, size: overlay.size, canvas: canvas),
              MediaSupport.imageRenderSizeIsSafe(target) else { return nil }
        let key = Source(path: overlay.path, width: Int(target.width), height: Int(target.height),
                         bytes: file.fileSize ?? 0, modified: file.contentModificationDate)
        return cache.image(key) {
            guard let thumbnail = MediaSupport.imageThumbnail(at: url, maxPixel: max(key.width, key.height)),
                  let bitmap = RecorderRaster.context(target) else { return nil }
            bitmap.interpolationQuality = .high
            bitmap.draw(thumbnail, in: CGRect(origin: .zero, size: target))
            return bitmap.makeImage()
        }
    }
}

/// All of the recorder's overlay textures use premultiplied sRGB.
enum RecorderRaster {
    static func context(_ size: CGSize) -> CGContext? {
        guard let width = Int(exactly: size.width), let height = Int(exactly: size.height),
              width > 0, height > 0, let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

/// Render outside the lock. Concurrent misses share the first published
/// raster and charge its cost only once. The next miss after crossing the
/// budget starts a fresh cache, keeping the previous eviction thresholds.
final class RecorderRasterCache<Key: Hashable>: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private let cost: @Sendable (CGImage) -> Int
    private var rasters: [Key: CGImage] = [:]
    private var total = 0

    init(limit: Int, cost: @escaping @Sendable (CGImage) -> Int = { _ in 1 }) {
        self.limit = limit
        self.cost = cost
    }

    func image(_ key: Key, draw: () -> CGImage?) -> CGImage? {
        if let existing = lock.withLock({ rasters[key] }) { return existing }
        guard let pixels = draw() else { return nil }
        return lock.withLock {
            if let existing = rasters[key] { return existing }
            if total > limit { reset() }
            total += cost(pixels)
            rasters[key] = pixels
            return pixels
        }
    }

    func clear() { lock.withLock { reset() } }

    private func reset() {
        rasters.removeAll()
        total = 0
    }
}
