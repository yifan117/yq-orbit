// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Separate source and canvas layers, share cursor placement and frame timing.

import AVFoundation
import AppKit
import CoreImage

/// Turns a recording plus an edit into the picture the person sees, for both
/// the editor preview and the export. One function decides what a frame looks
/// like, so what is watched while editing and what lands in the file are the
/// same pixels by construction.
///
/// Everything that does not change frame to frame is rendered once into a
/// plate: the background, the shadow under the recording, the rounded mask.
/// Per frame there is a transform, a mask and a composite, which is what keeps
/// a Retina export running faster than the encoder behind it.
final class RecorderComposer {

    // MARK: - Plan

    /// Everything precomputed for one document and one pointer track. The
    /// per-frame arrays are the offline advantage made concrete: smoothing and
    /// zoom both need to see the whole recording, so they are solved once,
    /// here, and every frame is then an index lookup.
    struct Plan {
        let sourceSize: CGSize
        let canvasSize: CGSize
        let isScaleOnly: Bool
        let cardRect: CGRect
        let frameRate: Int
        let positions: [CGPoint]
        let zoom: [Double]
        let travel: [CGPoint]
        let pressScale: [Double]
        let ring: [Double]
        let showsPointer: Bool
        /// The real pointer images the recording showed, in the order the
        /// track packed them.
        let pointerShapes: [RecorderPointerTrack.CursorShape]
        /// Which of those is on screen at each frame.
        let pointerShapeIndex: [Int]
        /// Whether a pointer was on screen at all at each frame.
        let pointerVisible: [Bool]
        /// How solid the drawn pointer is, so one parked in a corner fades
        /// out of the way and is back before it moves again.
        let pointerOpacity: [Double]
        /// Points to pixels for the pointer: the display's own scale, times
        /// the accessibility pointer size, times what the person chose.
        let pointerScale: CGFloat
        /// What a pointer of a typical size comes out as, used to size the
        /// click ring so it stays in proportion.
        let pointerPixelSize: CGFloat
        let showsClickRing: Bool
        let plate: CIImage?
        let mask: CIImage?
        /// Lines of text and, for each frame, how solid each one is. Solved
        /// once like everything else, so a frame is a lookup.
        let texts: [RecorderTextOverlay]
        let textOpacity: [[Double]]
        /// GIF captions keep the preview's font metrics and minimum font size,
        /// then scale with the picture instead of being laid out again smaller.
        let textCanvasSize: CGSize
        /// Pictures laid over the recording, each already resized to the
        /// pixels it is drawn at, with the same per-frame solidity.
        let images: [RecorderImageOverlay]
        let imageSprites: [CGImage?]
        let imageOpacity: [[Double]]
        /// Areas kept unreadable and, for each frame, whether each one is on.
        let blurs: [RecorderBlurRegion]
        let blurCovers: [[Bool]]
    }

    private let plan: Plan
    /// Decoded once. A recording normally shows two or three pointer shapes,
    /// so this is a handful of small images for the whole export.
    private let decodedShapes: [CGImage?]
    private let fallbackArrow: CGImage?

    init(plan: Plan) {
        self.plan = plan
        decodedShapes = plan.showsPointer ? plan.pointerShapes.map { $0.image } : []
        // Only reached when the recording never managed to read a real
        // pointer image, which is the one case where a drawn arrow beats no
        // pointer at all.
        fallbackArrow = (plan.showsPointer && plan.pointerShapes.isEmpty)
            ? RecorderCursorSprite.arrow(pixelSize: plan.pointerPixelSize * 3)
            : nil
    }

    var canvasSize: CGSize { plan.canvasSize }

    // MARK: - Rendering

    func render(_ source: CIImage, at seconds: Double) -> CIImage {
        let frame = Frame(seconds: seconds, plan: plan)
        let extent = CGRect(origin: .zero, size: canvasSize)
        let picture = source.cropped(to: CGRect(origin: .zero, size: plan.sourceSize))
        let protected = blurred(picture, frame: frame)
        let marked = drawPointer(on: protected, index: frame.index)
        let card = fitted(zoomed(marked, index: frame.index))
        let base = backdrop(behind: card, extent: extent)
        return overlays(on: base, index: frame.index).cropped(to: extent)
    }

    /// Most layers sample the nearest frame. Privacy covers both adjacent
    /// samples when a retimed frame lands between them, including across cuts.
    private struct Frame {
        let index: Int
        let lower: Int
        let upper: Int

        init(seconds: Double, plan: Plan) {
            let position = max(0, seconds) * Double(plan.frameRate)
            let last = max(0, plan.positions.count - 1)
            index = min(last, max(0, Int(position.rounded())))
            lower = min(last, Int(position.rounded(.down)))
            upper = min(last, Int(position.rounded(.up)))
        }

