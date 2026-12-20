// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Share preview classification, delivery and fallback selection.

import AppKit
import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ScreenCaptureKit

/// Captures window thumbnails for the switcher with ScreenCaptureKit.
///
/// Thumbnails live only in this in-memory cache: stale images make cards
/// appear instantly on the next invocation while fresh captures stream in.
/// Without Screen Recording permission the provider stays silent and the
/// switcher falls back to app icons.
final class WindowPreviewProvider {
    static let shared = WindowPreviewProvider()

    /// Longest thumbnail edge, in pixels (2x for Retina sharpness).
    private static let defaultMaxPixelSize: CGFloat = 640

    private let cache = ThumbnailCache<CGWindowID, CGImage>(
        byteBudget: 64 * 1024 * 1024,
        eviction: .callerDriven
    )
    private var lastTouched: [CGWindowID: TimeInterval] = [:]
    private static let cacheLimit = 48
    /// Eviction target; entries being refreshed may exceed it. Keep the existing
    /// budget: a smaller cache would discard more last-good previews of windows
    /// parked by Stage Manager, which cannot be recaptured until reactivated.
    /// The cache tracks the bytes; `pruneCache` picks the victims because it
    /// knows which windows are still worth keeping.
    private static let cacheByteBudget = 64 * 1024 * 1024
    private var warmTask: Task<Void, Never>?
    private var activationToken: NSObjectProtocol?
    private var pendingWarmPid: pid_t?

    init() {
        // Thumbnails are pure convenience; when the system runs out of memory
        // they are the first thing this app sheds. The cache keeps this
        // subscription for its own lifetime: warning returns half its budget,
        // critical all of it. They re-capture on the next invocation (Stage
        // Manager parked windows fall back to app icons until active again).
        cache.monitorMemoryPressure()
    }

    func cachedPreview(for windowID: CGWindowID) -> CGImage? {
        guard let image = cache.value(for: windowID) else { return nil }
        lastTouched[windowID] = ProcessInfo.processInfo.systemUptime
        return image
    }

    /// Refreshes thumbnails for the previewable `items`, invoking `onUpdate`
    /// on the main thread as each capture lands. Earlier entries are captured
    /// first, so pass items in display order. Tab entries share their host
    /// window's capture, so each backing window is captured once. The caller
    /// owns the returned task and cancels it when its panel closes or refreshes.
    func refreshPreviews(for items: [SwitcherItem],
                         maxPixelSize: CGFloat = defaultMaxPixelSize,
                         excludedAppsKey: String,
                         onUpdate: @escaping (CGWindowID, CGImage) -> Void) -> Task<Void, Never>? {
        guard Permissions.shared.screenRecording, Self.screenIsInView(),
              !Self.captureIsPaused(excludedAppsKey: excludedAppsKey) else {
            return nil
        }

        var seen = Set<CGWindowID>()
        var targets: [PreviewTarget] = []
        for item in items {
            guard let target = PreviewTarget(item), seen.insert(target.id).inserted else { continue }
            targets.append(target)
        }
        // A Dock refresh can cover a single app. Retain other live previews,
        // especially parked windows whose last clean capture cannot be repeated.
        pruneCache(keeping: seen)

        return Task(priority: .userInitiated) { [weak self, targets] in
            guard let self else { return }
            func paused() async -> Bool {
                await MainActor.run { Self.captureIsPaused(excludedAppsKey: excludedAppsKey) }
            }
            func publish(_ target: PreviewTarget, _ image: CGImage, strip: Bool) async {
                let copy: Downsampler.Bitmap
                if strip {
                    // Stage Manager artwork can only fill an empty slot.
                    let needed = await MainActor.run { !Task.isCancelled && !self.cache.contains(target.id) }
                    guard needed, let upright = Self.rectifiedStripCapture(image) else { return }
                    copy = Downsampler.bitmapCopy(of: upright)
                } else {
                    copy = Downsampler.bitmapCopy(of: image, maxPixelSize: maxPixelSize)
                }
                await MainActor.run {
                    guard !Task.isCancelled, !strip || !self.cache.contains(target.id) else { return }
                    self.store(copy, for: target.id)
                    onUpdate(target.id, copy.image)
                }
            }

            var fallback: [PreviewTarget] = []
            for target in targets {
                guard !Task.isCancelled, await !paused() else { return }
                let image = await Self.captureViaWindowServer(target.id)
                guard !Task.isCancelled else { return }
                guard let image else { fallback.append(target); continue }
                switch target.classify(image) {
                case .clipped: fallback.append(target)
                case .strip: await publish(target, image, strip: true)
                case .complete: await publish(target, image, strip: false)
                }
            }
            guard !fallback.isEmpty, await !paused(),
                  let content = await Self.windowServerCaptures.perform({
                      try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                  }) else { return }

            // Exact IDs take precedence even if a later entry matches by title.
            var exact: [CGWindowID: SCWindow] = [:]
            for window in content.windows where exact[window.windowID] == nil {
                exact[window.windowID] = window
            }
            for target in fallback {
                guard !Task.isCancelled, await !paused() else { return }
                guard let match = exact[target.id] ?? Self.bestWindowMatch(for: target, in: content.windows)
                else { continue }
                let configuration = target.configuration(for: match, limit: maxPixelSize)
                let filter = SCContentFilter(desktopIndependentWindow: match)
                guard let image = await Self.windowServerCaptures.perform({
                    try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                }) else { continue }
                guard !Task.isCancelled else { return }
                await publish(target, image, strip: target.classify(image, checkCoverage: false) == .strip)
            }
        }
    }

