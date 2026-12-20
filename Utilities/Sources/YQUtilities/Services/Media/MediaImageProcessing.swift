// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Compute indexed image output geometry with one oriented transform.

import CoreGraphics
import CoreImage
import Foundation
import ImageIO

enum MediaImageProcessing {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    // Native decoders may use full source buffers; this bounds output pixels,
    // not peak memory. Use tiled decoding if a hard peak bound is required.
    static func decode(_ source: CGImageSource, at index: Int = 0,
                       maximumDimension: Int) -> CGImage? {
        if index == 0 {
            let options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
        }

        // For later HEIC frames use Core Image to honour the requested index.
        let frame = CIImage(cgImageSource: source, index: index, options: [.applyOrientationProperty: true])
        guard let layout = indexedLayout(extent: frame.extent, maximumDimension: maximumDimension) else { return nil }
        return context.createCGImage(frame.transformed(by: layout.transform), from: layout.bounds)
    }

    static func indexedLayout(extent: CGRect, maximumDimension: Int) -> (transform: CGAffineTransform, bounds: CGRect)? {
        guard maximumDimension > 0, !extent.isEmpty, extent.width.isFinite, extent.height.isFinite else { return nil }
        let longest = max(extent.width, extent.height)
        let scale = min(1, CGFloat(maximumDimension) / longest)
        let transform = CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: -extent.minX, y: -extent.minY)
        let pixels = MediaSupport.integralImageSize(width: extent.width * scale, height: extent.height * scale)
        return (transform, CGRect(origin: .zero, size: pixels))
    }
}