        func covered(by flags: [Bool]) -> Bool {
            (flags.indices.contains(lower) && flags[lower])
                || (flags.indices.contains(upper) && flags[upper])
        }
    }

    private func backdrop(behind card: CIImage, extent: CGRect) -> CIImage {
        guard let mask = plan.mask else {
            return plan.plate.map { card.composited(over: $0) } ?? card
        }
        let fill = plan.plate ?? CIImage(color: .black).cropped(to: extent)
        return card.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: mask, kCIInputBackgroundImageKey: fill,
        ])
    }

    /// Pictures and captions use the same placement rule but different
    /// layout canvases for GIF. Keep captions above every picture.
    private func overlays(on content: CIImage, index: Int) -> CIImage {
        var stack = content
        func place(_ sprite: @autoclosure () -> CGImage?, anchor: RecorderTextOverlay.Anchor,
                   opacity: [Double], layout: CGSize, scale: CGAffineTransform? = nil) {
            guard opacity.indices.contains(index), opacity[index] > 0.01,
                  let image = sprite() else { return }
            let size = CGSize(width: image.width, height: image.height)
            let origin = anchor.origin(of: size, in: layout)
            var layer = faded(CIImage(cgImage: image), opacity: opacity[index])
                .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
            if let scale { layer = layer.transformed(by: scale) }
            stack = layer.composited(over: stack)
        }
        for (i, channel) in plan.imageOpacity.enumerated()
        where plan.images.indices.contains(i) && plan.imageSprites.indices.contains(i) {
            place(plan.imageSprites[i], anchor: plan.images[i].anchor, opacity: channel,
                  layout: canvasSize)
        }
        guard !plan.texts.isEmpty else { return stack }
        let layout = plan.textCanvasSize
        let scale = CGAffineTransform(scaleX: canvasSize.width / layout.width,
                                      y: canvasSize.height / layout.height)
        for (caption, channel) in zip(plan.texts, plan.textOpacity) {
            place(RecorderTextRenderer.image(for: caption, canvasHeight: layout.height),
                  anchor: caption.anchor, opacity: channel, layout: layout, scale: scale)
        }
        return stack
    }

    /// Blurs go into the picture before anything else is drawn on it, so the
    /// zoom magnifies the blur along with what it hides and the pointer still
    /// travels over it. A mosaic under a blur, rather than either alone: blocks
    /// destroy the letters and the blur destroys the blocks.
    private func blurred(_ content: CIImage, frame: Frame) -> CIImage {
        var result = content
        for (region, channel) in zip(plan.blurs, plan.blurCovers) where frame.covered(by: channel) {
            let rect = region.pixelRect(in: plan.sourceSize)
            guard rect.width >= 1, rect.height >= 1 else { continue }
            let block = RecorderSupport.blurBlockSize(for: rect.size, strength: region.strength)
            // Clamped first so the blur never pulls transparent edges in and
            // lets a sliver of the original show through the border.
            let hidden = content.clampedToExtent()
                .applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: block,
                    kCIInputCenterKey: CIVector(x: rect.minX, y: rect.minY),
                ])
                .applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: block * 0.6,
                ])
                .cropped(to: rect)
            result = hidden.composited(over: result)
        }
        return result
    }

    private func faded(_ image: CIImage, opacity: Double) -> CIImage {
        guard opacity < 0.999 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity)),
        ])
    }

    private func drawPointer(on content: CIImage, index: Int) -> CIImage {
        guard plan.showsPointer, plan.positions.indices.contains(index) else { return content }
        if plan.pointerVisible.indices.contains(index), !plan.pointerVisible[index] { return content }
        let opacity = plan.pointerOpacity.indices.contains(index) ? plan.pointerOpacity[index] : 1
        let uv = plan.positions[index]
        guard opacity > 0.01, uv.x > -0.2, uv.x < 1.2, uv.y > -0.2, uv.y < 1.2 else { return content }
        let point = CGPoint(x: uv.x * plan.sourceSize.width, y: (1 - uv.y) * plan.sourceSize.height)
        var base = content
        if plan.showsClickRing, plan.ring.indices.contains(index), plan.ring[index] >= 0 {
            base = drawRing(progress: plan.ring[index], at: point, on: content)
        }

        let requested = plan.pointerShapeIndex.indices.contains(index) ? plan.pointerShapeIndex[index] : 0
        let slot = decodedShapes.indices.contains(requested) ? requested : 0
        let press = CGFloat(plan.pressScale.indices.contains(index) ? plan.pressScale[index] : 1)
        func pixels(_ value: CGFloat) -> CGFloat { value * plan.pointerScale * press }

        // A captured cursor supplies its own height. For the generated arrow
        // use the actual raster aspect ratio and preserve its solid alpha.
        let bitmap: CGImage
        let hot: CGPoint
        let factor: CGFloat
        let height: CGFloat
        let alpha: Double
        if let arrow = fallbackArrow, arrow.width > 0 {
            bitmap = arrow
            hot = RecorderCursorSprite.fallbackHotSpot
            factor = pixels(RecorderCursorSprite.fallbackSize.width) / CGFloat(arrow.width)
            height = CGFloat(arrow.height) * factor
            alpha = 1
        } else {
            guard decodedShapes.indices.contains(slot), let image = decodedShapes[slot],
                  image.width > 0 else { return base }
            let shape = plan.pointerShapes[slot]
            bitmap = image
            hot = shape.hotSpot
            let width = pixels(shape.pointSize.width)
            height = pixels(shape.pointSize.height)
            guard width > 0, height > 0 else { return base }
            factor = width / CGFloat(image.width)
            alpha = opacity
        }
        let raster = CIImage(cgImage: bitmap).transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        let placement = CGAffineTransform(translationX: point.x - pixels(hot.x),
                                          y: point.y - height + pixels(hot.y))
        return faded(raster, opacity: alpha).transformed(by: placement).composited(over: base)
    }

    private func drawRing(progress: Double, at point: CGPoint, on content: CIImage) -> CIImage {
        let eased = 1 - pow(1 - progress, 3)
        // Tied to the pointer rather than to the frame: the ring belongs to
        // the pointer, so it stays in proportion at any recording size and at
        // whatever pointer size the person chose.
        let unit = plan.pointerPixelSize / 34
        let radius = RecorderMotion.ringRadius * unit * eased
        let width = max(0.6, 2.4 * (1 - progress)) * unit
        let alpha = 0.35 * (1 - progress * progress)
        guard radius > 1, alpha > 0.01,
              let ring = RecorderCursorSprite.ring(radius: radius, lineWidth: width, alpha: alpha)
        else { return content }
        let side = CGFloat(ring.width)
        return CIImage(cgImage: ring)
            .transformed(by: CGAffineTransform(translationX: point.x - side / 2,
                                               y: point.y - side / 2))
            .composited(over: content)
    }

    private func zoomed(_ content: CIImage, index: Int) -> CIImage {
        guard plan.zoom.indices.contains(index) else { return content }
        let z = plan.zoom[index]
        guard z > 1.001, plan.travel.indices.contains(index) else { return content }
        let origin = RecorderMotion.viewportOrigin(travel: plan.travel[index], zoom: z)
        // The viewport is expressed from the top; Core Image measures from the
        // bottom, and the visible height is 1/z of the frame.
        let bottom = 1 - origin.y - 1 / z
        let transform = CGAffineTransform(scaleX: CGFloat(z), y: CGFloat(z))
            .concatenating(CGAffineTransform(
                translationX: -origin.x * plan.sourceSize.width * CGFloat(z),
                y: -bottom * plan.sourceSize.height * CGFloat(z)))
        return content.transformed(by: transform)
            .cropped(to: CGRect(origin: .zero, size: plan.sourceSize))
    }

    private func fitted(_ content: CIImage) -> CIImage {
        guard plan.sourceSize.width > 0, plan.sourceSize.height > 0 else { return content }
        let scaleX = plan.cardRect.width / plan.sourceSize.width
        let scaleY = plan.cardRect.height / plan.sourceSize.height
        return content
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .transformed(by: CGAffineTransform(translationX: plan.cardRect.origin.x,
                                               y: plan.cardRect.origin.y))
    }

    // MARK: - Composition

    /// A composition that resamples the recording to a steady frame rate and
    /// renders it through this composer.
    ///
    /// The master is written at a variable rate on purpose, so a still screen
    /// costs nothing while recording; the steady rate is imposed here instead,
    /// in the single decode pass the export already needs.
    ///
    /// Nil when a recording that carries an edit cannot be composed. The plain
    /// path below draws the recording untouched, which is only ever right when
    /// there is nothing drawn on it: answering with it after a failure would
    /// hand back a file missing the areas kept unreadable, and everything else
    /// the person put on the picture.
    static func videoComposition(track: AVAssetTrack,
                                 asset: AVAsset,
                                 duration: CMTime,
                                 frameRate: Int,
                                 composer: RecorderComposer?,
                                 sourceSize: CGSize,
                                 outputSize: CGSize,
                                 playbackSpeed: Double = 1) async -> AVMutableVideoComposition? {
        let timeline: CMTime
        if composer == nil {
            timeline = duration
        } else {
            timeline = (try? await asset.load(.duration)) ?? duration
            guard timeline.isValid, timeline > .zero else { return nil }
        }
        let size = (try? await track.load(.naturalSize)) ?? sourceSize
        let orientation = (try? await track.load(.preferredTransform)) ?? .identity
        guard let composer else {
            return plainComposition(track: track, naturalSize: size, preferredTransform: orientation,
                                    outputSize: outputSize, frameRate: frameRate, duration: timeline)
        }

        // Convert the track's top-left coordinates to Core Image coordinates
        // and align the oriented image to the same origin as the privacy masks.
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        var transform = flip.concatenating(orientation).concatenating(flip)
        let bounds = CGRect(origin: .zero, size: size).applying(transform)
        transform.tx -= bounds.minX
        transform.ty -= bounds.minY

        // Reuse the custom compositor context to bound GPU program growth (#3578).
        let composition = fixedRateComposition(frameRate, size: composer.canvasSize)
        composition.customVideoCompositorClass = RecorderVideoCompositor.self
        composition.instructions = [RecorderCompositionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: timeline),
            trackID: track.trackID, sourceTransform: transform, composer: composer,
            timing: RecorderExportTiming(speed: playbackSpeed))]
        return composition
    }

    private static func fixedRateComposition(_ rate: Int, size: CGSize) -> AVMutableVideoComposition {
        let result = AVMutableVideoComposition()
        result.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(rate, 1)))
        result.renderSize = size
        result.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        return result
    }

    static func plainComposition(track: AVAssetTrack,
                                 naturalSize: CGSize,
                                 preferredTransform: CGAffineTransform,
                                 outputSize: CGSize,
                                 frameRate: Int,
                                 duration: CMTime) -> AVMutableVideoComposition {
        let composition = fixedRateComposition(frameRate, size: outputSize)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        let geometry = RecorderSupport.videoGeometry(
            naturalSize: naturalSize,
            preferredTransform: preferredTransform)
        if geometry.size.width > 0, geometry.size.height > 0 {
            let scale = CGAffineTransform(scaleX: outputSize.width / geometry.size.width,
                                          y: outputSize.height / geometry.size.height)
            layer.setTransform(geometry.transform.concatenating(scale), at: .zero)
        }
        instruction.layerInstructions = [layer]
        composition.instructions = [instruction]
        return composition
    }
}

