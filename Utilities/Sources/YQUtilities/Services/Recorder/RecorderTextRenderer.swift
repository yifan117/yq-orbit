// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Cache trimmed captions by layout inputs and share sRGB bitmap allocation.

import AppKit
import CoreText

/// Turns a line of overlay text into pixels, once.
///
/// Rasterized rather than drawn per frame: the same words at the same size
/// come out identical every time, so a two-minute export draws each caption
/// exactly once and composites a texture for the rest of it.
enum RecorderTextRenderer {

    private struct Caption: Hashable {
        let text: String
        let points: CGFloat
        let palette: RecorderTextOverlay.Palette
    }

    private static let cache = RecorderRasterCache<Caption>(limit: 48)

    static func image(for overlay: RecorderTextOverlay, canvasHeight: CGFloat) -> CGImage? {
        let caption = Caption(text: overlay.text.trimmingCharacters(in: .whitespacesAndNewlines),
                              points: max(8, (canvasHeight * overlay.size).rounded()), palette: overlay.palette)
        guard !caption.text.isEmpty else { return nil }
        return cache.image(caption) {
            render(caption.text, pointSize: caption.points, palette: caption.palette)
        }
    }

    static func clearCache() { cache.clear() }

    private static func render(_ text: String,
                               pointSize: CGFloat,
                               palette: RecorderTextOverlay.Palette) -> CGImage? {
        let components = palette.components
        let color = NSColor(srgbRed: components.red,
                            green: components.green,
                            blue: components.blue,
                            alpha: 1)
        // A shadow rather than an outline: text over a screen recording lands
        // on anything, and a soft drop is what keeps it readable without
        // looking like a sticker.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = pointSize * 0.18
        shadow.shadowOffset = CGSize(width: 0, height: -pointSize * 0.04)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: pointSize, weight: .semibold),
            .foregroundColor: color,
            .shadow: shadow,
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude,
                               height: CGFloat.greatestFiniteMagnitude)
        let bounds = attributed.boundingRect(with: unbounded,
                                             options: [.usesLineFragmentOrigin])
        let padding = pointSize * 0.5
        let size = CGSize(width: ceil(bounds.width + pointSize), height: ceil(bounds.height + pointSize))
        guard let context = RecorderRaster.context(size) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        attributed.draw(with: CGRect(x: padding, y: padding,
                                     width: bounds.width, height: bounds.height),
                        options: [.usesLineFragmentOrigin])
        return context.makeImage()
    }
}
