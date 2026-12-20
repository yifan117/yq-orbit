// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Share overlay interval validation and resolve anchor axes independently.

import CoreGraphics
import Foundation

/// A line of text that appears over the recording for a while.
///
/// Placed on a corner or an edge rather than dragged to an arbitrary spot:
/// nine places cover what people actually do with a caption, they read at a
/// glance, and they keep working when the shape of the video changes.
struct RecorderTextOverlay: Codable, Equatable, Identifiable, RecorderTimelineBlock {

    enum Anchor: String, Codable, CaseIterable {
        case topLeading, top, topTrailing
        case leading, center, trailing
        case bottomLeading, bottom, bottomTrailing

        /// Where the text sits, 0...1 with a top-left origin, before the
        /// margin is taken off.
        var unitPoint: CGPoint {
            let column: CGFloat
            let row: CGFloat
            switch self {
            case .topLeading, .leading, .bottomLeading: column = 0
            case .top, .center, .bottom: column = 0.5
            case .topTrailing, .trailing, .bottomTrailing: column = 1
            }
            switch self {
            case .topLeading, .top, .topTrailing: row = 0
            case .leading, .center, .trailing: row = 0.5
            case .bottomLeading, .bottom, .bottomTrailing: row = 1
            }
            return CGPoint(x: column, y: row)
        }

        /// Where something of `contentSize` sits on the canvas, in Core
        /// Image's bottom-left space, with a margin off every edge it touches.
        /// Captions and pictures place the same way, so the nine places mean
        /// the same thing whatever is put in them.
        func origin(of contentSize: CGSize, in canvas: CGSize) -> CGPoint {
            let margin = min(canvas.width, canvas.height) * 0.05
            let point = unitPoint
            let x = margin + (canvas.width - contentSize.width - margin * 2) * point.x
            // The anchor counts down from the top, the way the screen does.
            let topY = margin + (canvas.height - contentSize.height - margin * 2) * point.y
            return CGPoint(x: x, y: canvas.height - topY - contentSize.height)
        }
    }

    /// A short list rather than a colour well: every one of these is legible
    /// over a screen recording, which an arbitrary colour is not.
    enum Palette: String, Codable, CaseIterable {
        case white, black, accent, yellow, red, green

        var components: (red: Double, green: Double, blue: Double) {
            switch self {
            case .white: return (1, 1, 1)
            case .black: return (0.06, 0.06, 0.07)
            case .accent: return (0.04, 0.52, 1.00)
            case .yellow: return (1.00, 0.80, 0.00)
            case .red: return (0.96, 0.26, 0.21)
            case .green: return (0.20, 0.78, 0.35)
            }
        }
    }

    var id: UUID
    var text: String
    /// In the recording's own time, like everything else on the timeline.
    var start: Double
    var end: Double
    var anchor: Anchor
    /// Height of the type as a share of the picture's height.
    var size: Double
    var palette: Palette

    init(id: UUID = UUID(),
         text: String,
         start: Double,
         end: Double,
         anchor: Anchor = .bottom,
         size: Double = 0.06,
         palette: Palette = .white) {
        self.id = id
        self.text = text
        self.start = start
        self.end = end
        self.anchor = anchor
        self.size = size
        self.palette = palette
    }

    var duration: Double { max(0, end - start) }

    static let sizeRange: ClosedRange<Double> = 0.03...0.16
    static let defaultLength: Double = 3.0
    static let fade: Double = 0.25

    /// How solid the text is at a moment, eased at both ends so it never
    /// appears or vanishes on a single frame.
    func opacity(at time: Double) -> Double {
        RecorderMotion.overlayOpacity(at: time, start: start, end: end, fade: Self.fade)
    }

    func sanitized(duration recordingDuration: Double) -> RecorderTextOverlay? {
        guard var caption = clippedOverlay(to: recordingDuration) else { return nil }
        caption.text = String(text.prefix(200))
        caption.size = Self.overlayValue(size, in: Self.sizeRange, fallback: 0.06)
        return caption
    }

    static func normalized(_ overlays: [RecorderTextOverlay],
                           duration: Double) -> [RecorderTextOverlay] {
        overlays.compactMap { $0.sanitized(duration: duration) }
            .sorted { $0.start < $1.start }
    }
}

// Caption, watermark and redaction intervals share the same acceptance
// threshold. Clip before checking it so edits outside the take cannot count.
extension RecorderTimelineBlock {
    func clippedOverlay(to limit: Double) -> Self? {
        guard limit > 0, start.isFinite, end.isFinite else { return nil }
        let lower = max(0, start)
        let upper = min(limit, end)
        guard upper - lower >= 0.2 else { return nil }
        var block = self
        block.start = lower
        block.end = upper
        return block
    }

    static func overlayValue(_ value: Double, in range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}
