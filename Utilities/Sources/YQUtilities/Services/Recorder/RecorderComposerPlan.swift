// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Project the source tracks onto a shared edit clock and solve camera motion separately.

import AppKit
import CoreImage

/// Builds everything a composer needs before the first frame is drawn: the
/// background plate, the rounded mask, and the whole pointer and zoom timeline
/// solved end to end.
///
/// Solving the motion here instead of per frame is the point of recording to a
/// master first. Smoothing that can see the future has no lag, and a zoom can
/// begin BEFORE the click that causes it, which is what makes it read as
/// deliberate rather than as a reaction.
extension RecorderComposer {

    /// `outputScale` folds the export preset into the canvas itself. The
    /// alternative, a composition renderScale, is rejected outright by the
    /// asset reader, and scaling afterwards would blur a background that was
    /// drawn sharp.
    static func makePlan(document: RecorderEditDocument,
                         track: RecorderPointerTrack,
                         sourceSize: CGSize,
                         frameRate: Int,
                         duration: Double,
                         outputScale: CGFloat = 1,
                         outputFormat: RecorderSupport.ExportFormat = .video) -> Plan? {
        guard sourceSize.width > 0, sourceSize.height > 0, duration > 0 else { return nil }

        let style = document.resolvedBackdrop
        let aspect = document.resolvedAspect
        let hasBackdrop = style.kind != .none
        let padding = hasBackdrop ? style.padding * 0.18 : 0
        let fullCanvas = RecorderSupport.canvasSize(source: sourceSize,
                                                    padding: padding,
                                                    aspect: aspect,
                                                    cropsToAspect: !hasBackdrop)
        let scale = outputScale.isFinite ? min(1, max(0.01, outputScale)) : 1
        let canvas: CGSize
        if outputFormat == .gif {
            canvas = RecorderSupport.gifOutputSize(source: fullCanvas,
                scalePercent: Int((scale * 100).rounded()))
        } else {
            canvas = scale == 1 ? fullCanvas : RecorderSupport.evenSize(
                CGSize(width: fullCanvas.width * scale, height: fullCanvas.height * scale))
        }
        let card = RecorderSupport.cardRect(
            canvas: canvas,
            source: sourceSize,
            padding: padding,
            // Even output dimensions can slightly change the aspect ratio.
            // Without a backdrop, cover the canvas rather than introducing
            // transparent edge pixels that force full GIF frame redraws.
            fillsCanvas: !hasBackdrop)

        let showsPointer = document.showsPointer && !track.samples.isEmpty
        let segments = document.activeZoomSegments(duration: duration)
        let changesCanvas = hasBackdrop || fullCanvas != RecorderSupport.evenSize(sourceSize)
        let needsCanvas = scale != 1 || changesCanvas
        let hasCuts = !document.cuts.isEmpty
        let texts = RecorderTextOverlay.normalized(document.texts, duration: duration)
        let images = RecorderImageOverlay.normalized(document.images, duration: duration)
        let blurs = RecorderBlurRegion.normalized(document.blurs, duration: duration)
        let hasEdits = showsPointer || !segments.isEmpty || changesCanvas || hasCuts
            || !texts.isEmpty || !images.isEmpty || !blurs.isEmpty
        guard hasEdits || scale != 1 else { return nil }

        let clock = document.timeMap(duration: duration)
        let outputDuration = clock.duration
        guard outputDuration > 0 else { return nil }
        let fps = Double(max(1, frameRate))
        let frames = max(1, Int((outputDuration * fps).rounded()))
        let step = 1 / fps
        let times = (0..<frames).map { clock.source(at: Double($0) * step) }

        let path = pointerPath(track, document: document, visible: showsPointer,
                               rate: frameRate, duration: duration)
        let camera = cameraPath(times: times, segments: segments, path: path,
                                amount: document.zoomAmount, rate: frameRate)
        let pointer = pointerFrames(track, times: times, path: path, visible: showsPointer,
                                    rings: document.showsClickRing, rate: frameRate, duration: duration)

        let textOpacity = texts.map { times.map($0.opacity(at:)) }
        let imageOpacity = images.map { times.map($0.opacity(at:)) }
        let imageSprites = images.map { RecorderImageRenderer.image(for: $0, canvas: canvas) }
        let blurCovers = blurs.map { times.map($0.covers) }

        let corner = hasBackdrop
            ? RecorderSupport.cardCorner(style.cornerRadius, cardSize: card.size)
            : 0
        let plate = needsCanvas
            ? backgroundPlate(style: style, canvas: canvas, card: card, corner: corner)
            : nil
        let mask = (needsCanvas && plate != nil)
            ? cardMask(canvas: canvas, card: card, corner: corner)
            : nil

        return Plan(sourceSize: RecorderSupport.evenSize(sourceSize),
                    canvasSize: canvas,
                    isScaleOnly: !hasEdits,
                    cardRect: card,
                    frameRate: frameRate,
                    positions: pointer.positions,
                    zoom: camera.zoom,
                    travel: camera.travel,
                    pressScale: pointer.press,
                    ring: pointer.ring,
                    showsPointer: showsPointer,
                    pointerShapes: track.shapes,
                    pointerShapeIndex: pointer.shapes,
                    pointerVisible: pointer.visibility,
                    pointerOpacity: pointer.opacity,
                    // One pointer bitmap pixel is one point on screen, measured
                    // against real captures, so the whole conversion is the
                    // recorded display's own scale times what the window server
                    // and the person asked for.
                    pointerScale: CGFloat(track.displayScale)
                        * CGFloat(max(1, track.systemScale))
                        * CGFloat(RecorderSupport.sanitizedPointerSize(document.pointerSize)),
                    pointerPixelSize: (track.shapes.first?.pointSize.width ?? 28)
                        * CGFloat(track.displayScale)
                        * CGFloat(max(1, track.systemScale))
                        * CGFloat(RecorderSupport.sanitizedPointerSize(document.pointerSize)),
                    showsClickRing: document.showsClickRing,
                    plate: plate,
                    mask: mask,
                    texts: texts,
                    textOpacity: textOpacity,
                    textCanvasSize: outputFormat == .gif ? fullCanvas : canvas,
                    images: images,
                    imageSprites: imageSprites,
                    imageOpacity: imageOpacity,
                    blurs: blurs,
                    blurCovers: blurCovers)
    }

