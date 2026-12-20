// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Share window parsing and draw verified attachment layers incrementally.

import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Raw pixel acquisition for the screenshot tool. Displays go through
/// ScreenCaptureKit; a clicked window prefers the window server so the result
/// is the window's own crisp buffer (rounded corners, no neighbors bleeding
/// in), with ScreenCaptureKit as the fallback. The windows the screenshot
/// workflow puts on screen are always excluded so captures never contain the
/// tool taking them; the rest of the app follows the visibility preference.
enum ScreenshotCaptureEngine {

    /// Full-resolution capture of one display.
    static func captureDisplay(_ displayID: CGDirectDisplayID,
                               includePointer: Bool,
                               hideYQUtilitiesWindows: Bool,
                               protectedWindowIDs: Set<CGWindowID>) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
        else { return nil }
        guard let display = content.displays.first(where: { $0.displayID == displayID })
        else { return nil }

        let ownWindows = await excludedOwnWindows(in: content,
                                            hideYQUtilitiesWindows: hideYQUtilitiesWindows,
                                            protectedWindowIDs: protectedWindowIDs)
        return await captureDisplay(display,
                                    scale: screenScale(for: displayID),
                                    excluding: ownWindows,
                                    includePointer: includePointer)
    }

    static func captureDisplayRegion(displayID: CGDirectDisplayID,
                                     pixelRect: CGRect,
                                     includePointer: Bool,
                                     hideYQUtilitiesWindows: Bool,
                                     protectedWindowIDs: Set<CGWindowID>) async -> CGImage? {
        guard let capture = await prepareDisplayRegion(
            displayID: displayID, pixelRect: pixelRect, includePointer: includePointer,
            hideYQUtilitiesWindows: hideYQUtilitiesWindows, protectedWindowIDs: protectedWindowIDs)
        else { return nil }
        return await capture.image()
    }

    /// Immutable capture configuration owned by one scrolling session. Resolving
    /// shareable windows for every frame adds latency and loses page overlap.
    final class RegionCapture: @unchecked Sendable {
        private let filter: SCContentFilter
        private let configuration: SCStreamConfiguration

        init(filter: SCContentFilter, configuration: SCStreamConfiguration) {
            self.filter = filter
            self.configuration = configuration
        }

        func image() async -> CGImage? {
            try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                       configuration: configuration)
        }
    }

    /// `keepsIslandOut` leaves the island out even where it normally shows in
    /// captures, for a reading that must not see the island itself change.
    static func prepareDisplayRegion(displayID: CGDirectDisplayID,
                                     pixelRect: CGRect,
                                     includePointer: Bool,
                                     hideYQUtilitiesWindows: Bool,
                                     protectedWindowIDs: Set<CGWindowID>,
                                     keepsIslandOut: Bool = false) async -> RegionCapture? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true),
            let display = content.displays.first(where: { $0.displayID == displayID })
        else { return nil }
        let scale = screenScale(for: displayID)
        let displayPixels = CGRect(x: 0, y: 0,
                                   width: CGFloat(display.width) * scale,
                                   height: CGFloat(display.height) * scale)
        let clamped = ScreenshotSupport.clamp(pixelRect, to: displayPixels).integral
        guard !clamped.isEmpty else { return nil }
        let ownWindows = await excludedOwnWindows(in: content,
                                            hideYQUtilitiesWindows: hideYQUtilitiesWindows,
                                            protectedWindowIDs: protectedWindowIDs,
                                            keepsIslandOut: keepsIslandOut)
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: clamped.minX / scale,
                                          y: clamped.minY / scale,
                                          width: clamped.width / scale,
                                          height: clamped.height / scale)
        configuration.width = max(1, Int(clamped.width))
        configuration.height = max(1, Int(clamped.height))
        configuration.showsCursor = includePointer
        configuration.colorSpaceName = CGColorSpace.sRGB
        return RegionCapture(filter: filter, configuration: configuration)
    }

    /// Captures every given screen, keyed by display id. Screens that fail
    /// are simply absent; the caller decides how to degrade.
    static func captureAllDisplays(includePointer: Bool,
                                   hideYQUtilitiesWindows: Bool,
                                   protectedWindowIDs: Set<CGWindowID>) async -> [CGDirectDisplayID: CGImage] {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
        else { return [:] }
        let ownWindows = await excludedOwnWindows(in: content,
                                            hideYQUtilitiesWindows: hideYQUtilitiesWindows,
                                            protectedWindowIDs: protectedWindowIDs)
        var result: [CGDirectDisplayID: CGImage] = [:]
        for screen in NSScreen.screens {
            let id = screen.displayID
            guard id != 0,
                  let display = content.displays.first(where: { $0.displayID == id })
            else { continue }
            if let image = await captureDisplay(display,
                                                scale: screen.backingScaleFactor,
                                                excluding: ownWindows,
                                                includePointer: includePointer) {
                result[id] = image
            }
        }
        return result
    }

    /// The app's own windows a display capture must leave out, resolved
    /// against the same shareable-content snapshot the capture will use.
    @MainActor
    private static func excludedOwnWindows(in content: SCShareableContent,
                                           hideYQUtilitiesWindows: Bool,
                                           protectedWindowIDs: Set<CGWindowID>,
                                           keepsIslandOut: Bool = false) -> [SCWindow] {
        let ownWindowIDs = Set(content.windows.compactMap { window in
            window.owningApplication?.processID == getpid() ? window.windowID : nil
        })
        // The island has its own preference for captures, independent of
        // hiding the app's ordinary windows. It leaves itself out while it is
        // the capture interface, so a selection's photograph, taken before
        // the island turns into the controls, shows it as people saw it.
        let islandIDs = !keepsIslandOut && NotchSupport.isEnabled()
            ? NotchService.shared.captureVisibleWindowIDs : []
        let excludedIDs = ScreenshotCapturePolicy.excludedWindowIDs(
            hideYQUtilitiesWindows: hideYQUtilitiesWindows,
            ownWindowIDs: ownWindowIDs,
            protectedWindowIDs: protectedWindowIDs,
            islandWindowIDs: islandIDs)
        return content.windows.filter { excludedIDs.contains($0.windowID) }
    }

    private static func captureDisplay(_ display: SCDisplay,
                                       scale: CGFloat,
                                       excluding ownWindows: [SCWindow],
                                       includePointer: Bool) async -> CGImage? {
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int((CGFloat(display.width) * scale).rounded()))
        configuration.height = max(1, Int((CGFloat(display.height) * scale).rounded()))
        configuration.showsCursor = includePointer
        configuration.colorSpaceName = CGColorSpace.sRGB
        return try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                           configuration: configuration)
    }

    /// The window's own buffer via the window server (same capture the
    /// switcher thumbnails use), full resolution, falling back to
    /// ScreenCaptureKit when the private route is unavailable or when it
    /// returns only the visible slice of a window that runs off the screen.
    /// The scale comes back with the image: a composite with what the app
    /// stacked on the window is drawn at the scale its layers were captured
    /// at, which on mixed displays can differ from the one asked for.
    static func captureWindow(_ windowID: CGWindowID,
                              scale: CGFloat,
                              preferComposited: Bool = false) async -> (image: CGImage, scale: CGFloat)? {
        // A sheet or dialog the app stacked on the window is a window of its
        // own, and neither single-window route draws it (issue #1098). The
        // window list answers this without waiting on shareable content, so
        // the ordinary capture keeps the faster route.
        let onScreen = onScreenWindows()
        if let target = onScreen.first(where: { $0.id == windowID }) {
            var plan = ScreenshotCapturePolicy.attachedCapturePlan(target: target, frontToBack: onScreen)
            if let geometricPlan = plan, Permissions.shared.accessibility {
                let confirmedIDs = accessibilityAttachedWindowIDs(
                    targetWindowID: target.id,
                    ownerPID: target.ownerPID,
                    candidateWindowIDs: Array(geometricPlan.windowIDs.dropFirst()))
                plan = ScreenshotCapturePolicy.confirmedAttachment(
                    geometricPlan, confirmedIDs: confirmedIDs)
            }
            // A filtered display capture includes the window's composited
            // video layers without exposing pixels belonging to other apps.
            if plan == nil && preferComposited { plan = .init(windowIDs: [windowID], bounds: target.frame) }
            if let plan {
                if let result = await captureAttached(plan) { return result }
                if plan.windowIDs.count > 1 {
                    let wanted = Set(plan.windowIDs)
                    var frames = [CGWindowID: CGRect]()
                    for window in onScreen where wanted.contains(window.id) && frames[window.id] == nil {
                        frames[window.id] = window.frame
                    }
                    if let result = await composeAttached(plan, frames: frames) { return result }
                }
            }
        }
        // Frozen selections promise a complete window. Only ordinary
        // captures may retain a clipped server buffer as a last resort.
        let fallback: CGImage?
        if preferComposited {
            fallback = nil
        } else {
            fallback = await WindowPreviewProvider.captureViaWindowServer(windowID)
            guard !Task.isCancelled else { return nil }
            if let image = fallback {
                guard let size = windowBounds(windowID)?.size else { return (image, scale) }
                if SwitcherSupport.captureCoversWindow(imageWidth: image.width, imageHeight: image.height,
                                                       windowSize: size) { return (image, scale) }
            }
        }
        let independent = await captureIndependentWindow(windowID, scale: scale, requireFullFrame: preferComposited)
        return (independent ?? fallback).map { ($0, scale) }
    }

    /// The window drawn on its own by ScreenCaptureKit, whole wherever it
    /// sits. Watch reads a window through this as well, in its capture turn.
    static func captureIndependentWindow(_ windowID: CGWindowID, scale: CGFloat,
                                         requireFullFrame: Bool = false) async -> CGImage? {
        func configuration(for frame: CGRect) -> SCStreamConfiguration {
            func pixels(_ points: CGFloat) -> Int {
                max(1, Int((points * scale).rounded()))
            }
            let stream = SCStreamConfiguration()
            stream.width = pixels(frame.width)
            stream.height = pixels(frame.height)
            // Automatic resolution can upscale a lower-resolution window buffer.
            stream.captureResolution = .best
            stream.colorSpaceName = CGColorSpace.sRGB
            stream.showsCursor = false
            if requireFullFrame { stream.ignoreGlobalClipSingleWindow = true }
            return stream
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let target = content.windows.first(where: { $0.windowID == windowID }) else { return nil }
            let stream = configuration(for: target.frame)
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: stream)
            guard requireFullFrame else { return image }
            let complete = ScreenshotCapturePolicy.layerCoversFrame(
                imageWidth: image.width, imageHeight: image.height, frame: target.frame, scale: scale)
            return complete ? image : nil
        } catch {
            return nil
        }
    }

    /// On-screen windows front to back, as the attached-window decision needs
    /// them. Ordinary layer-zero windows only, so a menu or the Dock cannot
    /// read as something stacked on the clicked window.
    private static func onScreenWindows() -> [ScreenshotCapturePolicy.CaptureWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return captureWindows(in: info)
    }

    private static func captureWindows(in info: [[String: Any]]) -> [ScreenshotCapturePolicy.CaptureWindow] {
        info.compactMap { entry in
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: CGFloat]
            else { return nil }
            if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha <= 0.01 { return nil }
            return ScreenshotCapturePolicy.CaptureWindow(
                id: id,
                ownerPID: pid,
                frame: CGRect(x: boundsDict["X"] ?? 0,
                              y: boundsDict["Y"] ?? 0,
                              width: boundsDict["Width"] ?? 0,
                              height: boundsDict["Height"] ?? 0),
                isUntitled: (entry[kCGWindowName as String] as? String)?.isEmpty ?? true)
        }
    }

    /// The geometric candidates Accessibility does not positively identify as
    /// standard windows. `nil` means the app did not provide a window map that
    /// names the target.
    private static func accessibilityAttachedWindowIDs(
        targetWindowID: CGWindowID,
        ownerPID: pid_t,
        candidateWindowIDs: [CGWindowID]) -> Set<CGWindowID>? {
        guard AXIsProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(ownerPID)
        guard let windows = accessibilityElements(application, kAXWindowsAttribute as CFString)
        else { return nil }

        // Only index the proposed group. Reading backwards keeps the last
        // element for a repeated ID and lets us stop once the group is complete.
        var missing = Set(candidateWindowIDs)
        missing.insert(targetWindowID)
        var elementsByID = [CGWindowID: AXUIElement]()
        for window in windows.reversed() {
            guard let id = AXWindowResolver.windowID(for: window), missing.remove(id) != nil else { continue }
            elementsByID[id] = window
            if missing.isEmpty { break }
        }
        guard !missing.contains(targetWindowID) else { return nil }

        var confirmed: Set<CGWindowID> = []
        for candidateID in candidateWindowIDs {
            guard let element = elementsByID[candidateID] else {
                // AX had no answer for this one — only a window AX positively identifies as standard is filtered out.
                confirmed.insert(candidateID)
                continue
            }
            // The standard set matches what the auto-quit and enumeration paths already read.
            if let subrole = accessibilityString(element, kAXSubroleAttribute as CFString),
               subrole == (kAXStandardWindowSubrole as String) || subrole == "AXFullScreenWindow" {
                continue
            }
            confirmed.insert(candidateID)
        }
        return confirmed
    }

    private static func accessibilityElements(_ element: AXUIElement,
                                              _ attribute: CFString) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let elements = value as? [AXUIElement]
        else { return nil }
        return elements
    }

    private static func accessibilityString(_ element: AXUIElement,
                                            _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success
        else { return nil }
        return value as? String
    }

    /// Draws the clicked window together with what the app stacked on it.
    /// ScreenCaptureKit is the only route that takes more than one window. It
    /// captures their composited display, then crops it to the area they cover.
    /// `nil` leaves the single-window routes to answer. The scale is that
    /// display's, which the crop keeps.
    private static func captureAttached(
        _ plan: ScreenshotCapturePolicy.AttachedCapturePlan) async -> (image: CGImage, scale: CGFloat)? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
        else { return nil }
        let wanted = Set(plan.windowIDs)
        var lookup = [CGWindowID: Int]()
        let snapshot = content.windows
        for (index, window) in snapshot.enumerated() where wanted.contains(window.windowID) {
            if lookup[window.windowID] == nil { lookup[window.windowID] = index }
            if lookup.count == wanted.count { break }
        }
        let windows = plan.windowIDs.compactMap { lookup[$0].map { snapshot[$0] } }
        // If any of the target is missing from this display, fall back to
        // the complete window buffers. A clipped still cannot stand in.
        guard windows.count == plan.windowIDs.count,
              let display = ScreenshotCapturePolicy.displayCoveringWindow(
                plan.bounds, in: content.displays, frame: \.frame),
              let screen = NSScreen.screens.first(where: { $0.displayID == display.displayID }),
              let mainScreen = NSScreen.screens.first
        else { return nil }
        let filter = SCContentFilter(display: display, including: windows)
        let configuration = SCStreamConfiguration()
        let pixelScale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int((CGFloat(display.width) * pixelScale).rounded()))
        configuration.height = max(1, Int((CGFloat(display.height) * pixelScale).rounded()))
        configuration.showsCursor = false
        configuration.colorSpaceName = CGColorSpace.sRGB
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                      configuration: configuration)
        else { return nil }
        let cocoaBounds = ScreenshotSupport.cocoaRect(fromWindowServer: plan.bounds,
                                                      mainScreenHeight: mainScreen.frame.height)
        let viewBounds = ScreenshotSupport.flippedViewRect(fromCocoa: cocoaBounds,
                                                           screenFrame: screen.frame)
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let pixelBounds = ScreenshotSupport.imagePixelRect(
            fromView: viewBounds,
            viewSize: screen.frame.size,
            imageSize: imageBounds.size)
        var cropBounds = ScreenshotSupport.clamp(pixelBounds, to: imageBounds)
        guard !cropBounds.isEmpty else { return nil }
        if cropBounds == imageBounds { return (image, pixelScale) }
        let packedBounds = ScreenshotSupport.clamp(
            CGRect(origin: .zero, size: cropBounds.size), to: imageBounds)
        if packedBounds != cropBounds, let alpha = alphaCoverage(of: image) {
            cropBounds = ScreenshotSupport.attachedCaptureCrop(
                placed: cropBounds, packed: packedBounds, coverage: alpha)
        }
        guard let crop = image.cropping(to: cropBounds) else { return nil }
        // Release the display buffer when possible, keeping the captured layers if the copy fails.
        return (ScreenshotSupport.independentImage(crop) ?? crop, pixelScale)
    }

    /// The image's alpha, one byte per pixel with the top row first, which is
    /// all it takes to tell where the included windows were drawn.
    private static func alphaCoverage(of image: CGImage) -> ScreenshotSupport.AlphaCoverage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        let drawn = alpha.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? ScreenshotSupport.AlphaCoverage(alpha: alpha, width: width, height: height) : nil
    }

    /// The clicked window and what the app stacked on it, each from its own
    /// buffer, layered back to front on a canvas the size of the clicked
    /// window. Every layer has to cover its frame whole at one scale: a
    /// window-server buffer cut at a display edge or seam (a window spanning
    /// two displays is drawn on only one of them while displays have
    /// separate Spaces) is recaptured through its own ScreenCaptureKit
    /// filter, and `nil` leaves the single-window capture to answer when that
    /// is not whole either. The scale is the one the layers were captured
    /// at, not necessarily the clicked display's.
    private static func composeAttached(_ plan: ScreenshotCapturePolicy.AttachedCapturePlan,
                                        frames: [CGWindowID: CGRect]) async -> (image: CGImage, scale: CGFloat)? {
        let candidates = Array(Set(NSScreen.screens.map(\.backingScaleFactor)))
        guard let targetID = plan.windowIDs.first, let targetFrame = frames[targetID],
              !candidates.isEmpty else { return nil }
        var content: SCShareableContent?
        func independentCapture(_ id: CGWindowID, frame: CGRect, scale: CGFloat) async -> CGImage? {
            func snapshot() async throws -> SCShareableContent {
                if let content { return content }
                let fetched = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                content = fetched
                return fetched
            }

            func pixels(_ length: CGFloat) -> Int {
                max(1, Int((length * scale).rounded()))
            }

            guard let available = try? await snapshot(),
                  let target = available.windows.first(where: { $0.windowID == id }) else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let stream = SCStreamConfiguration()
            stream.width = pixels(frame.width)
            stream.height = pixels(frame.height)
            stream.captureResolution = .best
            stream.showsCursor = false
            stream.colorSpaceName = CGColorSpace.sRGB
            // The layer can span displays. Request all pixels beyond the display edge too.
            stream.ignoreGlobalClipSingleWindow = true
            return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: stream)
        }

        let first = await WindowPreviewProvider.captureViaWindowServer(targetID)
        guard let policy = ScreenshotCapturePolicy.compositeTargetCapture(
            buffer: first.map { ($0.width, $0.height) }, frame: targetFrame, candidates: candidates)
        else { return nil }
        let scale = policy.scale
        func covers(_ image: CGImage, _ frame: CGRect) -> Bool {
            ScreenshotCapturePolicy.layerCoversFrame(imageWidth: image.width, imageHeight: image.height,
                                                     frame: frame, scale: scale)
        }
        let width = max(1, Int((plan.bounds.width * scale).rounded()))
        let height = max(1, Int((plan.bounds.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)
                                          ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        // Composite incrementally. Keep the scale fixed even if a later
        // layer needs an independent capture to replace a clipped buffer.
        for (index, id) in plan.windowIDs.enumerated() {
            guard let frame = frames[id] else { return nil }
            let buffer: CGImage?
            if index == 0 {
                switch policy {
                case .buffer: buffer = first
                case .recapture: buffer = nil
                }
            } else {
                buffer = await WindowPreviewProvider.captureViaWindowServer(id)
            }
            let image: CGImage
            if let buffer, covers(buffer, frame) {
                image = buffer
            } else {
                guard let replacement = await independentCapture(id, frame: frame, scale: scale),
                      covers(replacement, frame) else { return nil }
                image = replacement
            }
            let rect = ScreenshotCapturePolicy.compositeRect(for: frame, in: plan.bounds, scale: scale)
            context.draw(image, in: rect)
        }
        return context.makeImage().map { ($0, scale) }
    }

    /// The window's size as the window server knows it, used to tell a whole
    /// window capture from one clipped to the part inside a display.
    private static func windowBounds(_ windowID: CGWindowID) -> CGRect? {
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let dict = info.first?[kCGWindowBounds as String] as? [String: CGFloat]
        else { return nil }
        let bounds = CGRect(x: dict["X"] ?? 0, y: dict["Y"] ?? 0,
                            width: dict["Width"] ?? 0, height: dict["Height"] ?? 0)
        return bounds.width > 1 && bounds.height > 1 ? bounds : nil
    }

    /// On-screen windows a click can capture, front to back, in the window
    /// server's global top-left coordinates. Ordinary layer-zero windows from
    /// this process follow the visibility preference, except for capture UI.
    static func pickableWindows(hideYQUtilitiesWindows: Bool,
                                protectedWindowIDs: Set<CGWindowID>)
        -> [(id: CGWindowID, bounds: CGRect)] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let visible = captureWindows(in: info)
        let borders = ScreenshotCapturePolicy.decorationWindowIDs(frontToBack: visible)
        return visible.compactMap { window in
            guard window.frame.width >= 40, window.frame.height >= 40, !borders.contains(window.id),
                  ScreenshotCapturePolicy.canPickWindow(
                    window.id, isOwnWindow: window.ownerPID == ownPID,
                    hideYQUtilitiesWindows: hideYQUtilitiesWindows,
                    protectedWindowIDs: protectedWindowIDs) else { return nil }
            return (window.id, window.frame)
        }
    }

    private static func screenScale(for displayID: CGDirectDisplayID) -> CGFloat {
        NSScreen.screens.first { $0.displayID == displayID }?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2
    }
}

extension NSScreen {
    /// The CoreGraphics display id behind this screen; 0 when missing, which
    /// callers treat as not capturable.
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
