// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate polling, automatic scroll phases and retained image strips.

import AppKit
import CoreGraphics

/// Watches a selected region while the person scrolls it, then joins only
/// overlaps that can be identified confidently. Pixel polling also handles
/// scrollbar drags and keyboard scrolling without global event permissions.
enum ScreenshotScrollingCapture {
    final class FinishSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var requested = false

        func request() {
            lock.lock()
            requested = true
            lock.unlock()
        }

        var isRequested: Bool {
            lock.lock()
            defer { lock.unlock() }
            return requested
        }
    }

    enum Result {
        case success(ScreenshotSelectionController.Capture)
        case partial(ScreenshotSelectionController.Capture)
        case limited(ScreenshotSelectionController.Capture)
        case cancelled
        case failed
    }

    protocol AutomaticScroller {
        @MainActor func isCurrent() -> Bool
        @MainActor func scroll() -> Bool
    }

    enum AutoScrollAction: Equatable { case wait, scroll, finish, partial }

    /// The capture loop drives scrolling only after observing its previous
    /// attempt. No independent timer can keep scrolling after cancellation.
    struct AutoScrollState {
        private enum Phase {
            case initial
            case warming(TimeInterval)
            case observing(time: TimeInterval, height: Int)
        }
        private var phase = Phase.initial
        private var stalls = 0

        mutating func next(now: TimeInterval, height: Int, settled: Bool,
                           unmatched: Bool = false) -> AutoScrollAction {
            switch phase {
            case .initial:
                if !settled {
                    phase = .warming(now)
                    return .wait
                }
            case .warming(let start):
                if !settled && now - start < 1.5 { return .wait }
            case let .observing(time, baseline):
                let elapsed = now - time
                guard elapsed >= (settled ? 0.55 : 1.5) else { return .wait }
                if unmatched { return .partial }
                stalls = height > baseline ? 0 : stalls + 1
                if stalls >= 3 { return .finish }
            }
            phase = .observing(time: now, height: height)
            return .scroll
        }
    }

    /// Accepted strips live separately from polling state. A backward
    /// scroll changes the observation but never rewinds this reference.
    private struct StripStore {
        var slices: [CGImage]
        var reference: ScreenshotSupport.ScrollingSample
        var height: Int
        var retained: Int
        var columns: Range<Int>?
        var width = 0
        var footer: CGImage?

        init(_ first: CGImage, sample: ScreenshotSupport.ScrollingSample) {
            slices = [first]
            reference = sample
            height = first.height
            retained = first.height * first.width
        }

        func finish(_ result: CompletedResult, region: RecorderSupport.Region) -> Result {
            completed(slices: slices, footerSlice: footer, region: region, result: result)
        }

        enum AppendResult { case accepted, limited, failed }

        mutating func append(_ frame: CGImage, sample: ScreenshotSupport.ScrollingSample,
                             overlap: Int, matched: Range<Int>) -> AppendResult {
            func pixels(_ rows: Int) -> Int {
                Int((CGFloat(rows) / CGFloat(sample.height) * CGFloat(frame.height)).rounded())
            }
            let firstAdvance = columns == nil
            let bottom = firstAdvance ? pixels(ScreenshotSupport.scrollingFixedBottomRows(
                previous: reference, current: sample, overlap: overlap, contentColumns: matched))
                : footer?.height ?? 0
            guard let rows = ScreenshotSupport.scrollingNewContentRows(
                imageHeight: frame.height, overlap: pixels(overlap), fixedBottomRows: bottom)
            else { return .failed }

            // The matched columns are evidence of motion. Retain the whole
            // selection, including any quiet columns and a single footer.
            if firstAdvance {
                width = frame.width
                columns = matched
                guard let body = copiedStrip(from: slices[0], columns: 0..<width,
                                             topCrop: 0, bottomCrop: bottom) else { return .failed }
                slices[0] = body
                retained = width * (body.height + bottom)
            }
            func tail(_ width: Int) -> CGImage? {
                copiedStrip(from: frame, columns: 0..<width, topCrop: rows.upperBound, bottomCrop: 0)
            }
            // On a first-frame limit the original body has already been
            // trimmed, so its footer must be available before checking sizes.
            if firstAdvance && bottom > 0 {
                guard let piece = tail(width) else { return .failed }
                footer = piece
            }
            let next = height + rows.count
            guard width > 0, next <= ScreenshotSupport.scrollingCaptureMaximumPixels / width
            else { return .limited }
            guard let piece = copiedStrip(from: frame, columns: 0..<width,
                                          topCrop: rows.lowerBound, bottomCrop: bottom) else { return .failed }
            let size = piece.width * piece.height
            guard size <= ScreenshotSupport.scrollingCaptureMaximumRetainedPixels - retained
            else { return .limited }
            if !firstAdvance && bottom > 0 {
                guard let replacement = tail(width) else { return .failed }
                footer = replacement
            }
            slices.append(piece)
            reference = sample
            retained += size
            height = next
            return .accepted
        }
    }

    private static let sampleInterval: TimeInterval = 0.09
    private static let settleInterval: TimeInterval = 0.22
    private static let finishGraceInterval: TimeInterval = 0.85

    static func capture(region: RecorderSupport.Region,
                        includePointer: Bool,
                        hideYQUtilitiesWindows: Bool,
                        protectedWindowIDs: Set<CGWindowID>,
                        finishSignal: FinishSignal,
                        autoScroll: AutomaticScroller? = nil,
                        onProgress: @escaping @MainActor (Int) -> Void) async -> Result {
        do {
            try Task.checkCancellation()
            guard let source = await ScreenshotCaptureEngine.prepareDisplayRegion(
                displayID: region.displayID, pixelRect: region.pixelRect,
                includePointer: includePointer, hideYQUtilitiesWindows: hideYQUtilitiesWindows,
                protectedWindowIDs: protectedWindowIDs),
                  let firstFrame = await source.image(),
                  await autoScroll?.isCurrent() != false,
                  let first = contentFrame(firstFrame)
            else { return Task.isCancelled ? .cancelled : .failed }
            try Task.checkCancellation()
            guard let firstSample = sample(first) else { return .failed }

            let startedAt = ProcessInfo.processInfo.systemUptime
            var store = StripStore(first, sample: firstSample)
            var lastObservedSample = firstSample
            var hasUnmatchedContent = false
            var lastChangedAt = startedAt
            var lastCaptureAt = ProcessInfo.processInfo.systemUptime
            var scrollPending = false
            var finishRequestedAt: TimeInterval?
            var automatic = AutoScrollState()
            await onProgress(store.height)

            while true {
                try Task.checkCancellation()

                let now = ProcessInfo.processInfo.systemUptime
                if finishSignal.isRequested, finishRequestedAt == nil {
                    finishRequestedAt = now
                    // Take one final frame even if no wheel event was delivered.
                    scrollPending = true
                }
                if let finishRequestedAt,
                   !scrollPending || now - finishRequestedAt >= finishGraceInterval {
                    return store.finish(hasUnmatchedContent ? .partial : .success, region: region)
                }
                if now - startedAt
                    >= ScreenshotSupport.scrollingCaptureMaximumDuration
                    || store.slices.count >= ScreenshotSupport.scrollingCaptureMaximumFrames {
                    return store.finish(.limited, region: region)
                }

                // Observe pixels throughout the session. Wheel monitors miss
                // scrollbar drags, keyboard scrolling and some other apps.
                let sinceLastCapture = now - lastCaptureAt
                if sinceLastCapture < sampleInterval {
                    try await Task.sleep(nanoseconds: UInt64(
                        (sampleInterval - sinceLastCapture) * 1_000_000_000))
                    continue
                }

                guard let frame = await source.image(),
                      await autoScroll?.isCurrent() != false,
                      let current = contentFrame(frame),
                      let currentSample = sample(current)
                else {
                    return store.finish(.partial, region: region)
                }
                try Task.checkCancellation()
                lastCaptureAt = ProcessInfo.processInfo.systemUptime
                let frameIsStable = ScreenshotSupport.scrollingSamplesAreStable(
                    lastObservedSample, currentSample, contentColumns: store.columns)
                lastObservedSample = currentSample
                if !frameIsStable { lastChangedAt = lastCaptureAt }
                switch ScreenshotSupport.scrollingTransition(previous: store.reference, current: currentSample,
                                                              contentColumns: store.columns) {
                case .end:
                    hasUnmatchedContent = false
                case .advanced(let overlap, .forward, let matched):
                    switch store.append(current, sample: currentSample, overlap: overlap, matched: matched) {
                    case .limited: return store.finish(.limited, region: region)
                    case .failed: return .failed
                    case .accepted:
                        hasUnmatchedContent = false
                        await onProgress(store.height)
                    }
                case .advanced(_, .backward, _):
                    // Scrolling back never duplicates pixels already kept. A
                    // later forward movement can continue from the furthest
                    // accepted frame without inventing a seam.
                    hasUnmatchedContent = autoScroll != nil

                case .unmatched:
                    hasUnmatchedContent = true
                }

                scrollPending = !frameIsStable || lastCaptureAt - lastChangedAt < settleInterval
                if let autoScroll, !finishSignal.isRequested {
                    switch automatic.next(now: lastCaptureAt, height: store.height,
                                          settled: !scrollPending, unmatched: hasUnmatchedContent) {
                    case .wait:
                        break
                    case .finish:
                        return store.finish(.success, region: region)
                    case .partial:
                        return store.finish(.partial, region: region)
                    case .scroll:
                        // Finish and Cancel come from the main thread. Check there
                        // too, after the hop and immediately before posting.
                        let canContinue = await MainActor.run {
                            if Task.isCancelled || finishSignal.isRequested { return true }
                            return autoScroll.scroll()
                        }
                        guard canContinue else {
                            return store.finish(.partial, region: region)
                        }
                    }
                }
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed
        }
    }

    private enum CompletedResult {
        case success
        case partial
        case limited
    }

    private static func completed(slices: [CGImage],
                                  footerSlice: CGImage?,
                                  region: RecorderSupport.Region,
                                  result: CompletedResult) -> Result {
        guard !Task.isCancelled else { return .cancelled }
        var strips = slices
        if let footerSlice { strips.append(footerSlice) }
        let image = stitch(strips)
        // Cancellation during stitching takes precedence even if stitching failed.
        guard !Task.isCancelled else { return .cancelled }
        guard let image else { return .failed }

        let wrap: (ScreenshotSelectionController.Capture) -> Result
        switch result {
        case .success: wrap = Result.success
        case .partial: wrap = Result.partial
        case .limited: wrap = Result.limited
        }
        return wrap(.init(image: image, scale: region.scale, anchorRect: region.anchorRect))
    }

    /// ScreenCaptureKit can pad a region with a transparent edge row. Keeping
    /// that row in each appended strip produces a dark seam in image viewers.
    /// Remove only fully transparent outer rows/columns before matching, so the
    /// overlap and strip coordinates describe the same actual screen pixels.
    private static func contentFrame(_ image: CGImage) -> CGImage? {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return image }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        guard let first = alpha.firstIndex(where: { $0 != 0 }),
              let last = alpha.lastIndex(where: { $0 != 0 }) else { return nil }
        let top = first / width, bottom = last / width
        var left = first % width, right = last % width
        for y in top...bottom {
            if left == 0 && right == width - 1 { break }
            let start = y * width
            if let index = alpha[start..<(start + left)].firstIndex(where: { $0 != 0 }) {
                left = index - start
            }
            if let index = alpha[(start + right + 1)..<(start + width)].lastIndex(where: { $0 != 0 }) {
                right = index - start
            }
        }
        let area = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        if area.size == CGSize(width: width, height: height) { return image }
        return image.cropping(to: area)
    }

    private static func sample(_ image: CGImage) -> ScreenshotSupport.ScrollingSample? {
        // Keep native vertical rows for exact offsets and enough horizontal
        // detail to distinguish digits in a wide Terminal. A 32-column thumbnail
        // can make different digits look identical; the matcher selects a few
        // informative columns from this wider sample to bound its work.
        let width = min(256, image.width)
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &pixels,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ScreenshotSupport.ScrollingSample(width: width,
                                                 height: height,
                                                 pixels: pixels)
    }

    /// A cropped CGImage may keep its full source storage alive. Drawing the
    /// new strip into its own bitmap makes the retained-pixel guard truthful.
    private static func copiedStrip(from image: CGImage,
                                    columns: Range<Int>,
                                    topCrop: Int,
                                    bottomCrop: Int) -> CGImage? {
        let height = image.height - topCrop - bottomCrop
        guard image.width > 0, height > 0,
              topCrop >= 0, bottomCrop >= 0,
              columns.lowerBound >= 0,
              columns.upperBound <= image.width,
              !columns.isEmpty,
              let source = image.cropping(to: CGRect(x: columns.lowerBound,
                                                     y: topCrop,
                                                     width: columns.count,
                                                     height: height)),
              let context = CGContext(data: nil,
                                      width: columns.count,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: 0,
                                       width: columns.count, height: height))
        return context.makeImage()
    }

    private static func stitch(_ slices: [CGImage]) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        guard let first = slices.first else { return nil }
        guard slices.count > 1 else { return first }
        let width = slices.map(\.width).min() ?? first.width
        let height = slices.reduce(0) { $0 + $1.height }
        guard let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .none

        var bottom = 0
        for slice in slices.reversed() {
            guard !Task.isCancelled else { return nil }
            let area = CGRect(x: 0, y: 0, width: width, height: slice.height)
            guard let piece = slice.cropping(to: area) else { return nil }
            context.draw(piece, in: area.offsetBy(dx: 0, dy: CGFloat(bottom)))
            bottom += piece.height
        }
        guard !Task.isCancelled, bottom == height else { return nil }
        return context.makeImage()
    }
}
