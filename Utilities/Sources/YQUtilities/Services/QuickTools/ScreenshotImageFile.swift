// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Shared image encoding and made alpha checks row-aware.

import CoreGraphics
import Foundation
import ImageIO

/// One payload and extension for every editor file output; clipboard images stay PNG/TIFF.
struct ScreenshotImageFile {
    let data: Data
    let format: MediaImageFormat

    static func encode(_ export: ScreenshotRenderer.Export,
                       preferredFormat: MediaImageFormat) -> ScreenshotImageFile? {
        let format = preferredFormat.contentType
        if preferredFormat == .jpeg || preferredFormat == .heic,
           let types = CGImageDestinationCopyTypeIdentifiers() as? [String],
           types.contains(format.identifier), isOpaque(export.image),
           let bytes = ScreenshotRenderer.encodedImage(export.image, scale: export.scale,
                                                       type: format.identifier, quality: 1) {
            return Self(data: bytes, format: preferredFormat)
        }
        return ScreenshotRenderer.pngData(from: export.image, scale: export.scale).map {
            Self(data: $0, format: .png)
        }
    }

    // A lossy format requires positive evidence of opacity. Ignore row
    // padding and account for the byte order before walking the alpha lane.
    private static func isOpaque(_ image: CGImage) -> Bool {
        let leading: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return true
        case .first, .premultipliedFirst: leading = true
        case .last, .premultipliedLast: leading = false
        default: return false
        }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              let storage = image.dataProvider?.data, let start = CFDataGetBytePtr(storage),
              image.bytesPerRow <= CFDataGetLength(storage) / image.height else { return false }
        defer { withExtendedLifetime(storage) {} }
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        guard order == .byteOrderDefault || order == .byteOrder32Big || order == .byteOrder32Little
        else { return false }
        let lane = leading == (order == .byteOrder32Little) ? 3 : 0
        for row in 0..<image.height {
            let alpha = start.advanced(by: row * image.bytesPerRow + lane)
            for byte in stride(from: 0, to: image.width * 4, by: 4) where alpha[byte] != .max {
                return false
            }
        }
        return true
    }
}