    /// Smooth before cutting. Gestures and the time spent idle are properties
    /// of the original track, including its discarded portions.
    private static func pointerPath(_ track: RecorderPointerTrack, document: RecorderEditDocument,
                                    visible: Bool, rate: Int, duration: Double) -> [CGPoint] {
        let raw = RecorderMotion.resampled(track.samples, frameRate: rate, duration: duration)
        guard visible else { return raw }
        let filtered = RecorderMotion.smoothedPath(raw, smoothing: document.resolvedSmoothing,
                                                  frameRate: rate)
        var path = RecorderMotion.anchored(filtered, raw: raw, clicks: track.clicks, frameRate: rate)
        for i in path.indices where RecorderMotion.isShaking(raw, around: i, frameRate: rate) {
            path[i] = raw[i]
        }
        return path
    }

    private struct PointerFrames {
        let positions: [CGPoint]
        let shapes: [Int]
        let visibility: [Bool]
        let opacity: [Double]
        let press: [Double]
        let ring: [Double]
    }

    private static func pointerFrames(_ track: RecorderPointerTrack, times: [Double], path: [CGPoint],
                                      visible: Bool, rings: Bool, rate: Int, duration: Double) -> PointerFrames {
        // Track channels use the nearest source frame. Click feedback instead
        // uses the exact source time, even when a cut falls between samples.
        let indices = times.map { min(path.count - 1, max(0, Int(($0 * Double(rate)).rounded()))) }
        func project<T>(_ values: [T]) -> [T] { indices.map { values[$0] } }
        let shapes = project(RecorderMotion.resampledShapes(track.samples, frameRate: rate, duration: duration))
        let visibility = project(RecorderMotion.resampledVisibility(track.samples, frameRate: rate, duration: duration))
        var pressCursor = 0
        var ringCursor = 0
        return PointerFrames(
            positions: project(path), shapes: shapes, visibility: visibility,
            opacity: visible ? project(RecorderMotion.pointerOpacity(path, frameRate: rate))
                             : Array(repeating: 1, count: times.count),
            press: visible ? times.map {
                RecorderMotion.pressScale(at: $0, clicks: track.clicks, cursor: &pressCursor)
            } : Array(repeating: 1, count: times.count),
            ring: visible && rings ? times.map {
                RecorderMotion.ringProgress(at: $0, clicks: track.clicks, cursor: &ringCursor) ?? -1
            } : Array(repeating: -1, count: times.count))
    }

    private static func cameraPath(times: [Double], segments: [RecorderTimeline.ZoomSegment],
                                   path: [CGPoint], amount: Double, rate: Int)
        -> (zoom: [Double], travel: [CGPoint]) {
        guard !segments.isEmpty else {
            return (Array(repeating: 1, count: times.count),
                    Array(repeating: CGPoint(x: 0.5, y: 0.5), count: times.count))
        }
        let clusters = RecorderMotion.focusClusters(path, frameRate: rate,
                                                     zoom: RecorderSupport.sanitizedZoomAmount(amount))
        var focusCursor = 0
        var zoomCursor = 0
        var x: [Double] = []
        var y: [Double] = []
        x.reserveCapacity(times.count)
        y.reserveCapacity(times.count)
        let targets = times.map { time in
            let state = RecorderTimeline.zoomState(at: time, normalized: segments, cursor: &zoomCursor)
            let manual = state.focus
            let focus = manual ?? RecorderMotion.focus(at: time, clusters: clusters, cursor: &focusCursor)
            func travel(_ component: CGFloat) -> Double {
                manual == nil ? RecorderMotion.travelParameter(focus: Double(component))
                    : RecorderMotion.travelParameter(exactFocus: Double(component), zoom: state.amount)
            }
            x.append(travel(focus.x))
            y.append(travel(focus.y))
            return 1 + (state.amount - 1) * state.progress
        }
        // Integrate on the output clock so a cut preserves the camera's velocity.
        let horizontal = RecorderMotion.springed(x, frameRate: rate)
        let vertical = RecorderMotion.springed(y, frameRate: rate)
        let travel = zip(horizontal, vertical).map { CGPoint(x: $0, y: $1) }
        let zoom = RecorderMotion.springed(targets, frameRate: rate).map { max(1, $0) }
        return (zoom, travel)
    }

