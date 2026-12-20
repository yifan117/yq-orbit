// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Combine
import Foundation
import ScreenCaptureKit

enum ScreenCaptureTool { case screenshot, scrolling }
enum QuickToolHUD {
    static var ticks: [Int] = []
    static var ends = 0
    static var cancel: (() -> Void)?
    static func showCountdown(_ n: Int, for tool: ScreenCaptureTool, onCancel: @escaping () -> Void) {
        ticks.append(n)
        cancel = onCancel
    }
    static func endCountdown(for tool: ScreenCaptureTool) { ends += 1 }
}

enum ScreenshotSupport {
    enum Tool: String { case select, expandCanvas, crop, pixelate, arrow }
}
enum ScreenshotRenderer {}
enum DefaultsKey { static let screenshotLastTool = "tool" }
final class UserDefaults {
    static let standard = UserDefaults()
    var last = ""
    func set(_ value: String, forKey: String) { last = value }
}

final class Preview {
    final class Anchor {
        var shown = true
        var completion: ((Bool) -> Void)?
        func present(_ urls: [URL], completion: @escaping (Bool) -> Void) -> Bool {
            if shown { self.completion = completion }
            return shown
        }
    }
    enum NSSound {
        static var beeps = 0
        static func beep() { beeps += 1 }
    }
    struct Model { var disabledActions: Set<Action> = [.save] }
    let model = Model()
    var dismissWork: DispatchWorkItem? = DispatchWorkItem {}
    var closed = false, systemSharing = false
    var retries = 0
    var action: (Action) -> Set<Action> = { _ in [] }
    let shareAnchor = Anchor()
    var url: URL?
    func shareFile() -> URL? { url }
    func close() { closed = true }
    func scheduleAutoDismiss() { if !systemSharing { retries += 1 } }
}

final class Overlay {
    struct Panel { let screenFrame = CGRect(x: -100, y: 50, width: 100, height: 80) }
    struct Controller { var currentPointerLocation: CGPoint?; let acceptsWindowClick = true }
    enum NSEvent { static let mouseLocation = CGPoint(x: -90, y: 70) }
    var panel: Panel?
    var controller: Controller? = Controller(currentPointerLocation: CGPoint(x: -60, y: 90))
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
    lazy var windows = [ScreenshotSupport.PickableWindow(windowID: 1, frame: bounds)]
    var hoveredWindow: ScreenshotSupport.PickableWindow?
    var hoverPoint = CGPoint.zero
    var pointerIsInside = false, highlightWindows = true
    var calls: [String] = []
    var needsDisplay = false { didSet { calls.append("draw") } }
    func pointerIsOverFullScreenControl(_ point: CGPoint) -> Bool { false }
    func refreshFullScreenControlVisibility() { calls.append("visibility") }
    func refreshCursor(at point: CGPoint) { calls.append("cursor") }
}

enum RecorderSupport {
    struct Region {
        let scale: CGFloat = 2
        let anchorRect = CGRect(x: -30, y: 10, width: 5, height: 7)
    }
}
enum ScreenshotSelectionController {
    struct Capture { let image: CGImage; let scale: CGFloat; let anchorRect: CGRect }
}

struct SCShareableContent {
    struct Window { let windowID: CGWindowID }
    static var calls = 0
    let windows = [Window(windowID: 3), Window(windowID: 7)]
    static func excludingDesktopWindows(_ excluded: Bool, onScreenWindowsOnly: Bool) async throws -> Self {
        calls += 1
        guard !excluded && onScreenWindowsOnly && calls > 1 else { throw CocoaError(.fileReadUnknown) }
        return Self()
    }
}
struct SCContentFilter { let desktopIndependentWindow: SCShareableContent.Window }
enum SCScreenshotManager {
    static var requests: [SCStreamConfiguration] = []
    static func captureImage(contentFilter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        requests.append(configuration)
        guard contentFilter.desktopIndependentWindow.windowID == 7 else { throw CocoaError(.fileReadUnknown) }
        return strip(height: 1)
    }
}

func strip(height: Int) -> CGImage {
    CGContext(data: nil, width: 2, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
}