    // MARK: - Window-server capture

    private typealias CGSConnectionID = UInt32
    private typealias CGSCaptureFunction =
        @convention(c) (CGSConnectionID, UnsafeMutablePointer<UInt32>, UInt32, UInt32) -> Unmanaged<CFArray>?

    /// `CGSHWCaptureWindowList` — resolved at runtime so a future macOS that
    /// drops the symbol degrades to the ScreenCaptureKit path instead of
    /// failing to launch.
    private static let windowServerCapture: CGSCaptureFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSHWCaptureWindowList")
        else { return nil }
        return unsafeBitCast(symbol, to: CGSCaptureFunction.self)
    }()

    private static let windowServerConnection: CGSConnectionID = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSMainConnectionID")
        else { return 0 }
        typealias ConnectionFunction = @convention(c) () -> CGSConnectionID
        return unsafeBitCast(symbol, to: ConnectionFunction.self)()
    }()

    /// Best resolution + ignore the global clip shape, so parked, minimized and
    /// other-Space windows come back as their real, untransformed content.
    private static let windowServerCaptureOptions: UInt32 = (1 << 8) | (1 << 11)

    /// Shared by every preview provider, the screenshot tool and Watch.
    /// Cancelling a caller must not let another capture overlap its
    /// unfinished system call.
    private static let windowServerCaptures = WindowServerCaptureQueue(
        checkPermission: WindowServerCaptureQueue.screenRecordingCheck ?? {})

    /// ScreenCaptureKit captures that run on their own, like Watch's
    /// readings, take their turn with the window-server ones.
    static func captureViaScreenCaptureKit<Value>(_ operation: @escaping () async -> Value?) async -> Value? {
        await windowServerCaptures.perform(operation)
    }

    /// Paused, or stuck behind a capture that has not come back: a capture
    /// asked for now is refused, which says nothing about the window.
    static var capturesArePaused: Bool { !windowServerCaptures.acceptsCaptures }

    /// Internal so the screenshot tool can reuse the existing window capture.
    /// Background warming passes `waitingForOtherCaptures: false`: it is
    /// optional work and skips a window rather than queue behind a slow capture.
    static func captureViaWindowServer(_ windowID: CGWindowID,
                                       waitingForOtherCaptures: Bool = true) async -> CGImage? {
        guard windowServerConnection != 0, let capture = windowServerCapture else { return nil }
        return await windowServerCaptures.capture(waitingForOtherCaptures: waitingForOtherCaptures) {
            var id = UInt32(windowID)
            guard let array = capture(windowServerConnection, &id, 1, windowServerCaptureOptions)?
                .takeRetainedValue(),
                CFArrayGetCount(array) > 0,
                let value = CFArrayGetValueAtIndex(array, 0)
            else { return nil }
            let candidate = unsafeBitCast(value, to: CFTypeRef.self)
            guard CFGetTypeID(candidate) == CGImage.typeID else { return nil }
            let image = unsafeBitCast(candidate, to: CGImage.self)
            guard image.width > 1, image.height > 1 else { return nil }
            return image
        }
    }

    private static let rectifyContext = CIContext()

    /// Recovers an upright preview from Stage Manager's tilted strip artwork:
    /// finds the opaque quadrilateral and reverses the perspective transform.
    /// Lower resolution than a real capture, so it is only used when nothing
    /// better is cached, and a clean capture replaces it as soon as the window
    /// becomes active.
    private static func rectifiedStripCapture(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard min(width, height) > 16 else { return nil }

        // Keep the RGBA backing store alive only long enough to read its alpha plane.
        func alphaPlane() -> [UInt8]? {
            let rowBytes = width * 4
            guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            bitmap.clear(bounds)
            bitmap.draw(image, in: bounds)
            guard let pixels = bitmap.data else { return nil }
            return withExtendedLifetime(bitmap) {
                let bytes = UnsafeRawBufferPointer(start: pixels, count: rowBytes * height)
                return stride(from: 3, to: bytes.count, by: 4).map { bytes[$0] }
            }
        }

        func uprightImage() -> CIImage? {
            guard let alpha = alphaPlane(),
                  let quad = SwitcherSupport.opaqueQuadCorners(alpha: alpha, width: width, height: height)
            else { return nil }

            // The scanned rows start at the top. Core Image counts from the bottom.
            func corner(_ p: CGPoint) -> CIVector {
                CIVector(x: p.x, y: CGFloat(height - 1) - p.y)
            }
            return CIFilter(name: "CIPerspectiveCorrection", parameters: [
                kCIInputImageKey: CIImage(cgImage: image),
                "inputTopLeft": corner(quad.topLeft), "inputTopRight": corner(quad.topRight),
                "inputBottomLeft": corner(quad.bottomLeft), "inputBottomRight": corner(quad.bottomRight)
            ])?.outputImage
        }

        guard let upright = uprightImage() else { return nil }
        let size = upright.extent.size
        guard size.width > 16, size.height > 16 else { return nil }

        // Only enlarge small previews. A failed enhancement still leaves a usable correction.
        func enhancedPreview() -> CIImage? {
            let factor = min(3, 900 / max(size.width, size.height))
            guard factor > 1.05,
                  let scaled = CIFilter(name: "CILanczosScaleTransform", parameters: [
                      kCIInputImageKey: upright, kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1.0
                  ])?.outputImage else { return nil }
            return CIFilter(name: "CISharpenLuminance", parameters: [
                kCIInputImageKey: scaled, kCIInputSharpnessKey: 0.5
            ])?.outputImage
        }

        let result = enhancedPreview() ?? upright
        return rectifyContext.createCGImage(result, from: result.extent)
    }

    // MARK: - Cache lifetime

    private func pruneCache(keeping active: Set<CGWindowID>) {
        let existing = Self.existingWindowIDs() ?? cache.keys
        func evict(_ ids: some Sequence<CGWindowID>) {
            for id in ids {
                cache.removeValue(for: id)
                lastTouched.removeValue(forKey: id)
            }
        }
        evict(cache.keys.subtracting(existing))
        lastTouched = lastTouched.filter { cache.contains($0.key) }
        evict(SwitcherSupport.staleCacheVictims(ids: cache.keys, active: active,
                                                lastTouched: lastTouched, limit: Self.cacheLimit))
        // Cost is sampled after the count limit has been enforced.
        evict(SwitcherSupport.cacheByteBudgetVictims(sizes: cache.costs, active: active,
                                                     lastTouched: lastTouched, budget: Self.cacheByteBudget))
    }

    private static func existingWindowIDs() -> Set<CGWindowID>? {
        guard let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return Set(info.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    private func store(_ bitmap: Downsampler.Bitmap, for id: CGWindowID) {
        cache.insert(bitmap.image, cost: bitmap.cost, for: id)
        lastTouched[id] = ProcessInfo.processInfo.systemUptime
    }

    // MARK: - Opportunistic warming

    /// Windows parked in the Stage Manager strip cannot be captured (every API
    /// returns the strip's tilted artwork), so the cache is warmed the moment
    /// an app becomes active — its windows are capturable right then. By the
    /// time the switcher opens, most tiles have a real last-seen preview even
    /// if their window is parked again.
    func startWarming() {
        guard activationToken == nil else { return }
        activationToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self?.scheduleWarm(pid: app.processIdentifier)
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            scheduleWarm(pid: front.processIdentifier)
        }
    }

    func stopWarming() {
        if let activationToken {
            NSWorkspace.shared.notificationCenter.removeObserver(activationToken)
        }
        activationToken = nil
        pendingWarmPid = nil
        warmTask?.cancel()
        warmTask = nil
    }

    /// The activated app's windows are listed here, off the main thread. A
    /// slow app can hold that Accessibility walk for seconds, which must not
    /// tie up a thread Swift's tasks share.
    private static let warmEnumerationQueue = DispatchQueue(label: "com.yqsoftware.utilities.preview.warm-enumeration",
                                                            qos: .utility)

    /// Waits for the stage/space transition to settle, then captures the
    /// activated app's windows. Never prunes: warming only adds fresh entries.
    private func scheduleWarm(pid: pid_t) {
        // Only the switcher warms, so its own paused apps apply.
        let excludedAppsKey = DefaultsKey.switcherPreviewExcludedApps
        guard Permissions.shared.screenRecording, Self.screenIsInView(),
              !Self.captureIsPaused(excludedAppsKey: excludedAppsKey) else { return }
        pendingWarmPid = pid
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self,
                  self.pendingWarmPid == pid,
                  self.activationToken != nil,
                  Self.screenIsInView(),
                  !Self.captureIsPaused(excludedAppsKey: excludedAppsKey)
            else { return }
            self.pendingWarmPid = nil
            warmTask?.cancel()
            // Taken here, on the main queue, before the task starts.
            let snapshot = WindowEnumerator.snapshot()
            // Detached: this closure runs on the main queue, so a plain Task
            // would inherit the main actor, and the alpha check, the Stage
            // Manager strip rectification and the downscaled copy of every
            // window below would run on the main thread after each activation.
            // The listing itself stays on the warm enumeration queue.
            warmTask = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                let items = await withCheckedContinuation { continuation in
                    Self.warmEnumerationQueue.async {
                        continuation.resume(returning: WindowEnumerator.listWindows(for: pid, snapshot: snapshot))
                    }
                }
                guard !items.isEmpty, !Task.isCancelled else { return }
                for item in items {
                    guard !Task.isCancelled, let target = PreviewTarget(item) else { continue }
                    let paused = await MainActor.run { Self.captureIsPaused(excludedAppsKey: excludedAppsKey) }
                    guard !paused else { return }
                    let result = await Self.captureViaWindowServer(target.id, waitingForOtherCaptures: false)
                    guard !Task.isCancelled else { return }
                    if let result { await self.warm(target, with: result) }
                }
                await MainActor.run { self.pruneCache(keeping: []) }
            }
        }
    }

    /// Apps still become active with the displays off, as when a script
    /// launches one, so the switcher asks before capturing.
    private func warm(_ target: PreviewTarget, with image: CGImage) async {
        let kind = target.classify(image)
        let copy: Downsampler.Bitmap
        switch kind {
        case .clipped: return
        case .complete: copy = Downsampler.bitmapCopy(of: image, maxPixelSize: Self.defaultMaxPixelSize)
        case .strip:
            let needed = await MainActor.run { !Task.isCancelled && !self.cache.contains(target.id) }
            guard needed, let upright = Self.rectifiedStripCapture(image) else { return }
            copy = Downsampler.bitmapCopy(of: upright)
        }
        await MainActor.run {
            guard !Task.isCancelled, kind != .strip || !self.cache.contains(target.id) else { return }
            self.store(copy, for: target.id)
        }
    }

    private static func screenIsInView() -> Bool {
        SwitcherSupport.screenIsInView(session: CGSessionCopyCurrentDictionary() as? [String: Any],
                                       displaysAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
    }

    private static func captureIsPaused(excludedAppsKey: String) -> Bool {
        let excluded = Defaults.sanitizedBundleIdentifierList(
            UserDefaults.standard.stringArray(forKey: excludedAppsKey) ?? [])
        let front = NSWorkspace.shared.frontmostApplication
        return SwitcherSupport.shouldPausePreviewCapture(
            frontmostBundleIdentifier: front?.bundleIdentifier,
            frontmostExecutablePath: front?.executableURL?.path,
            excludedBundleIdentifiers: excluded)
    }

    private struct PreviewTarget {
        let id: CGWindowID
        let pid: pid_t
        let title: String
        let frame: CGRect
        let isMinimized: Bool

        init?(_ item: SwitcherItem) {
            guard let id = item.previewWindowID else { return nil }
            self.id = id
            pid = item.windowOwnerPID
            title = item.title
            frame = item.frame
            isMinimized = item.isMinimized
        }

        enum Content { case complete, clipped, strip }

        func classify(_ image: CGImage, checkCoverage: Bool = true) -> Content {
            if let grid = SwitcherSupport.alphaGrid(of: image),
               SwitcherSupport.captureLooksTransformed(alphaGrid: grid) { return .strip }
            // Minimized windows can have placeholder bounds. The independent
            // ScreenCaptureKit path already includes off-display content.
            guard checkCoverage, !isMinimized else { return .complete }
            return SwitcherSupport.captureCoversWindow(
                imageWidth: image.width, imageHeight: image.height, windowSize: frame.size) ? .complete : .clipped
        }

        func configuration(for window: SCWindow, limit: CGFloat) -> SCStreamConfiguration {
            let actual = window.frame
            let source = actual.width > 1 && actual.height > 1 ? actual : frame
            let scale = min(1, limit / max(source.width, source.height, 1))
            func pixels(_ length: CGFloat) -> Int { max(1, Int((length * scale).rounded())) }
            let config = SCStreamConfiguration()
            config.width = pixels(source.width)
            config.height = pixels(source.height)
            config.showsCursor = false
            return config
        }
    }

    private static func bestWindowMatch(for target: PreviewTarget, in windows: [SCWindow]) -> SCWindow? {
        var nearest: SCWindow?
        var threshold: CGFloat = 80
        var only: SCWindow?
        var count = 0
        for window in windows where window.owningApplication?.processID == target.pid {
            if titlesMatch(window.title, target.title) { return window }
            count += 1
            only = window
            let distance = frameDistance(window.frame, target.frame)
            if distance < threshold {
                nearest = window
                threshold = distance
            }
        }
        return count == 1 ? only : nearest
    }

    private static func titlesMatch(_ lhs: String?, _ rhs: String) -> Bool {
        let left = (lhs ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return false }
        return left == right
    }

    private static func frameDistance(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        abs(lhs.midX - rhs.midX)
            + abs(lhs.midY - rhs.midY)
            + abs(lhs.width - rhs.width)
            + abs(lhs.height - rhs.height)
    }
}