/// The whole timeline as one instruction, carrying what every frame is drawn
/// with.
private final class RecorderCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol,
                                                    @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    /// Every frame is drawn anew, so none may stand in for its neighbour.
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let sourceTransform: CGAffineTransform
    /// Only read while rendering, from whichever thread asks for a frame.
    let composer: RecorderComposer
    let timing: RecorderExportTiming

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, sourceTransform: CGAffineTransform,
         composer: RecorderComposer,
         timing: RecorderExportTiming) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.sourceTransform = sourceTransform
        self.composer = composer
        self.timing = timing
        requiredSourceTrackIDs = [NSNumber(value: trackID)]
    }
}

/// Draws each frame through `RecorderComposer.render` with one context shared
/// by every preview and export.
private final class RecorderVideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let context = CIContext()

    /// Frames as the decoder made them, so Core Image does the one colour
    /// conversion.
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                                     kCVPixelFormatType_32BGRA],
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? RecorderCompositionInstruction,
              let output = request.renderContext.newPixelBuffer() else {
            request.finish(with: NSError(domain: AVFoundationErrorDomain,
                                         code: AVError.Code.unknown.rawValue))
            return
        }
        // Audio can run a little past the last video frame. There the frame
        // is drawn on nothing, as the Core Image handler drew it, rather than
        // failing the whole export.
        let source = request.sourceFrame(byTrackID: instruction.trackID)
            .map { CIImage(cvPixelBuffer: $0).transformed(by: instruction.sourceTransform) }
            ?? CIImage.empty()
        // Plans are built on the edited, unscaled clock. Map back before
        // looking up zooms, cursor shapes, captions and privacy blurs,
        // including frames on either side of a cut.
        let seconds = instruction.timing.sourceTime(
            forOutputTime: CMTimeGetSeconds(request.compositionTime))
        // Over black, as the Core Image handler drew it: a buffer from the
        // pool still holds an earlier frame wherever this one draws nothing.
        let frame = instruction.composer.render(source, at: seconds)
            .composited(over: CIImage(color: .black)
                .cropped(to: CGRect(origin: .zero, size: instruction.composer.canvasSize)))
        // Handed on only once the GPU has drawn it.
        do {
            try Self.context.startTask(toRender: frame, to: CIRenderDestination(pixelBuffer: output))
                .waitUntilCompleted()
        } catch {
            request.finish(with: error)
            return
        }
        request.finish(withComposedVideoFrame: output)
    }
}
