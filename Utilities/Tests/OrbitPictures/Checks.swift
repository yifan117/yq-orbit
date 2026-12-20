// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

final class Editor {
    struct Mark: Equatable {
        let id = UUID()
        let tool: ScreenshotSupport.Tool
        var blurLevel = 1
        var blurStyle = ScreenshotSupport.BlurStyleID.pixelate
        var blurTextOnly = false
    }
    var annotations = [Mark(tool: .arrow), Mark(tool: .pixelate)]
    var selectedID: UUID?, editingTextID: UUID?
    var cropDraft: CGRect?, cropLoupePoint: CGPoint?
    var backdropStyle = ScreenshotSupport.BackdropStyle()
    var backdropImage: CGImage?
    let imageSize = CGSize(width: 20, height: 14)
    var blurLevel = 2
    var blurStyle = ScreenshotSupport.BlurStyleID.blur
    var blurTextOnly = true
    var available = false
    var steps: [String] = []
    var history: [[Mark]] = []
    func cancelCanvasExpansion() { steps.append("cancel") }
    func clearTextSelection() { steps.append("clear") }
    func ensureBlurSample(_ style: ScreenshotSupport.BlurStyleID, level: Int) -> Bool {
        steps.append(style == .blur && level == 2 ? "sample" : "unexpected")
        return available
    }
    func syncControls(to mark: Mark) {
        steps.append(selectedID == nil && mark == annotations.last ? "restore" : "unexpected")
        if selectedID == nil { applyBlurToSelection() }
    }
    func registerUndo() { history.append(annotations); steps.append("undo") }
    func ensureBlurSamplesForAnnotations() { steps.append("refresh") }
    // TOOL
    init() { tool = .expandCanvas }

    func check(_ suite: TestSuite) {
        selectedID = annotations[0].id
        editingTextID = selectedID
        tool = .crop
        suite.expect(steps == ["cancel", "clear"] && selectedID == nil && editingTextID == nil
                     && cropDraft == CGRect(origin: .zero, size: imageSize) && UserDefaults.standard.last == "crop",
                     "entering crop abandons expansion and starts with the full image")
        cropLoupePoint = .zero
        selectedID = annotations[0].id
        tool = .crop
        suite.expect(cropDraft == nil && cropLoupePoint == nil && selectedID != nil,
                     "repeating crop drops its draft without clearing the annotation")
        tool = .select
        suite.expect(selectedID != nil && steps == ["cancel", "clear", "clear"],
                     "returning to select preserves the selection")
        steps = []
        let before = annotations
        applyBlurToSelection()
        suite.expect(steps.isEmpty, "ordinary annotations ignore blur changes")
        selectedID = before[1].id
        applyBlurToSelection()
        suite.expect(steps == ["sample", "restore"] && selectedID == before[1].id && annotations == before && history.isEmpty,
                     "sample failure restores controls with the selection detached and no undo entry")
        steps = []
        available = true
        applyBlurToSelection()
        applyBlurToSelection()
        suite.expect(history == [before] && steps == ["sample", "undo", "refresh"] && annotations[0] == before[0]
                     && annotations[1].blurStyle == .blur && annotations[1].blurLevel == 2 && annotations[1].blurTextOnly,
                     "one real change takes one undo snapshot and refreshes the samples once")

        backdropStyle = .init(kind: .gradient, colors: [[-1, 0, 1.5], [0.2, 0.4, 0.6]])
        guard case let .colors(stops) = backdropFill else { return suite.expect(false, "missing gradient") }
        suite.expect(stops.count == 2 && stops[0] == (0, 0, 1) && stops[1] == (0.2, 0.4, 0.6),
                     "the renderer receives clamped stops in paint order")
        backdropStyle = .init(kind: .preset, presetID: "ocean")
        guard case let .colors(preset) = backdropFill else { return suite.expect(false, "missing preset") }
        suite.expect(preset.elementsEqual(ScreenshotSupport.BackdropID.ocean.stops, by: ==), "preset resolves by id")
        for style in [ScreenshotSupport.BackdropStyle(kind: .solid, colors: [[1]]),
                      .init(kind: .preset, presetID: "unknown"), .init(kind: .image, imagePath: "fixture")] {
            backdropStyle = style
            guard case .none = backdropFill else {
                return suite.expect(false, "invalid or unavailable backdrop paints nothing")
            }
        }
        backdropImage = strip(height: 1)
        guard case let .image(image) = backdropFill else { return suite.expect(false, "missing image") }
        suite.expect(image === backdropImage, "the cached image is reused")
    }
}

