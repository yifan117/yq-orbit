// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AVFoundation
import AppKit

enum VideoThumbnailer {
    /// A real decoded frame from a video file, sized and scaled the same way
    /// ImageThumbnailer sizes image frames. Grabs a frame slightly into the
    /// video rather than at time zero: an arbitrary user video's raw first
    /// frame is often black or a title card, unlike this app's own screen
    /// recordings (see RecentCaptureService, which uses .zero because it
    /// controls what's at the start of the file).
    static func thumbnail(for url: URL, pointSize: CGFloat = ImageThumbnailer.defaultPointSize) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let duration = try? await asset.load(.duration)
        return await frame(from: asset, at: sampleTime(duration), pointSize: pointSize)
    }

    static func sampleTime(_ duration: CMTime?) -> CMTime {
        guard let duration, duration.isValid, duration.seconds > 0 else { return .zero }
        let seconds = duration.seconds >= 10 ? 1 : duration.seconds * 0.1
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }

    private static func frame(from asset: AVURLAsset, at time: CMTime, pointSize: CGFloat) async -> NSImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // NSScreen is AppKit UI API and must only be read on the main thread;
        // this function runs off the main actor when awaited from a
        // nonisolated context, so the read is hopped back explicitly rather
        // than done inline here.
        let scale = await MainActor.run { ImageThumbnailer.backingScale }
        let maxPixels = pointSize * scale
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        // Both default to infinite, which lets the generator snap to the
        // nearest keyframe instead of `time`, often back to frame zero for a
        // typical keyframe interval; zero tolerance is what makes the offset
        // above actually avoid a black or title-card first frame.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let cgImage = try? await generator.image(at: time).image else { return nil }
        return ImageThumbnailer.image(cgImage, scale: scale)
    }
}
