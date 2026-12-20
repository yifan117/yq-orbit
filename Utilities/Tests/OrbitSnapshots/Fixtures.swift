// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AppKit
import SwiftUI
import class ScreenCaptureKit.SCStreamConfiguration

private let record = ScreenshotShareRecord(id: "abc", endpoint: URL(string: "https://example.invalid/base/")!,
                                          expiresAt: .distantFuture, deleteToken: "test-only")

@main enum Checks {
    @MainActor static func main() async throws {
        let suite = TestSuite()
        OrbitSnapshotsRegressionTests.run(suite)
        try ScreenshotSupport.checkCleanup(suite, root: URL(fileURLWithPath: CommandLine.arguments[1]))
        ScreenshotRenderer.checkPixels(suite)
        await Engine.checkWindow(suite)
        await ScreenshotShareService.shared.checkResponses(suite)
        await Uploader.checkShare(suite)
        await ScreenshotQuickPreviewController.checkDeletion(suite)
        Guide.check(suite)
        Preview.check(suite)
        suite.finish()
    }
}

enum ScreenshotSupport {
    static func checkCleanup(_ suite: TestSuite, root: URL) throws {
        let manager = FileManager.default
        func item(_ n: Int) -> URL {
            root.appendingPathComponent("ScreenshotDrag-00000000-1234-abcd-1234-00000000000\(n)")
        }
        let malformed = root.appendingPathComponent("ScreenshotDrag-keep")
        try manager.createDirectory(at: malformed, withIntermediateDirectories: false)
        try manager.createDirectory(at: item(1).appendingPathComponent("nested"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: item(2), withDestinationURL: malformed)
        try Data([1]).write(to: item(3))
        for _ in 0..<2 { removeTemporaryDragDirectories(directory: root) }
        suite.expect(!manager.fileExists(atPath: item(1).path), "Remove the whole valid UUID directory")
        suite.expect([item(2), item(3), malformed].allSatisfy { manager.fileExists(atPath: $0.path) },
                     "Leave links, regular files and lookalike directories intact")
    }
}

private func bitmap(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
}

enum ScreenshotRenderer {
    static func checkPixels(_ suite: TestSuite) {
        let canvas = bitmap(100, 100)
        let size = CGSize(width: 100, height: 100)
        let bytes = canvas.data!.assumingMemoryBound(to: UInt8.self)
        func pixel(_ x: Int, _ y: Int, _ channel: Int = 3) -> UInt8 { bytes[(100 * y + x) * 4 + channel] }
        let stripe = bitmap(80, 20)
        stripe.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        stripe.fill(CGRect(x: 30, y: 0, width: 20, height: 20))
        let logo = stripe.makeImage()!
        drawFill(.colors([]), in: canvas, size: size)
        var mark = ScreenshotSupport.WatermarkStyle(kind: .image, imagePath: "fixture", anchor: .center,
                                                     size: 1, opacity: 0.5, rotation: 90)
        func stamp(_ image: CGImage?) {
            drawWatermark(mark, image: image, in: canvas, imageSize: size, scale: 1, shadowsEnabled: false)
        }
        stamp(nil)
        suite.expect(pixel(50, 50) == 0, "Missing image and empty stops leave the canvas clear")
        let initial = canvas.ctm
        stamp(logo)
        suite.expect((126...129).contains(pixel(50, 50)) && pixel(10, 10) == 0 && canvas.ctm == initial,
                     "A centred mark composites opacity once and restores its transform")
        let previous = NSGraphicsContext.current
        mark = .init(kind: .text, text: "X", anchor: .center, size: 1, opacity: 1)
        canvas.clear(CGRect(origin: .zero, size: size))
        stamp(nil)
        suite.expect(NSGraphicsContext.current === previous && (40...60).contains { y in
            (40...60).contains { pixel($0, y) > 0 }
        }, "Text paints near the anchor and restores AppKit state")
        drawFill(.colors([(0, 1, 0)]), in: canvas, size: size)
        suite.expect(pixel(0, 0, 1) == 255 && pixel(99, 99, 1) == 255, "Solid covers both corners")
        drawFill(.colors([(1, 0, 0), (0, 0, 1)]), in: canvas, size: size)
        suite.expect(pixel(0, 0, 0) > 245 && pixel(99, 99, 2) > 245, "Gradient runs from top left to bottom right")
        let clip = canvas.boundingBoxOfClipPath
        drawFill(.image(logo), in: canvas, size: CGSize(width: 60, height: 60))
        suite.expect(pixel(6, 50, 0) > 245 && pixel(54, 50, 0) > 245 && pixel(90, 50, 0) < 180
                     && canvas.boundingBoxOfClipPath == clip, "Aspect fill centres, clips and restores state")
    }
}

enum ScreenshotCapturePolicy {}
enum Engine {
    struct Window {
        let windowID: CGWindowID = 7
        let frame = CGRect(x: 0, y: 0, width: 10.25, height: 0.1)
    }
    struct SCShareableContent {
        let windows = [Window()]
        static func excludingDesktopWindows(_ desktop: Bool, onScreenWindowsOnly: Bool) async throws -> Self {
            precondition(!desktop && onScreenWindowsOnly)
            return Self()
        }
    }
    struct SCContentFilter { let desktopIndependentWindow: Window }
    enum SCScreenshotManager {
        static var last: SCStreamConfiguration?
        static var image: CGImage?
        static func captureImage(contentFilter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
            last = configuration
            guard let image else { throw ScreenshotShareError.unavailable }
            return image
        }
    }
    static func checkWindow(_ suite: TestSuite) async {
        let missing = await captureIndependentWindow(8, scale: 2)
        suite.expect(missing == nil && SCScreenshotManager.last == nil, "Only capture the requested ID")
        SCScreenshotManager.image = bitmap(18, 1).makeImage()
        let partial = await captureIndependentWindow(7, scale: 2)
        let config = SCScreenshotManager.last
        suite.expect(partial?.width == 18 && config?.width == 21 && config?.height == 1
                     && config?.captureResolution == .best && config?.showsCursor == false
                     && config?.colorSpaceName == CGColorSpace.sRGB, "Round pixels, clamp to one and allow partial frames")
        let rejected = await captureIndependentWindow(7, scale: 2, requireFullFrame: true)
        suite.expect(rejected == nil && SCScreenshotManager.last?.ignoreGlobalClipSingleWindow == true,
                     "Reject a clipped full-frame request")
        SCScreenshotManager.image = bitmap(21, 1).makeImage()
        let accepted = await captureIndependentWindow(7, scale: 2, requireFullFrame: true)
        suite.expect(accepted != nil, "Accept a full frame within pixel tolerance")
        SCScreenshotManager.image = nil
        let failed = await captureIndependentWindow(7, scale: 2)
        suite.expect(failed == nil, "Capture errors return nil")
    }
}

@MainActor enum Events { static var log: [String] = [] }
@MainActor enum QuickToolHUD {
    static func show(icon: String, message: String) { Events.log.append(icon + "-" + message) }
}
@MainActor enum NSSound { static func beep() { Events.log.append("beep") } }
typealias ScreenshotShareDuration = Int

@MainActor final class ScreenshotShareService {
    static let shared = ScreenshotShareService()
    var status: Int?
    var session: ScreenshotShareService { self }
    var request: URLRequest?
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        self.request = request
        guard let status else { throw URLError(.timedOut) }
        if status == 0 {
            return (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func checkResponses(_ suite: TestSuite) async {
        for code in [204, 404, 200, 401, 500, 0, nil] {
            status = code
            do {
                try await deleteRemote(record)
                suite.expect(code == 204 || code == 404, "Only deletion and already missing count as success")
            } catch {
                suite.expect(code != 204 && code != 404 && error as? ScreenshotShareError == .unavailable,
                             "HTTP, protocol and transport failures remain retryable")
            }
        }
        suite.expect(request?.httpMethod == "DELETE" && request?.url?.absoluteString == "https://example.invalid/base/v1/screenshots/abc"
                     && request?.value(forHTTPHeaderField: "Authorization") == "Bearer test-only"
                     && request?.value(forHTTPHeaderField: "Accept") == "application/json", "Use the stored endpoint and token")
    }
    func createLink(pngData: Data, duration: Int) async throws -> ScreenshotShareRecord {
        Events.log.append("upload-\(pngData.first!)-\(duration)")
        if status != 201 { throw ScreenshotShareError.rejected }
        return record
    }
    var beforeReturn: (() -> Void)?
    func delete(_ item: ScreenshotShareRecord) async throws {
        defer { beforeReturn?() }
        Events.log.append("delete-\(item.id)")
        try await deleteRemote(item)
    }
}

enum ScreenshotSelectionController { typealias Capture = Int }
final class Uploader {
    enum DefaultsKey { static let screenshotDownscale = "downscale" }
    struct UserDefaults {
        static var standard = Self()
        var downscale = true
        func bool(forKey: String) -> Bool { downscale }
    }
    struct Strings { let shareFailedHUD = "failed" }
    let strings = Strings()
    static func flatten(_ capture: Int, downscaleTo1x: Bool) -> (image: Int, scale: Int)? {
        capture == 0 ? nil : (capture, downscaleTo1x ? 1 : 2)
    }
    enum ScreenshotRenderer {
        static func pngData(from image: Int, scale: Int) -> Data? {
            image == -1 ? nil : Data([UInt8(image * scale)])
        }
    }
    @MainActor static func checkShare(_ suite: TestSuite) async {
        let uploader = Uploader()
        let cases: [(Int, Int, [String], ScreenshotShareRecord?)] = [
            (0, 201, ["link-failed"], nil),
            (-1, 201, ["link-failed"], nil),
            (3, 500, ["upload-3-6", "link-failed", "beep"], nil),
            (3, 201, ["upload-3-6"], record)
        ]
        for (capture, status, expected, result) in cases {
            ScreenshotShareService.shared.status = status
            Events.log = []
            UserDefaults.standard.downscale = true
            let link = await withCheckedContinuation { continuation in
                uploader.shareDirect(capture, duration: 6) { continuation.resume(returning: $0) }
                UserDefaults.standard.downscale = false
            }
            suite.expect(Events.log == expected && link == result,
                         "Share completes once after feedback, using the preference at invocation")
        }
    }
}

final class ScreenshotQuickPreviewController {
    struct Strings { let linkDeletedHUD = "gone", deleteFailedHUD = "retry" }
    let strings = Strings()
    final class Model {
        var sharedRecord: ScreenshotShareRecord? = record
        var deletingShare = false
    }
    let model = Model()
    var closed = false
    var dismissWork: DispatchWorkItem? = DispatchWorkItem {}
    let baseDismissDuration = 2
    var autoDismissDuration = 8
    var scheduled: CheckedContinuation<Void, Never>?
    @MainActor func scheduleAutoDismiss() {
        Events.log.append("schedule")
        scheduled?.resume()
        scheduled = nil
    }
    @MainActor func resizePanel(showingLink: Bool) { Events.log.append("resize-\(showingLink)") }

    @MainActor static func checkDeletion(_ suite: TestSuite) async {
        for code in [500, 204] {
            Events.log = []
            ScreenshotShareService.shared.status = code
            let controller = ScreenshotQuickPreviewController()
            let timer = controller.dismissWork
            await withCheckedContinuation { continuation in
                controller.scheduled = continuation
                controller.deleteSharedLink()
                controller.deleteSharedLink()
                suite.expect(timer?.isCancelled == true && controller.dismissWork == nil && controller.model.deletingShare,
                             "Pause dismissal immediately and suppress re-entry")
            }
            let ok = code == 204
            let feedback = ok ? ["link-gone", "resize-false"] : ["link-retry", "beep"]
            suite.expect(Events.log == ["delete-abc"] + feedback + ["schedule"] && !controller.model.deletingShare
                         && controller.model.sharedRecord == (ok ? nil : record)
                         && controller.autoDismissDuration == (ok ? 2 : 8), "Restore the proper state and timer after deletion")
        }
        for code in [204, 500] {
            let service = ScreenshotShareService.shared
            service.status = code
            Events.log = []
            let controller = ScreenshotQuickPreviewController()
            // Close on the main actor just before the request returns.
            await withCheckedContinuation { continuation in
                service.beforeReturn = {
                    controller.closed = true
                    continuation.resume()
                }
                controller.deleteSharedLink()
            }
            service.beforeReturn = nil
            suite.expect(Events.log == ["delete-abc"] && controller.model.sharedRecord == record,
                         "A closed preview ignores deletion feedback and never rearms dismissal")
        }
    }
}

enum HUDBackdrop { static func plateOpacity(dark: Bool) -> Double { 0 } }
@MainActor struct Guide {
    enum Tool: String {
        case text, qr, color, scrolling
        var shortcutKey: String { rawValue }
    }
    struct Options {
        var selectedTool = Tool.color
        var showsCaptureMenu = true
        let availableTools: [Tool] = [.text, .qr]
    }
    struct Language {
        struct Strings { let ocrCaption = "ocr", qrScanCaption = "scan" }
        let s = Strings()
    }
    var options = Options()
    let l10n = Language()
    let subtitle = "guide"
    let offersScrollingCapture = true, offersRepeatLastRegion = true, scrollingCaptureEnabled = true
    var loupeEnabled = true
    static func check(_ suite: TestSuite) {
        var guide = Guide()
        suite.expect(guide.guideHints.map(\.key) == ["text qr"] && guide.guideHelp == "guide", "Colour only offers the palette")
        guide.options.selectedTool = .text
        guide.options.showsCaptureMenu = false
        suite.expect(guide.guideHints.map(\.key) == ["S on", "Z on", "C", "R"] && guide.guideHelp == "ocr",
                     "Scrolling suppresses Return and retains OCR help")
        guide.options.selectedTool = .qr
        suite.expect(guide.guideHelp == "scan", "QR has its own help")
        guide.options.selectedTool = .scrolling
        guide.loupeEnabled = false
        suite.expect(guide.guideHints.map(\.key) == ["↩", "S on", "Z", "R"], "Scrolling tool keeps Return, loupe off hides Copy")
        _ = guide.contextualGuide
    }
}

extension View { func screenshotSafeHelp(_ text: String) -> some View { self } }
@MainActor struct Preview {
    enum Action { case edit }
    struct Strings { let editButton = "Edit" }
    let image = bitmap(40, 40).makeImage()!
    let strings = Strings()
    let model = ScreenshotQuickPreviewController.Model()
    let showsDismissButton = true
    var embedded = false
    let thumbnailButtons = EmptyView(), thumbnailDismissButton = EmptyView()
    var actionBar: some View { Color.red.frame(height: 20) }
    func sharedLinkRow(_ item: ScreenshotShareRecord) -> some View { Color.blue.frame(height: 20) }
    func perform(_ action: Action) {}
    func hoverChanged(_ inside: Bool) {}
    func dragItem() -> NSItemProvider { NSItemProvider() }
    static func check(_ suite: TestSuite) {
        var view = Preview()
        func size() -> CGSize? { ImageRenderer(content: view.preview).nsImage?.size }
        suite.expect(size() == CGSize(width: 350, height: 268), "Floating link expands the panel")
        view.model.sharedRecord = nil
        suite.expect(size() == CGSize(width: 350, height: 210), "Unshared floating preview uses compact dimensions")
        view.embedded = true
        suite.expect(size()?.height == 158, "Embedded preview fits the thumbnail without footer")
    }
}