extension Preview {
    @MainActor static func check(_ suite: TestSuite) async {
        let preview = Preview()
        let timer = preview.dismissWork!
        preview.perform(.save)
        suite.expect(!timer.isCancelled && preview.retries == 0, "disabled actions leave the timer alone")
        preview.perform(.copy)
        suite.expect(timer.isCancelled && preview.dismissWork == nil && !preview.closed && preview.retries == 1,
                     "failed actions restart dismissal")
        preview.action = { _ in [.copy] }
        preview.perform(.saveAndCopy)
        suite.expect(preview.closed, "partial success is sufficient to close")
        let sharing = Preview()
        sharing.performSystemShare()
        suite.expect(NSSound.beeps == 1 && sharing.retries == 1, "missing share file beeps and recovers")
        sharing.url = FileManager.default.temporaryDirectory.appendingPathComponent("fixture.png")
        sharing.shareAnchor.shown = false
        sharing.performSystemShare()
        suite.expect(sharing.retries == 2 && !sharing.systemSharing, "missing anchor releases the share hold")
        sharing.shareAnchor.shown = true
        sharing.performSystemShare()
        sharing.url = nil
        sharing.performSystemShare()
        suite.expect(NSSound.beeps == 1 && sharing.systemSharing, "a second share cannot interrupt the sheet")
        sharing.shareAnchor.completion?(false)
        suite.expect(sharing.retries == 3 && !sharing.closed && !sharing.systemSharing, "cancellation restores dismissal")
        sharing.url = FileManager.default.temporaryDirectory
        sharing.performSystemShare()
        sharing.shareAnchor.completion?(true)
        suite.expect(sharing.closed && !sharing.systemSharing && sharing.retries == 3, "choosing a target closes once")

        var editor: Preview? = Preview()
        var edits = 0
        editor?.action = { action in if action == .edit { edits += 1 }; return [] }
        editor?.perform(.edit)
        suite.expect(editor?.closed == true && edits == 0, "editing first releases the panel")
        editor = nil
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        suite.expect(edits == 1, "the handler survives preview teardown for the next main queue turn")
    }
}

enum Scroll {
    static func check(_ suite: TestSuite) async {
        let body = strip(height: 3), footer = strip(height: 2)
        let region = RecorderSupport.Region()
        func finish(_ outcome: CompletedResult) -> Result {
            completed(slices: [body], footerSlice: footer, region: region, result: outcome)
        }
        guard case .success(let full) = finish(.success), case .partial(let partial) = finish(.partial),
              case .limited(let limited) = finish(.limited),
              case .failed = completed(slices: [], footerSlice: nil, region: region, result: .success)
        else { return suite.expect(false, "completion preserves each outcome and rejects empty images") }
        suite.expect([full, partial, limited].allSatisfy {
            $0.image.height == 5 && $0.scale == region.scale && $0.anchorRect == region.anchorRect
        }, "all completion paths append one footer and preserve display geometry")
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            if case .cancelled = finish(.partial) { return true }
            return false
        }.value
        suite.expect(cancelled, "cancellation suppresses a usable partial image")
    }
}

@main enum Checks {
    static func capture(_ suite: TestSuite) async {
        var content: SCShareableContent?
        // CAPTURE
        let frame = CGRect(x: -10, y: 4, width: 3.25, height: 0.1)
        let failed = await independentCapture(7, frame: frame, scale: 2)
        let missing = await independentCapture(1, frame: frame, scale: 2)
        let rejected = await independentCapture(3, frame: frame, scale: 2)
        let image = await independentCapture(7, frame: frame, scale: 2)
        suite.expect(failed == nil && missing == nil && rejected == nil && image != nil &&
                     SCShareableContent.calls == 2 && SCScreenshotManager.requests.count == 2,
                     "only successful discovery is cached and missing windows skip capture")
        guard let stream = SCScreenshotManager.requests.last else { return suite.expect(false, "missing request") }
        suite.expect(stream.width == 7 && stream.height == 1 && stream.captureResolution == .best &&
                     stream.ignoreGlobalClipSingleWindow && !stream.showsCursor && stream.colorSpaceName == CGColorSpace.sRGB,
                     "independent layers request whole, cursor-free sRGB pixels rounded to at least one")
    }

    static func countdown(_ suite: TestSuite) {
        let service = ScreenCaptureService()
        var results: [Int] = []
        service.performAfterDelay(2, tools: [.screenshot]) {
            suite.expect(service.countdown == nil && service.countdownTools == nil && QuickToolHUD.ends == 1,
                         "the HUD and tools are released before re-entry")
            results.append(1)
            service.performAfterDelay(1) { results.append(2) }
        }
        let stale = QuickToolHUD.cancel
        Clock.main.advance()
        Clock.main.advance()
        stale?()
        Clock.main.advance()
        suite.expect(results == [1, 2] && QuickToolHUD.ticks == [2, 1, 1], "stale HUD clicks spare the new countdown")
        service.performAfterDelay(1) { results.append(3) }
        QuickToolHUD.cancel?()
        Clock.main.advance()
        suite.expect(results == [1, 2] && QuickToolHUD.ends == 3, "a cancelled tick cannot perform capture")
    }

    static func pointer(_ suite: TestSuite) {
        let view = Overlay()
        view.refreshPointerState()
        suite.expect(view.calls.isEmpty, "a detached overlay ignores pointer movement")
        view.panel = .init()
        view.refreshPointerState(mouseLocation: CGPoint(x: -100, y: 130))
        suite.expect(view.hoveredWindow != nil && view.hoverPoint == .zero && view.calls == ["visibility", "cursor", "draw"],
                     "explicit warp takes priority and flips to local top left")
        view.calls = []
        view.refreshPointerState(mouseLocation: CGPoint(x: 0, y: 80))
        suite.expect(view.hoveredWindow == nil && !view.pointerIsInside && view.calls == ["visibility", "draw"],
                     "exiting through the right edge clears hover without touching the cursor")
        view.refreshPointerState()
        suite.expect(view.hoverPoint == CGPoint(x: 40, y: 40), "controller location precedes the event")
        view.controller = nil
        view.refreshPointerState()
        suite.expect(view.hoverPoint == CGPoint(x: 10, y: 60), "event fallback uses the same coordinate conversion")
    }

    @MainActor static func main() async {
        let suite = TestSuite()
        OrbitPicturesRegressionTests.run(suite)
        countdown(suite)
        pointer(suite)
        Editor().check(suite)
        await Preview.check(suite)
        await capture(suite)
        await Scroll.check(suite)
        suite.finish()
    }
}