    // MARK: - Plate

    /// Background and the shadow under the recording, rendered once. Nothing
    /// in it changes frame to frame, so a per-frame composite over a finished
    /// texture is all the background ever costs.
    private static func backgroundPlate(style: ScreenshotSupport.BackdropStyle,
                                        canvas: CGSize,
                                        card: CGRect,
                                        corner: CGFloat) -> CIImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: Int(canvas.width),
                                      height: Int(canvas.height),
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: canvas))
        drawFill(style: style, in: context, canvas: canvas)
        if style.blur > 0, let background = context.makeImage() {
            let bounds = CGRect(origin: .zero, size: canvas)
            let blurred = ScreenshotRenderer.blurredBackdrop(
                background, factor: CGFloat(style.blur))
            context.clear(bounds)
            context.draw(blurred, in: bounds)
        }

        if corner > 0 || style.kind != .none {
            // The recording sits on the background rather than in it, and a
            // soft shadow is the whole difference between the two.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -min(canvas.height * 0.012, 26)),
                              blur: min(canvas.height * 0.045, 90),
                              color: CGColor(gray: 0, alpha: 0.42))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(CGPath(roundedRect: card,
                                   cornerWidth: corner,
                                   cornerHeight: corner,
                                   transform: nil))
            context.fillPath()
            context.restoreGState()
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    private static func drawFill(style: ScreenshotSupport.BackdropStyle,
                                 in context: CGContext,
                                 canvas: CGSize) {
        let bounds = CGRect(origin: .zero, size: canvas)
        switch style.kind {
        case .none:
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(bounds)
        case .preset:
            let stops = ScreenshotSupport.BackdropID(rawValue: style.presetID ?? "")?.stops ?? []
            drawGradient(stops, in: context, bounds: bounds)
        case .solid:
            guard let components = style.colors?.first, components.count == 3 else { return }
            context.setFillColor(CGColor(srgbRed: components[0],
                                         green: components[1],
                                         blue: components[2],
                                         alpha: 1))
            context.fill(bounds)
        case .gradient:
            let stops = (style.colors ?? []).compactMap { component -> (Double, Double, Double)? in
                guard component.count == 3 else { return nil }
                return (component[0], component[1], component[2])
            }
            drawGradient(stops.map { (red: $0.0, green: $0.1, blue: $0.2) },
                         in: context, bounds: bounds)
        case .image:
            guard let path = style.imagePath,
                  let image = loadImage(path)
            else { return }
            // Fill the canvas without distorting the picture.
            let factor = max(canvas.width / CGFloat(image.width),
                             canvas.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * factor,
                              height: CGFloat(image.height) * factor)
            context.draw(image, in: CGRect(x: (canvas.width - size.width) / 2,
                                           y: (canvas.height - size.height) / 2,
                                           width: size.width,
                                           height: size.height))
        }
    }

    private static func drawGradient(_ stops: [(red: Double, green: Double, blue: Double)],
                                     in context: CGContext,
                                     bounds: CGRect) {
        guard stops.count >= 2,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let gradient = CGGradient(colorsSpace: space,
                                        colors: stops.map {
                                            CGColor(srgbRed: $0.red, green: $0.green,
                                                    blue: $0.blue, alpha: 1)
                                        } as CFArray,
                                        locations: nil)
        else {
            if let first = stops.first {
                context.setFillColor(CGColor(srgbRed: first.red, green: first.green,
                                             blue: first.blue, alpha: 1))
                context.fill(bounds)
            }
            return
        }
        context.drawLinearGradient(gradient,
                                   start: CGPoint(x: bounds.minX, y: bounds.maxY),
                                   end: CGPoint(x: bounds.maxX, y: bounds.minY),
                                   options: [])
    }

    private static func loadImage(_ path: String) -> CGImage? {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }

    /// White where the recording belongs, black everywhere else.
    private static func cardMask(canvas: CGSize, card: CGRect, corner: CGFloat) -> CIImage? {
        guard let space = CGColorSpace(name: CGColorSpace.linearGray),
              let context = CGContext(data: nil,
                                      width: Int(canvas.width),
                                      height: Int(canvas.height),
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: space,
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: canvas))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(CGPath(roundedRect: card,
                               cornerWidth: corner,
                               cornerHeight: corner,
                               transform: nil))
        context.fillPath()
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}
