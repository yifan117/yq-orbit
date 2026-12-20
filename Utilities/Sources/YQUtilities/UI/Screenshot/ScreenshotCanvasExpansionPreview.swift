// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Computed grip frames from a centred ring and rounding from draft corner displacement.

import SwiftUI

struct ScreenshotCanvasExpansionPreview: View {
    let originalSize: CGSize
    let draft: CGRect
    let fill: ScreenshotCanvasSupport.Fill
    let zoom: CGFloat
    let scale: CGFloat
    /// The rounding of the capture card under the preview, in points.
    let cardCornerRadius: CGFloat

    static let checker: CGColor = {
        var callbacks = CGPatternCallbacks(version: 0, drawPattern: { _, context in
            context.setFillColor(CGColor(gray: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            context.setFillColor(CGColor(gray: 0.9, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            context.fill(CGRect(x: 4, y: 4, width: 4, height: 4))
        }, releaseInfo: nil)
        let pattern = CGPattern(info: nil, bounds: CGRect(x: 0, y: 0, width: 8, height: 8),
                                matrix: .identity, xStep: 8, yStep: 8,
                                tiling: .constantSpacing, isColored: true, callbacks: &callbacks)!
        return CGColor(patternSpace: CGColorSpace(patternBaseSpace: nil)!,
                       pattern: pattern, components: [1])!
    }()

    var body: some View {
        let displayScale = scale * zoom
        let layout = Layout(draftSize: CGSize(width: draft.width * zoom, height: draft.height * zoom),
                            displayScale: displayScale)
        return Canvas { context, _ in
            context.withCGContext { cg in
                let outer = layout.draft
                let old = CGRect(x: outer.minX - draft.minX * zoom, y: outer.minY - draft.minY * zoom,
                                 width: originalSize.width * zoom, height: originalSize.height * zoom)
                cg.saveGState()
                cg.addRect(outer)
                cg.addPath(Self.cardHole(old, in: outer, cornerRadius: cardCornerRadius))
                cg.clip(using: .evenOdd)
                cg.setFillColor(fill == .transparent ? Self.checker : fill.cgColor)
                cg.fill(outer)
                cg.restoreGState()
                cg.setStrokeColor(NSColor(UtilityStyle.accent).cgColor)
                cg.setLineWidth(1)
                cg.stroke(outer.insetBy(dx: 0.5, dy: 0.5))
                cg.setStrokeColor(NSColor(UtilityStyle.accent).withAlphaComponent(0.9).cgColor)
                cg.setLineWidth(layout.gripLineWidth)
                for dot in layout.grips {
                    cg.setFillColor(CGColor(gray: 1, alpha: 1))
                    cg.fillEllipse(in: dot)
                    cg.strokeEllipse(in: dot)
                }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .offset(x: -layout.draft.minX, y: -layout.draft.minY)
        .allowsHitTesting(false)
    }

    /// Where the preview draws, in its own space. Each grip is centered on
    /// the draft's edge, where a press picks it up, so the preview reaches
    /// past the draft on every side; without that room its own frame cut the
    /// rings. The room is whole 8 pt checker tiles, so the draft keeps the
    /// pixels it had and a transparent fill's checkerboard still continues
    /// the one the card shows.
    struct Layout {
        let size: CGSize
        let draft: CGRect
        let grips: [CGRect]
        let gripLineWidth: CGFloat

        /// The grips match the selection handles: a 3.5 pt ring drawn with
        /// a 1.5 pt line, scaled like the capture.
        init(draftSize: CGSize, displayScale: CGFloat) {
            let diameter = 7 * displayScale
            let stroke = 1.5 * displayScale
            let tile: CGFloat = 8
            let border = ceil((diameter / 2 + stroke) / tile) * tile
            let origin = CGPoint(x: border, y: border)
            let area = CGRect(origin: origin, size: draftSize)
            let ring = CGRect(x: -diameter / 2, y: -diameter / 2, width: diameter, height: diameter)
            draft = area
            size = CGSize(width: draftSize.width + 2 * border, height: draftSize.height + 2 * border)
            gripLineWidth = stroke
            grips = ScreenshotSupport.Handle.allCases.map {
                let center = $0.position(in: area)
                return ring.offsetBy(dx: center.x, dy: center.y)
            }
        }
    }

    /// The part left open for the capture card. The card keeps its rounded
    /// corners while the canvas grows, so where the new margin meets one a
    /// plain rectangle left a dark wedge between it and the fill. Only those
    /// corners are rounded, a point more than the card so the fill also
    /// covers its soft edge. A corner the draft still shares stays square,
    /// so the card's own rounding shows there, and before a drag nothing is
    /// filled.
    static func cardHole(_ card: CGRect, in draft: CGRect, cornerRadius: CGFloat) -> CGPath {
        // A draft corner coincides with the card only when both of its
        // coordinates agree, allowing for fractional display scaling.
        func radius(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            guard cornerRadius > 0, max(abs(x), abs(y)) > 0.001 else { return 0 }
            return cornerRadius + 1
        }
        let x0 = draft.minX - card.minX, x1 = draft.maxX - card.maxX
        let y0 = draft.minY - card.minY, y1 = draft.maxY - card.maxY
        let radii = RectangleCornerRadii(topLeading: radius(x0, y0), bottomLeading: radius(x0, y1),
                                         bottomTrailing: radius(x1, y1), topTrailing: radius(x1, y0))
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: card).cgPath
    }
}
