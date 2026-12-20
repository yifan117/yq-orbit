// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Use shared clipping and fit the requested mark inside the frame inset.

import CoreGraphics
import Foundation

/// A picture laid over the recording for a while: a logo, a badge, a mark of
/// your own.
///
/// It names a private copy beside the recording instead of carrying pixels
/// through undo. Moving or replacing the original cannot change the edit.
struct RecorderImageOverlay: Codable, Equatable, Identifiable, RecorderTimelineBlock {
    /// The same nine places a caption can take: one grid to learn, and a
    /// corner mark stays in its corner whatever shape the video ends up.
    typealias Anchor = RecorderTextOverlay.Anchor

    var id: UUID
    var path: String
    /// In the recording's own time, like everything else on the timeline.
    var start: Double
    var end: Double
    var anchor: Anchor
    /// How wide the picture is drawn, as a share of the finished frame's
    /// width. Its own proportions decide the height.
    var size: Double
    /// How solid the picture is at its most solid, before the ends are eased.
    /// The picture's own transparency is kept underneath it.
    var opacity: Double

    init(id: UUID = UUID(),
         path: String,
         start: Double,
         end: Double,
         anchor: Anchor = .bottomTrailing,
         size: Double = RecorderImageOverlay.defaultSize,
         opacity: Double = 1) {
        self.id = id
        self.path = path
        self.start = start
        self.end = end
        self.anchor = anchor
        self.size = size
        self.opacity = opacity
    }

    var duration: Double { max(0, end - start) }

    static let sizeRange: ClosedRange<Double> = 0.04...0.6
    static let opacityRange: ClosedRange<Double> = 0.05...1
    static let defaultSize: Double = 0.18
    static let fade: Double = 0.25

    /// How solid the picture is at a moment: what was chosen, eased at both
    /// ends so it never appears or vanishes on a single frame.
    func opacity(at time: Double) -> Double {
        opacity * RecorderMotion.overlayOpacity(at: time,
                                                start: start,
                                                end: end,
                                                fade: Self.fade)
    }

    func sanitized(duration recordingDuration: Double) -> RecorderImageOverlay? {
        guard path.hasPrefix("/"), !path.contains("\0"),
              var picture = clippedOverlay(to: recordingDuration) else { return nil }
        picture.size = Self.overlayValue(size, in: Self.sizeRange, fallback: Self.defaultSize)
        picture.opacity = Self.overlayValue(opacity, in: Self.opacityRange, fallback: 1)
        return picture
    }

    static func normalized(_ overlays: [RecorderImageOverlay],
                           duration: Double) -> [RecorderImageOverlay] {
        overlays.compactMap { $0.sanitized(duration: duration) }
            .sorted { $0.start < $1.start }
    }

    /// The size the picture is drawn at, from its own proportions, never
    /// larger than the frame it sits on.
    static func drawnSize(source: CGSize, size: Double, canvas: CGSize) -> CGSize? {
        let dimensions = [source.width, source.height, canvas.width, canvas.height, CGFloat(size)]
        guard dimensions.allSatisfy({ $0 > 0 && $0.isFinite }) else { return nil }

        // Reserve 5% of the short side at each edge. Fit the unrounded
        // request first so that tall images keep the same aspect ratio.
        let inset = min(canvas.width, canvas.height) * 0.1
        let requested = canvas.width * size
        let proportional = requested * source.height / source.width
        let fit = min((canvas.width - inset) / requested, (canvas.height - inset) / proportional)
        let factor = min(1, fit)
        let result = CGSize(width: (requested * factor).rounded(), height: (proportional * factor).rounded())
        return result.width >= 1 && result.height >= 1 ? result : nil
    }
}
