// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Use typed sprite variants and map the vector path with an affine transform.

import AppKit
import CoreGraphics

/// The pointer the recorder draws, and the ring a click leaves behind.
///
/// Drawn by us rather than read from the system: the recording is captured
/// with the real pointer switched off so the eased one can take its place, and
/// the system's own cursor image is a deprecated read that Apple says will
/// stop working. A vector arrow also stays crisp at any zoom.
enum RecorderCursorSprite {

    private enum Sprite: Hashable {
        case arrow(Int)
        case ring(side: Int, quarterPoints: Int, percent: Int)
    }

    private static let cache = RecorderRasterCache<Sprite>(limit: 64)

    /// The last-resort pointer, for a recording where the system never gave
    /// up a real one. Black fill with a white outline and a soft shadow, which
    /// is what the macOS arrow actually looks like; a white-filled arrow is
    /// the single most obvious way to get this wrong.
    ///
    /// Drawn into a 28 by 40 box, the size of the real one, with its point at
    /// (4.5, 4.0) so the hot spot lands where a click did.
    static let fallbackSize = CGSize(width: 28, height: 40)
    static let fallbackHotSpot = CGPoint(x: 4.5, y: 4.0)

    static func arrow(pixelSize: CGFloat) -> CGImage? {
        let width = max(8, pixelSize.rounded())
        return cache.image(.arrow(Int(width))) {
            let pixels = Int(width)
            let height = Int((width * fallbackSize.height / fallbackSize.width).rounded())
            guard let context = RecorderRaster.context(CGSize(width: pixels, height: height)) else { return nil }
            let unit = width / fallbackSize.width

            // The outline of the pointer in its own 28x40 box, measured down
            // and right from the top-left, with the point inset so the white
            // outline is never clipped by the edge of the bitmap.
            let outline: [CGPoint] = [
                CGPoint(x: 4.5, y: 4.0),
                CGPoint(x: 4.5, y: 31.5),
                CGPoint(x: 10.5, y: 25.5),
                CGPoint(x: 14.5, y: 35.5),
                CGPoint(x: 18.5, y: 33.8),
                CGPoint(x: 14.6, y: 24.0),
                CGPoint(x: 22.5, y: 23.5),
            ]
            let path = CGMutablePath()
            let transform = CGAffineTransform(a: unit, b: 0, c: 0, d: -unit, tx: 0, ty: CGFloat(height))
            path.addLines(between: outline, transform: transform)
            path.closeSubpath()

            context.setShadow(offset: CGSize(width: 0, height: -unit * 0.8),
                              blur: unit * 2.2,
                              color: CGColor(gray: 0, alpha: 0.35))
            context.addPath(path)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(unit * 2.4)
            context.setLineJoin(.round)
            context.strokePath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.addPath(path)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
            return context.makeImage()
        }
    }

    /// One thin stroked circle, transparent everywhere else.
    static func ring(radius: CGFloat, lineWidth: CGFloat, alpha: Double) -> CGImage? {
        let side = max(4, ((radius + lineWidth) * 2).rounded())
        let key = Sprite.ring(side: Int(side), quarterPoints: Int(lineWidth * 4), percent: Int(alpha * 100))
        return cache.image(key) {
            guard let context = RecorderRaster.context(CGSize(width: side, height: side)) else { return nil }
            context.setStrokeColor(CGColor(gray: 1, alpha: alpha))
            context.setLineWidth(lineWidth)
            context.strokeEllipse(in: CGRect(x: lineWidth / 2 + (side / 2 - radius),
                                             y: lineWidth / 2 + (side / 2 - radius),
                                             width: radius * 2 - lineWidth,
                                             height: radius * 2 - lineWidth))
            return context.makeImage()
        }
    }

    static func clearCache() { cache.clear() }
}
