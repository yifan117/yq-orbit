// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Reworked capture editing, history and export handling.

import AppKit
import Carbon.HIToolbox
import SwiftUI
import Vision

/// Everything the annotation editor can do to one capture: the mutable
/// document (image, annotations, undo history) and the export paths. The
/// SwiftUI editor view observes this model; geometry is in image pixels.
final class ScreenshotEditorModel: ObservableObject, BackdropEditing {
    @Published private(set) var baseImage: CGImage
    @Published var annotations: [ScreenshotSupport.Annotation] = []
    /// How dark a spotlight turns everything outside its regions,
    /// remembered between captures like the blur strength.
    @Published var spotlightDimStrength: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(spotlightDimStrength),
                                      forKey: DefaultsKey.screenshotSpotlightDim)
            refreshDirtyState()
        }
    }
    @Published var expansionFill = ScreenshotCanvasSupport.Fill.white
    @Published private(set) var expansionDraft: CGRect?
    @Published private(set) var expansionRejected = false
    private var expansionHandle: ScreenshotSupport.Handle?
    private var expansionStartPoint: CGPoint?

    @Published var selectedID: UUID?
    @Published var editingTextID: UUID? {
        didSet {
            guard editingTextID != oldValue else { return }
            editingText = editingTextID.flatMap { id in
                annotations.first { $0.id == id }?.text
            } ?? ""
        }
    }
    @Published var editingText = ""
    @Published var tool: ScreenshotSupport.Tool {
        didSet {
            UserDefaults.standard.set(tool.rawValue, forKey: DefaultsKey.screenshotLastTool)
            if oldValue == .expandCanvas && oldValue != tool { cancelCanvasExpansion() }
            if tool != .select {
                clearTextSelection()
                if oldValue != tool {
                    selectedID = nil
                    editingTextID = nil
                }
            }

            // Re-selecting Crop discards its draft, just like leaving it.
            switch (oldValue, tool) {
            case (.crop, _):
                cropDraft = nil
                cropLoupePoint = nil
            case (_, .crop):
                selectedID = nil
                cropDraft = CGRect(origin: .zero, size: imageSize)
            default:
                break
            }
        }
    }
    /// Words recognized in the capture and selectable with the select tool.
    @Published private(set) var textWords: [ScreenshotSupport.RecognizedWord] = []
    /// The recognized words joined into the runs text only blur areas cover,
    /// or nil until recognition has read all of the current capture.
    @Published private(set) var textRuns: [CGRect]?
    /// Runs a crop carried over to the capture it made. Recognition misses a
    /// line the crop cut through, so the cropped capture's runs keep these
    /// once it is read, and after an undo or redo back to it.
    private var carriedRuns: [ObjectIdentifier: [CGRect]] = [:]
    @Published private(set) var selectedWordIndexes: [Int] = []
    private var textSelectionAnchor: CGPoint?
    /// A QR code found in the capture, offered as a copy or open action.
    @Published private(set) var qrReading: BarcodeDetector.Reading?
    @Published var color: ScreenshotSupport.ColorID {
        didSet {
            UserDefaults.standard.set(color.rawValue, forKey: DefaultsKey.screenshotLastColor)
            applyStyleToSelection()
        }
    }
    @Published var stroke: ScreenshotSupport.StrokeID {
        didSet {
            UserDefaults.standard.set(stroke.rawValue, forKey: DefaultsKey.screenshotLastStroke)
            applyStyleToSelection()
        }
    }
    @Published var textSize: Int {
        didSet {
            UserDefaults.standard.set(textSize, forKey: DefaultsKey.screenshotLastTextSize)
            applyStyleToSelection()
        }
    }
    @Published var blurLevel: Int {
        didSet {
            UserDefaults.standard.set(blurLevel, forKey: DefaultsKey.screenshotLastBlurLevel)
            applyBlurToSelection()
        }
    }
    @Published var blurStyle: ScreenshotSupport.BlurStyleID {
        didSet {
            UserDefaults.standard.set(blurStyle.rawValue, forKey: DefaultsKey.screenshotLastBlurStyle)
            applyBlurToSelection()
        }
    }
    @Published var blurTextOnly: Bool {
        didSet {
            UserDefaults.standard.set(blurTextOnly, forKey: DefaultsKey.screenshotLastBlurTextOnly)
            applyBlurToSelection()
        }
    }
    @Published var arrowStyle: ScreenshotSupport.ArrowStyleID {
        didSet {
            UserDefaults.standard.set(arrowStyle.rawValue,
                                      forKey: DefaultsKey.screenshotLastArrowStyle)
            applyStyleToSelection()
        }
    }
    @Published var sticker: ScreenshotSupport.StickerID {
        didSet {
            UserDefaults.standard.set(sticker.rawValue,
                                      forKey: DefaultsKey.screenshotLastSticker)
            applyStickerToSelection()
        }
    }
    @Published var annotationShadowsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(annotationShadowsEnabled,
                                      forKey: DefaultsKey.screenshotAnnotationShadows)
            refreshDirtyState()
        }
    }
    /// The full backdrop configuration (kind, colors or image, margin and
    /// corner sliders), persisted as JSON and applied live on the canvas.
    @Published var backdropStyle: ScreenshotSupport.BackdropStyle {
        didSet {
            UserDefaults.standard.set(backdropStyle.encoded(),
                                      forKey: DefaultsKey.screenshotBackdropStyle)
            reloadBackdropImageIfNeeded()
            refreshDirtyState()
        }
    }
    /// Custom backdrops the user chose to keep.
    @Published private(set) var backdropPresets: [ScreenshotSupport.BackdropStyle] {
        didSet {
            UserDefaults.standard.set(
                ScreenshotSupport.encodedBackdropPresets(backdropPresets),
                forKey: DefaultsKey.screenshotBackdropPresets)
        }
    }
    /// Loaded image for an image-kind backdrop; nil when missing on disk,
    /// which quietly renders as no backdrop.
    @Published private(set) var backdropImage: CGImage?
    /// A mark of your own over the capture, persisted as JSON like the
    /// backdrop and applied live on the canvas.
    @Published var watermarkStyle: ScreenshotSupport.WatermarkStyle {
        didSet {
            UserDefaults.standard.set(watermarkStyle.encoded(),
                                      forKey: DefaultsKey.screenshotWatermarkStyle)
            reloadWatermarkImageIfNeeded()
            refreshDirtyState()
        }
    }
    /// Loaded picture for an image-kind watermark; nil when missing on disk,
    /// which quietly draws nothing.
    @Published private(set) var watermarkImage: CGImage?
    /// Watermarks the user chose to keep.
    @Published private(set) var watermarkPresets: [ScreenshotSupport.WatermarkStyle] {
        didSet {
            UserDefaults.standard.set(
                ScreenshotSupport.encodedWatermarkPresets(watermarkPresets),
                forKey: DefaultsKey.screenshotWatermarkPresets)
        }
    }
    @Published var cropDraft: CGRect?
    /// Exact image pixel under a crop resize grip. Nil while moving the
    /// whole crop so the loupe appears only when it adds precision.
    @Published private(set) var cropLoupePoint: CGPoint?
    /// Continuous zoom (view points per image pixel); nil fits the window.
    @Published var zoomOverride: CGFloat?
    /// What the view actually laid out last, so pinch and scroll zoom start
    /// from the visible scale even in fit mode. Plain var on purpose: the
    /// view writes it during layout.
    var currentDisplayZoom: CGFloat = 0.5
    // The toolbar commits the active caption before stepping through history.
    var canUndo: Bool {
        !undoStack.isEmpty || hasPendingTextChanges
    }

    var canRedo: Bool {
        !redoStack.isEmpty && !hasPendingTextChanges
    }
    /// True while there is work that never left the app: closing then asks.
    @Published private(set) var isDirty = false

    let scale: CGFloat
    /// Sampled mosaics of the base image, one per blur level in use.
    private(set) var pixelated: [Int: CGImage] = [:]
    /// Small soft blurs of the base image, one per blur level in use.
    private(set) var softBlurred: [Int: CGImage] = [:]
    private let eraseCache = ScreenshotRenderer.EraseCache()
    private let imageLayerCache = ScreenshotRenderer.ImageLayerCache()

    /// What blur areas paint from, shared by the canvas and the exporter.
    var blurSources: ScreenshotRenderer.BlurSources {
        ScreenshotRenderer.BlurSources(mosaics: pixelated,
                                       softBlurs: softBlurred,
                                       image: baseImage,
                                       eraseCache: eraseCache,
                                       textRuns: textRuns,
                                       imageLayerCache: imageLayerCache)
    }

    private var undoStack: [(image: CGImage, annotations: [ScreenshotSupport.Annotation])] = []
    private var redoStack: [(image: CGImage, annotations: [ScreenshotSupport.Annotation])] = []
    private static let undoLimit = 60
    /// Undo also stops by memory, so a few full captures on a 5K or 6K
    /// display cannot pile up into gigabytes of history.
    private static let undoByteBudget = 256 << 20
    /// A mark costs far less than a frame, but a long session adds up and
    /// should not be free. An estimate, not a measurement.
    private static let undoAnnotationBytes = 512
    private weak var cleanImage: CGImage?
    private var cleanAnnotations: [ScreenshotSupport.SavedAnnotation] = []
    private var cleanBackdropStyle = ScreenshotSupport.BackdropStyle()
    private var cleanWatermarkStyle = ScreenshotSupport.WatermarkStyle()
    private var cleanAnnotationShadowsEnabled = false
    private var cleanSpotlightDimStrength: CGFloat = 0.5

    // Gesture state, in image pixels.
    private var dragStart: CGPoint = .zero
    /// The shape a drag is drawing, until it lands.
    @Published private(set) var draftID: UUID?
    private var moveOrigin: CGRect = .zero
    private var movePoints: [CGPoint] = []
    private var activeHandle: ScreenshotSupport.Handle?
    private var cropResizeOrigin: CGRect?
    private var cropMoveOrigin: CGRect?
    private var cropSelectionOrigin: CGRect?
    private var dragRegistered = false
    private var editingSelectedAnnotation = false
    private var newTextID: UUID?
    /// System uptime of the last press, drag or release in the editor window.
    /// Nothing on screen reads it, so it is not published.
    private(set) var lastPointerActivityUptime: TimeInterval = -.infinity

    func notePointerActivity() {
        lastPointerActivityUptime = ProcessInfo.processInfo.systemUptime
    }

    var imageSize: CGSize {
        CGSize(width: baseImage.width, height: baseImage.height)
    }

    /// Natural on-screen size in points (pixels over capture scale).
    var pointSize: CGSize {
        CGSize(width: CGFloat(baseImage.width) / scale, height: CGFloat(baseImage.height) / scale)
    }

    init(image: CGImage, scale: CGFloat) {
        baseImage = image
        self.scale = scale
        let defaults = UserDefaults.standard
        tool = ScreenshotSupport.Tool.startingTool(
            remembered: defaults.string(forKey: DefaultsKey.screenshotLastTool))
        color = ScreenshotSupport.ColorID.sanitized(
            defaults.string(forKey: DefaultsKey.screenshotLastColor))
        stroke = ScreenshotSupport.StrokeID.sanitized(
            defaults.string(forKey: DefaultsKey.screenshotLastStroke))
        textSize = ScreenshotSupport.sanitizedTextSize(
            defaults.integer(forKey: DefaultsKey.screenshotLastTextSize))
        blurLevel = ScreenshotSupport.BlurStrength.startingLevel(
            remembered: defaults.integer(forKey: DefaultsKey.screenshotLastBlurLevel))
        blurStyle = ScreenshotSupport.BlurStyleID.sanitized(
            defaults.string(forKey: DefaultsKey.screenshotLastBlurStyle))
        blurTextOnly = defaults.bool(forKey: DefaultsKey.screenshotLastBlurTextOnly)
        spotlightDimStrength = ScreenshotSupport.sanitizedSpotlightDim(
            CGFloat(defaults.double(forKey: DefaultsKey.screenshotSpotlightDim)))
        arrowStyle = ScreenshotSupport.ArrowStyleID.sanitized(
            defaults.string(forKey: DefaultsKey.screenshotLastArrowStyle))
        sticker = ScreenshotSupport.StickerID.sanitized(
            defaults.string(forKey: DefaultsKey.screenshotLastSticker))
        annotationShadowsEnabled = defaults.bool(
            forKey: DefaultsKey.screenshotAnnotationShadows)
        let rawStyle = defaults.string(forKey: DefaultsKey.screenshotBackdropStyle) ?? ""
        backdropStyle = ScreenshotSupport.BackdropStyle.decoded(rawStyle)
        backdropPresets = ScreenshotSupport.decodedBackdropPresets(
            defaults.string(forKey: DefaultsKey.screenshotBackdropPresets))
        watermarkStyle = ScreenshotSupport.WatermarkStyle.decoded(
            defaults.string(forKey: DefaultsKey.screenshotWatermarkStyle))
        watermarkPresets = ScreenshotSupport.decodedWatermarkPresets(
            defaults.string(forKey: DefaultsKey.screenshotWatermarkPresets))
        pixelated = [:]
        reloadBackdropImageIfNeeded()
        reloadWatermarkImageIfNeeded()
        recordCleanState()
    }

    /// Backdrop margin in image pixels for the current settings; zero while
    /// the backdrop is off. The live canvas and the exporter share this.
    var backdropPaddingPixels: CGFloat {
        showsBackdrop
            ? ScreenshotSupport.backdropPadding(for: imageSize,
                                                factor: CGFloat(backdropStyle.padding))
            : 0
    }

    /// Corner rounding of the capture card in image pixels.
    var cardCornerPixels: CGFloat {
        ScreenshotSupport.cardCornerRadius(for: imageSize,
                                           factor: CGFloat(backdropStyle.cornerRadius))
    }

    /// The card's outline, which its shadow follows: a window's own rounded
    /// corners when they are rounder than the user's, as the exporter draws.
    var cardOutlineCornerPixels: CGFloat {
        max(cardCornerPixels, baseImageCornerPixels)
    }

    /// Read once per picture: a crop or a canvas change makes a new one.
    private var measuredBaseImageCorner: (image: CGImage, radius: CGFloat)?

    private var baseImageCornerPixels: CGFloat {
        if let measured = measuredBaseImageCorner, measured.image === baseImage { return measured.radius }
        let radius = ScreenshotSupport.transparentCornerRadius(of: baseImage)
        measuredBaseImageCorner = (baseImage, radius)
        return radius
    }

    /// True when something actually paints behind the capture (an image
    /// backdrop whose file vanished counts as nothing).
    var showsBackdrop: Bool {
        if case .none = backdropFill { return false }
        return true
    }

    /// The style resolved into what the renderer paints, shared by the live
    /// canvas and the exporter.
    var backdropFill: ScreenshotRenderer.BackdropFill {
        let style = backdropStyle.sanitized()
        let stops: [(red: Double, green: Double, blue: Double)]
        switch style.kind {
        case .none:
            return .none
        case .image:
            return backdropImage.map(ScreenshotRenderer.BackdropFill.image) ?? .none
        case .preset:
            stops = style.presetID.flatMap(ScreenshotSupport.BackdropID.init(rawValue:))?.stops ?? []
        case .solid, .gradient:
            // Sanitization guarantees three finite components per stop.
            stops = style.colors?.map { ($0[0], $0[1], $0[2]) } ?? []
        }
        return stops.isEmpty ? .none : .colors(stops)
    }

    private func reloadBackdropImageIfNeeded() {
        guard backdropStyle.kind == .image, let path = backdropStyle.imagePath else {
            backdropImage = nil
            return
        }
        if backdropImage != nil, loadedBackdropPath == path { return }
        loadedBackdropPath = path
        backdropImage = Self.loadImageFile(path)
    }

    private var loadedBackdropPath: String?

    /// True when a mark actually draws: text with something typed, or a
    /// picture that loaded.
    var showsWatermark: Bool {
        switch watermarkStyle.sanitized().kind {
        case .none: return false
        case .text: return true
        case .image: return watermarkImage != nil
        }
    }

    private func reloadWatermarkImageIfNeeded() {
        guard watermarkStyle.kind == .image, let path = watermarkStyle.imagePath else {
            watermarkImage = nil
            return
        }
        if watermarkImage != nil, loadedWatermarkPath == path { return }
        loadedWatermarkPath = path
        watermarkImage = Self.loadImageFile(path)
    }

    private var loadedWatermarkPath: String?

    /// Loads and caps a backdrop or watermark picture; wallpapers can be 6K
    /// and neither needs more than the export canvas.
    private static func loadImageFile(_ path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: - Backdrop presets

    /// Keeps the current custom backdrop (colors or image) in the presets
    /// row; duplicates are ignored.
    func saveCurrentBackdropAsPreset() {
        func appearance(_ source: ScreenshotSupport.BackdropStyle) -> ScreenshotSupport.BackdropStyle {
            var preset = source
            preset.padding = 0.5
            preset.cornerRadius = 0.1
            preset.blur = 0
            return preset
        }
        let preset = appearance(backdropStyle.sanitized())
        switch preset.kind {
        case .none, .preset: return
        case .image, .solid, .gradient:
            guard !backdropPresets.contains(where: { appearance($0) == preset }) else { return }
            backdropPresets = Array(backdropPresets.suffix(ScreenshotSupport.backdropPresetLimit - 1)) + [preset]
        }
    }

    func removeBackdropPreset(at index: Int) {
        guard backdropPresets.indices.contains(index) else { return }
        backdropPresets.remove(at: index)
    }

    // MARK: - Watermark presets

    /// Keeps the current mark, placement and all, in the presets row;
    /// duplicates are ignored.
    func saveCurrentWatermarkAsPreset() {
        let style = watermarkStyle.sanitized()
        guard style.kind != .none, !watermarkPresets.contains(style) else { return }
        watermarkPresets = Array((watermarkPresets + [style])
            .suffix(ScreenshotSupport.backdropPresetLimit))
    }

    func removeWatermarkPreset(at index: Int) {
        guard watermarkPresets.indices.contains(index) else { return }
        watermarkPresets.remove(at: index)
    }

    // MARK: - Selectable text on the canvas

    var selectedText: String {
        ScreenshotSupport.joinedWords(textWords, selected: selectedWordIndexes)
    }

    func clearTextSelection() {
        textSelectionAnchor = nil
        if !selectedWordIndexes.isEmpty { selectedWordIndexes = [] }
    }

    func wordIndex(at point: CGPoint) -> Int? {
        textWords.firstIndex { $0.rect.insetBy(dx: -2 * scale, dy: -2 * scale).contains(point) }
    }

    /// Word-level recognition of the base capture, off the main thread; the
    /// boxes land in image pixels with their line index.
    func recognizeText() {
        let image = baseImage
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let tiles = ScreenshotSupport.recognitionTiles(width: image.width, height: image.height)
            var reads: [[ScreenshotSupport.BandWord]?] = []
            var nextLine = 0
            for tile in tiles {
                guard self?.baseImage === image else { return }
                guard let band = image.cropping(to: tile.rect) else { break }
                do {
                    let observations = try Self.readLines(in: band)
                    var words = [ScreenshotSupport.BandWord]()
                    for observation in observations {
                        Self.appendWords(from: observation, line: nextLine, band: tile.rect,
                                         width: CGFloat(image.width), to: &words)
                        nextLine += 1
                    }
                    reads.append(words)
                } catch {
                    // Missing bands must keep text-only redactions fully opaque.
                    reads.append(nil)
                }
            }
            let merged = ScreenshotSupport.mergedRecognition(reads, tiles: tiles)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.baseImage === image else { return }
                self.textWords = merged.words
                self.textRuns = merged.runs.map { $0 + (self.carriedRuns[ObjectIdentifier(image)] ?? []) }
            }
        }
    }

    private static func readLines(in image: CGImage) throws -> [VNRecognizedTextObservation] {
        let recognition = VNRecognizeTextRequest()
        recognition.automaticallyDetectsLanguage = true
        recognition.usesLanguageCorrection = true
        recognition.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([recognition])
        return recognition.results ?? []
    }

    private static func appendWords(from observation: VNRecognizedTextObservation, line: Int,
                                    band: CGRect, width: CGFloat, to words: inout [ScreenshotSupport.BandWord]) {
        func pixels(_ box: CGRect) -> CGRect {
            let origin = CGPoint(x: width * box.minX, y: band.minY + band.height * (1 - box.maxY))
            return CGRect(origin: origin, size: CGSize(width: width * box.width, height: band.height * box.height))
        }
        let extent = pixels(observation.boundingBox)
        guard let best = observation.topCandidates(1).first else {
            words.append(.init(text: "", rect: nil, lineBox: extent, line: line))
            return
        }
        // Substrings already carry the original String indices, including
        // repeated words and composed characters. No second search is needed.
        let text = best.string
        for token in text.split(separator: " ") {
            let box = try? best.boundingBox(for: token.startIndex..<token.endIndex)
            words.append(.init(text: String(token), rect: box.map { pixels($0.boundingBox) },
                               lineBox: extent, line: line))
        }
    }

    /// Scans the capture for a QR code off the main thread; the result drives
    /// the copy or open action in the toolbar. Re-run whenever the base image
    /// changes (crop, undo) so a cropped out code stops being offered.
    func recognizeQRCodes() {
        let image = baseImage
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let current = self, image === current.baseImage else { return }
            let reading = BarcodeDetector.read(image)
            DispatchQueue.main.async { [weak self] in
                guard let self, image === self.baseImage else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    self.qrReading = reading
                }
            }
        }
    }

    // MARK: - Zoom

    static let zoomRange: ClosedRange<CGFloat> = 0.05...3

    /// Multiplies the current zoom (pinch, ⌃ scroll, ⌘ plus and minus).
    func adjustZoom(by factor: CGFloat) {
        setZoom((zoomOverride ?? currentDisplayZoom) * factor)
    }

    /// Absolute zoom for pinch gestures anchored at the gesture's start.
    func setZoom(_ zoom: CGFloat) {
        zoomOverride = min(max(zoom, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    func pasteImage(_ image: CGImage) -> Bool {
        guard ScreenshotCanvasSupport.validSize(CGSize(width: image.width, height: image.height))
        else { return false }
        let annotation = ScreenshotSupport.Annotation(
            tool: .image,
            rect: ScreenshotCanvasSupport.fittedImageRect(image, canvas: imageSize),
            imageAsset: ScreenshotSupport.ImageAsset(image: image))
        registerUndo()
        clearTextSelection()
        tool = .select
        annotations.append(annotation)
        selectedID = annotation.id
        return true
    }

    func commitCanvasExpansion(to rect: CGRect) -> Bool {
        let original = CGRect(origin: .zero, size: imageSize)
        guard rect != original,
              let expanded = ScreenshotCanvasSupport.expandedImage(baseImage, to: rect, fill: expansionFill)
        else { return false }

        let dx = -rect.minX, dy = -rect.minY
        var layers = [ScreenshotSupport.Annotation]()
        layers.reserveCapacity(annotations.count)
        for var layer in annotations {
            switch layer.tool {
            case .spotlight:
                // A margin must never become illuminated by an overshooting region.
                layer.rect = original.intersection(layer.rect.standardized)
                if layer.rect.isEmpty { continue }
            case .pixelate, .counter:
                if layer.renderReferenceSize == nil { layer.renderReferenceSize = original.size }
            default: break
            }
            layer.rect = layer.rect.offsetBy(dx: dx, dy: dy)
            for i in layer.points.indices {
                layer.points[i].x += dx
                layer.points[i].y += dy
            }
            layers.append(layer)
        }
        registerUndo()
        annotations = layers
        baseImage = expanded
        carriedRuns[ObjectIdentifier(expanded)] = textRuns?.map { $0.offsetBy(dx: dx, dy: dy) }
        pixelated = [:]
        softBlurred = [:]
        textRuns = nil
        textWords = []
        clearTextSelection()
        selectedID = nil
        editingTextID = nil
        cropDraft = nil
        pruneCarriedRuns()
        ensureBlurSamplesForAnnotations()
        recognizeText()
        recognizeQRCodes()
        return true
    }

    // MARK: - Undo

    private func registerUndo(excluding draftID: UUID? = nil) {
        let previous = draftID.map { id in annotations.filter { $0.id != id } } ?? annotations
        undoStack.append((baseImage, previous))
        redoStack.removeAll()
        trimHistory(afterUndo: false)
        isDirty = true
    }

    /// Both directions share one budget. Drop the most distant step first,
    /// preserving the immediate reverse operation even for an oversized image.
    private func trimHistory(afterUndo: Bool) {
        // Build the retained suffixes from the present outwards. At equal
        // distance, visit the step that reverses the latest action first.
        // Once a step fails to fit, more distant ones cannot displace it.
        var seen = Set<ObjectIdentifier>()
        var remaining = Self.undoByteBudget
        func charge(_ image: CGImage) {
            if seen.insert(ObjectIdentifier(image)).inserted {
                remaining -= image.bytesPerRow * image.height
            }
        }
        var keptUndo = 0, keptRedo = 0
        let depth = max(undoStack.count, redoStack.count)
        scan: for distance in 0..<depth {
            for undo in [!afterUndo, afterUndo] {
                let stack = undo ? undoStack : redoStack
                guard distance < stack.count else { continue }
                let retained = keptUndo + keptRedo
                if retained >= Self.undoLimit { break scan }
                let state = stack[stack.count - 1 - distance]
                charge(state.image)
                remaining -= Self.undoAnnotationBytes * state.annotations.count
                for mark in state.annotations {
                    if let asset = mark.imageAsset { charge(asset.image) }
                }
                if retained > 0 && remaining < 0 { break scan }
                if undo { keptUndo += 1 } else { keptRedo += 1 }
            }
        }
        if keptUndo < undoStack.count { undoStack.removeFirst(undoStack.count - keptUndo) }
        if keptRedo < redoStack.count { redoStack.removeFirst(redoStack.count - keptRedo) }
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append((baseImage, annotations))
        trimHistory(afterUndo: true)
        restore(last)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((baseImage, annotations))
        trimHistory(afterUndo: false)
        restore(next)
    }

    /// Keeps carried runs only for captures the editor can still show.
    private func pruneCarriedRuns() {
        var reachable: Set<ObjectIdentifier> = [ObjectIdentifier(baseImage)]
        for stack in [undoStack, redoStack] {
            for entry in stack { reachable.insert(ObjectIdentifier(entry.image)) }
        }
        for key in carriedRuns.keys where !reachable.contains(key) { carriedRuns[key] = nil }
    }

    private func restore(_ state: (image: CGImage, annotations: [ScreenshotSupport.Annotation])) {
        cancelCanvasExpansion()
        if state.image !== baseImage {
            baseImage = state.image
            pixelated = [:]
            softBlurred = [:]
            // The runs belong to the other image. Text only areas cover all
            // of themselves until this one is read.
            textRuns = nil
            clearTextSelection()
            recognizeText()
            recognizeQRCodes()
        }
        annotations = state.annotations
        ensureBlurSamplesForAnnotations()
        selectedID = nil
        editingTextID = nil
        newTextID = nil
        cropDraft = nil
        refreshDirtyState()
    }

    func markExported() {
        recordCleanState()
    }

    private func recordCleanState() {
        cleanImage = baseImage
        cleanAnnotations = annotations.map(ScreenshotSupport.SavedAnnotation.init)
        cleanBackdropStyle = backdropStyle.sanitized()
        cleanWatermarkStyle = watermarkStyle.sanitized()
        cleanAnnotationShadowsEnabled = annotationShadowsEnabled
        cleanSpotlightDimStrength = spotlightDimStrength
        isDirty = false
    }

    private func refreshDirtyState() {
        let matchesExport = baseImage === cleanImage
            && annotations.count == cleanAnnotations.count
            && annotationShadowsEnabled == cleanAnnotationShadowsEnabled
            && backdropStyle.sanitized() == cleanBackdropStyle
            && watermarkStyle.sanitized() == cleanWatermarkStyle
            && annotations.elementsEqual(cleanAnnotations) { ScreenshotSupport.SavedAnnotation($0) == $1 }
        isDirty = !matchesExport || (cleanSpotlightDimStrength != spotlightDimStrength
            && annotations.contains { $0.tool == .spotlight })
    }

    // MARK: - Selection styling

    /// Applies color, thickness, text size, or arrow style changes to the
    /// selected annotation.
    private func applyStyleToSelection() {
        guard let id = selectedID, let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        let mark = annotations[index]
        guard mark.tool != .image else { return }
        let usesStroke = ScreenshotSupport.selectionStyle(for: mark).stroke != nil
        let strokeChanged = usesStroke && annotations[index].stroke != stroke
        let changedDetail: Bool
        switch mark.tool {
        case .text: changedDetail = mark.textSize != textSize
        case .arrow: changedDetail = mark.arrowStyle != arrowStyle
        default: changedDetail = false
        }
        guard changedDetail || strokeChanged || mark.color != color else { return }
        if id != newTextID { registerUndo() }
        annotations[index].color = color
        if usesStroke { annotations[index].stroke = stroke }
        switch mark.tool {
        case .arrow:
            if changedDetail && arrowStyle == .scribbly {
                annotations[index].scribbleSeed = ScreenshotSupport.randomScribbleSeed()
            }
            annotations[index].arrowStyle = arrowStyle
        case .text:
            annotations[index].textSize = textSize
            annotations[index].rect = ScreenshotRenderer.textBounds(mark.text, at: mark.rect.origin,
                                                                     textSize: textSize, scale: scale)
        default: break
        }
    }

    private func applyBlurToSelection() {
        guard let id = selectedID, let index = annotations.firstIndex(where: { $0.id == id }) else { return }
        let mark = annotations[index]
        guard mark.tool == .pixelate else { return }
        let previous = (mark.blurLevel, mark.blurStyle, mark.blurTextOnly)
        guard previous != (blurLevel, blurStyle, blurTextOnly) else { return }

        // A redraw must never expose the area while a new sample is unavailable.
        guard ensureBlurSample(blurStyle, level: blurLevel) else {
            // Restoring the controls fires their observers. Detach the selection
            // for the entire rollback so they cannot start another edit.
            selectedID = nil
            defer { selectedID = id }
            syncControls(to: mark)
            return
        }

        registerUndo()
        annotations[index].blurLevel = blurLevel
        annotations[index].blurStyle = blurStyle
        annotations[index].blurTextOnly = blurTextOnly
        ensureBlurSamplesForAnnotations()
    }

    private func applyStickerToSelection() {
        guard let selectedID,
              let index = annotations.firstIndex(where: { $0.id == selectedID }),
              annotations[index].tool == .sticker,
              annotations[index].text != sticker.rawValue
        else { return }
        registerUndo()
        annotations[index].text = sticker.rawValue
    }

    /// Copies only the controls that have meaning for the picked annotation.
    /// Unused values remain available as defaults for the next new mark.
    private func syncControls(to annotation: ScreenshotSupport.Annotation) {
        if annotation.tool == .sticker {
            sticker = ScreenshotSupport.StickerID.sanitized(annotation.text)
            return
        }
        let controls = ScreenshotSupport.selectionStyle(for: annotation)
        if let tint = controls.color {
            color = tint
            if let thickness = controls.stroke { stroke = thickness }
            if let size = controls.textSize { textSize = size }
            if let tip = controls.arrowStyle { arrowStyle = tip }
        } else if let level = controls.blurLevel, let style = controls.blurStyle,
                  let textOnly = controls.blurTextOnly {
            blurLevel = level
            blurStyle = style
            blurTextOnly = textOnly
        }
    }

    // MARK: - Gestures (image-pixel coordinates)

    func beginDrag(at point: CGPoint) {
        dragStart = point
        dragRegistered = false
        editingSelectedAnnotation = false
        let canvas = CGRect(origin: .zero, size: imageSize)

        // Canvas tools never compete with a layer's grips.
        switch tool {
        case .select:
            beginSelectDrag(at: point)
            return
        case .expandCanvas:
            expansionRejected = false
            expansionDraft = canvas
            let reach = ScreenshotCanvasSupport.expansionGripReach / max(0.001, currentDisplayZoom)
            expansionHandle = ScreenshotCanvasSupport.expansionHandle(at: point, rect: canvas, tolerance: reach)
            expansionStartPoint = expansionHandle.map { _ in point }
            return
        case .crop:
            guard let rect = cropDraft else { return }
            if let grip = ScreenshotSupport.handle(at: point, rect: rect, tolerance: scale * 14) {
                activeHandle = grip
                cropResizeOrigin = rect
                cropLoupePoint = grip.position(in: rect)
            } else if ScreenshotSupport.startsNewCropSelection(at: point, draft: rect, within: canvas) {
                cropSelectionOrigin = rect
            } else if rect.contains(point) {
                cropMoveOrigin = rect
            }
            return
        default: break
        }

        // The spotlight interior remains available for nested regions.
        if selectedAnnotationOwns(point, includingInterior: tool != .spotlight) {
            editingSelectedAnnotation = true
            beginSelectDrag(at: point)
            return
        }
        selectedID = nil
        let draft: ScreenshotSupport.Annotation
        if tool.dragsRect {
            if tool == .pixelate { ensureBlurSample(blurStyle, level: blurLevel) }
            draft = .init(tool: tool, rect: CGRect(origin: point, size: .zero),
                          color: color, stroke: stroke, blurLevel: blurLevel,
                          blurStyle: blurStyle, blurTextOnly: blurTextOnly)
        } else {
            switch tool {
            case .line, .arrow:
                draft = .init(tool: tool, points: [point, point], color: color, stroke: stroke, arrowStyle: arrowStyle)
            case .freehand:
                draft = .init(tool: tool, points: [point], color: color, stroke: stroke)
            default: return
            }
        }
        annotations.append(draft)
        draftID = draft.id
    }

    private func beginSelectDrag(at point: CGPoint) {
        let reach = scale * 12
        if let id = selectedID, let layer = annotations.first(where: { $0.id == id }) {
            if layer.tool.resizesWithHandles {
                let grip = layer.tool == .image
                    ? ScreenshotCanvasSupport.imageHandle(at: point, rect: layer.rect, tolerance: reach)
                    : ScreenshotSupport.handle(at: point, rect: layer.rect, tolerance: reach)
                if let grip {
                    activeHandle = grip
                    moveOrigin = layer.rect
                    return
                }
            }
            if layer.points.count >= 2,
               let end = layer.points.prefix(2).firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < reach }) {
                activeHandle = end == 0 ? .topLeft : .bottomRight
                movePoints = layer.points
                return
            }
        }

        let target = hitTest(point)
        selectedID = nil
        guard let target, let hit = annotations.first(where: { $0.id == target }) else {
            if let index = wordIndex(at: point) {
                textSelectionAnchor = point
                selectedWordIndexes = [index]
            }
            return
        }
        syncControls(to: hit)
        selectedID = hit.id
        moveOrigin = hit.rect
        movePoints = hit.points
        clearTextSelection()
    }

    func continueDrag(to point: CGPoint) {
        switch editingSelectedAnnotation ? .select : tool {
        case .select:
            continueSelectDrag(to: point)
        case .crop:
            let canvas = CGRect(origin: .zero, size: imageSize)
            let proposed: CGRect
            var grip: ScreenshotSupport.Handle?
            if let initial = cropResizeOrigin, let handle = activeHandle {
                proposed = ScreenshotSupport.resizedRect(initial, dragging: handle, to: point)
                grip = handle
            } else if cropSelectionOrigin != nil {
                proposed = ScreenshotSupport.selectionRect(from: dragStart, to: point)
            } else if let initial = cropMoveOrigin {
                let translation = CGPoint(x: point.x - dragStart.x, y: point.y - dragStart.y)
                proposed = ScreenshotSupport.movedRect(initial, by: translation, within: canvas)
            } else { return }
            let result = ScreenshotSupport.pixelSnappedCropRect(proposed, within: canvas)
            cropDraft = result
            if let grip { cropLoupePoint = grip.position(in: result) }
        case .expandCanvas:
            guard let grip = expansionHandle, let start = expansionStartPoint else { return }
            let fixed = grip.position(in: CGRect(origin: .zero, size: imageSize))
            let cursor = CGPoint(x: fixed.x + point.x - start.x, y: fixed.y + point.y - start.y)
            expansionDraft = ScreenshotCanvasSupport.expandedRect(size: imageSize, handle: grip, point: cursor)
            expansionRejected = expansionDraft == nil
        case .arrow, .line:
            updateDraft { $0.points = [dragStart, point] }
        case .freehand:
            updateDraft { $0.points.append(point) }
        case .rect, .ellipse, .highlight, .pixelate, .redact, .spotlight:
            updateDraft { $0.rect = ScreenshotSupport.selectionRect(from: dragStart, to: point) }
        case .text, .sticker, .counter, .image: return
        }
    }

    private func continueSelectDrag(to point: CGPoint) {
        if let anchor = textSelectionAnchor {
            selectedWordIndexes = ScreenshotSupport.wordSelection(
                anchor: anchor, current: point, boxes: textWords.map(\.rect))
            return
        }
        guard let id = selectedID, let i = annotations.firstIndex(where: { $0.id == id }) else { return }
        if !dragRegistered {
            registerUndo()
            dragRegistered = true
        }
        let layer = annotations[i]
        let dx = point.x - dragStart.x, dy = point.y - dragStart.y
        switch activeHandle {
        case let grip? where layer.points.count >= 2:
            var endpoints = movePoints
            endpoints[grip == .topLeft ? 0 : 1] = point
            annotations[i].points = endpoints
        case let grip?:
            annotations[i].rect = layer.tool == .image
                ? ScreenshotCanvasSupport.resizedImageRect(moveOrigin, handle: grip, point: point)
                : ScreenshotSupport.resizedRect(moveOrigin, dragging: grip, to: point)
        case nil where layer.tool == .image:
            let snapped = CGPoint(x: (moveOrigin.minX + dx).rounded(), y: (moveOrigin.minY + dy).rounded())
            annotations[i].rect = CGRect(origin: snapped, size: moveOrigin.size)
        case nil where layer.points.isEmpty:
            annotations[i].rect = moveOrigin.offsetBy(dx: dx, dy: dy)
        case nil:
            annotations[i].points = movePoints.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        }
    }

    /// `isTap` is decided by the view in screen points, so a click stays a
    /// click at any zoom level; deciding it here in image pixels made taps
    /// on zoomed-out Retina captures read as drags (the text tool bug).
    func endDrag(at point: CGPoint, isTap: Bool) {
        defer {
            draftID = nil
            activeHandle = nil
            cropResizeOrigin = nil
            cropMoveOrigin = nil
            cropSelectionOrigin = nil
            cropLoupePoint = nil
            dragRegistered = false
            editingSelectedAnnotation = false
        }
        switch editingSelectedAnnotation ? .select : tool {
        case .text, .sticker, .counter:
            guard isTap, !selectExistingAnnotation(at: point) else { return }
            // Captions enter history only once the inline edit commits.
            let caption = tool == .text
            if !caption { registerUndo() }
            var mark = ScreenshotSupport.Annotation(tool: tool, color: color, stroke: stroke)
            if caption {
                mark.textSize = textSize
                mark.rect = ScreenshotRenderer.textBounds("", at: point, textSize: textSize, scale: scale)
            } else if tool == .sticker {
                mark.text = sticker.rawValue
                mark.rect = ScreenshotSupport.stickerRect(
                    centeredAt: point, side: ScreenshotSupport.stickerSide(for: imageSize, scale: scale),
                    within: CGRect(origin: .zero, size: imageSize))
            } else {
                mark.number = 1
                mark.rect.origin = point
            }
            annotations.append(mark)
            if mark.tool == .counter { annotations = ScreenshotSupport.renumberingCounters(annotations) }
            if caption { newTextID = mark.id }
            selectedID = mark.id
            if caption { editingTextID = mark.id }
        case .arrow, .line, .rect, .ellipse, .highlight, .pixelate, .redact, .spotlight, .freehand:
            if let draftID { finishDrawing(draftID, isTap: isTap) }
            if isTap { _ = selectExistingAnnotation(at: point) }
        case .expandCanvas:
            if expansionRejected {
                NSSound.beep()
            } else if let draft = expansionDraft, draft.size != imageSize {
                if !commitCanvasExpansion(to: draft) { NSSound.beep() }
            }
            cancelCanvasExpansion()
        case .image:
            break
        case .select:
            finishSelectDrag(at: point, isTap: isTap)
        case .crop:
            if isTap, let origin = cropSelectionOrigin {
                cropDraft = origin
            }
        }
    }

    /// A click only selects. It must leave both directions of history intact.
    private func finishDrawing(_ id: UUID, isTap: Bool) {
        if isTap {
            annotations.removeAll { $0.id == id }
        } else {
            registerUndo(excluding: id)
            selectedID = id
        }
    }

    /// The visible selection remains directly editable after creation. A new
    /// tool or a gesture outside it ends that priority and creates normally.
    /// Without the interior, an area mark answers only at its handles and edge.
    func selectedAnnotationOwns(_ point: CGPoint, includingInterior: Bool = true) -> Bool {
        guard let selectedID,
              let selected = annotations.first(where: { $0.id == selectedID })
        else { return false }
        let radius = scale * 12
        for end in selected.points.prefix(2) where hypot(end.x - point.x, end.y - point.y) < radius {
            return true
        }
        if selected.tool.resizesWithHandles {
            let grip = selected.tool == .image
                ? ScreenshotCanvasSupport.imageHandle(at: point, rect: selected.rect, tolerance: radius)
                : ScreenshotSupport.handle(at: point, rect: selected.rect, tolerance: radius)
            if grip != nil { return true }
        }
        return hitTest(point, includeShapeInteriors: includingInterior) == selectedID
    }

    private func finishSelectDrag(at point: CGPoint, isTap: Bool) {
        textSelectionAnchor = nil
        guard isTap, !dragRegistered else { return }
        let target = hitTest(point)
        selectedID = nil
        guard let hit = annotations.first(where: { $0.id == target }) else {
            if let index = wordIndex(at: point) { selectedWordIndexes = [index] }
            else { clearTextSelection() }
            return
        }
        syncControls(to: hit)
        selectedID = hit.id
        editingTextID = hit.tool == .text ? hit.id : nil
        clearTextSelection()
    }

    /// A click on an existing mark always means "edit this", even while a
    /// creation tool is active. Real drags still create with the active tool.
    /// Sticker selection updates the style picker without mutating the mark;
    /// text enters its inline editor immediately.
    @discardableResult
    private func selectExistingAnnotation(at point: CGPoint) -> Bool {
        guard let hitID = hitTest(point, includeShapeInteriors: false),
              let hit = annotations.first(where: { $0.id == hitID })
        else {
            selectedID = nil
            return false
        }
        self.selectedID = nil
        syncControls(to: hit)
        selectedID = hitID
        editingTextID = hit.tool == .text ? hitID : nil
        clearTextSelection()
        tool = .select
        return true
    }

    private func updateDraft(_ mutate: (inout ScreenshotSupport.Annotation) -> Void) {
        guard let draftID,
              let index = annotations.firstIndex(where: { $0.id == draftID })
        else { return }
        mutate(&annotations[index])
    }

    /// `includeShapeInteriors: false` is the creation-tap variant: area
    /// shapes (boxes, ellipses, highlights, censors) only answer near their
    /// edge, so their inside stays free for placing a new text, sticker or
    /// counter — the tap that used to create one there must keep doing so.
    func hitTest(_ point: CGPoint, includeShapeInteriors: Bool = true) -> UUID? {
        let reach = 10 * scale
        func touches(_ layer: ScreenshotSupport.Annotation) -> Bool {
            let rect = layer.rect
            switch layer.tool {
            case .select, .crop, .expandCanvas: return false
            case .freehand:
                return layer.points.contains { hypot($0.x - point.x, $0.y - point.y) <= reach }
            case .arrow, .line:
                guard layer.points.count >= 2 else { return false }
                let distance = ScreenshotSupport.distance(from: point, toSegment: layer.points[0], layer.points[1])
                return distance <= reach + layer.stroke.width * scale / 2
            case .counter:
                let reference = layer.renderReferenceSize ?? imageSize
                let diameter = ScreenshotSupport.counterDiameter(for: reference, scale: 1)
                return hypot(rect.midX - point.x, rect.midY - point.y) <= diameter / 2 + 4 * scale
            case .image where !includeShapeInteriors:
                return false
            default:
                let margin = -reach / 2
                guard rect.insetBy(dx: margin, dy: margin).contains(point) else { return false }
                guard layer.tool.dragsRect, !includeShapeInteriors else { return true }
                let hole = rect.insetBy(dx: reach, dy: reach)
                return hole.isEmpty || hole.width <= 0 || hole.height <= 0 || !hole.contains(point)
            }
        }
        return annotations.last(where: touches)?.id
    }

    func cancelCanvasExpansion() {
        expansionDraft = nil
        expansionHandle = nil
        expansionStartPoint = nil
        expansionRejected = false
    }

    /// Escape backs out of Expand canvas the way it backs out of crop: a drag
    /// in progress is dropped first, then the tool itself is left, so the
    /// editor only closes once there is nothing left to leave.
    func leaveCanvasExpansion() {
        if expansionDraft != nil || expansionRejected {
            cancelCanvasExpansion()
        } else {
            tool = .select
        }
    }

    // MARK: - Edits

    func deleteSelected() {
        guard let selectedID else { return }
        guard annotations.contains(where: { $0.id == selectedID }) else { return }
        registerUndo()
        annotations.removeAll { $0.id == selectedID }
        annotations = ScreenshotSupport.renumberingCounters(annotations)
        self.selectedID = nil
        editingTextID = nil
        if newTextID == selectedID { newTextID = nil }
    }

    /// Moves the selected annotation one step through the drawing order, so a
    /// box drawn last can sit behind text written first. Counters are numbered
    /// by their place in the array, so moving one past another renumbers both,
    /// the same way deleting one already does.
    func moveSelected(_ move: ScreenshotSupport.LayerMove) {
        guard let selectedID else { return }
        let reordered = ScreenshotSupport.reordering(annotations, moving: selectedID, move)
        guard reordered.map(\.id) != annotations.map(\.id) else { return }
        registerUndo()
        annotations = ScreenshotSupport.renumberingCounters(reordered)
    }

    private var trimmedEditingText: String {
        editingText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasPendingTextChanges: Bool {
        guard let editingTextID,
              let annotation = annotations.first(where: { $0.id == editingTextID }) else { return false }
        return trimmedEditingText != annotation.text
    }

    func commitText(_ id: UUID) {
        guard id == editingTextID, let slot = annotations.firstIndex(where: { $0.id == id }) else { return }
        let value = trimmedEditingText
        editingTextID = nil
        let draft = id == newTextID
        let discard = draft && value.isEmpty
        if !discard && value == annotations[slot].text {
            newTextID = nil
            return
        }
        if !discard { registerUndo(excluding: draft ? id : nil) }
        if value.isEmpty {
            annotations.remove(at: slot)
            if selectedID == id { selectedID = nil }
            if discard {
                newTextID = nil
                refreshDirtyState()
            }
            return
        }
        var caption = annotations[slot]
        caption.text = value
        caption.rect = ScreenshotRenderer.textBounds(value, at: caption.rect.origin,
                                                     textSize: caption.textSize, scale: scale)
        annotations[slot] = caption
        newTextID = nil
    }

    func applyCrop() {
        let canvas = CGRect(origin: .zero, size: imageSize)
        guard let draft = cropDraft else {
            tool = .select
            return
        }
        let area = ScreenshotSupport.pixelSnappedCropRect(draft, within: canvas)
        guard area != canvas, min(area.width, area.height) >= 8,
              let slice = baseImage.cropping(to: area) else {
            tool = .select
            return
        }
        let output = ScreenshotSupport.independentImage(slice) ?? slice
        let extent = CGRect(x: 0, y: 0, width: output.width, height: output.height)
        func translated(_ box: CGRect) -> CGRect {
            box.offsetBy(dx: -area.minX, dy: -area.minY)
        }
        let fallback = carriedRuns[ObjectIdentifier(baseImage)]
        registerUndo()
        baseImage = output
        pixelated.removeAll()
        softBlurred.removeAll()
        clearTextSelection()

        // A previous crop can carry masks even while a new OCR pass is pending.
        // Only publish runs when the original frame had a complete read.
        let masks = ScreenshotSupport.croppedRuns(textRuns ?? fallback, by: area)
        textWords = textWords.compactMap {
            let rect = translated($0.rect)
            return extent.intersects(rect) ? .init(text: $0.text, rect: rect, line: $0.line) : nil
        }
        textRuns = textRuns == nil ? nil : masks
        if let masks, !masks.isEmpty { carriedRuns[ObjectIdentifier(output)] = masks }
        pruneCarriedRuns()

        var layers = annotations
        for index in layers.indices {
            layers[index].rect = translated(layers[index].rect)
            layers[index].points = layers[index].points.map { CGPoint(x: $0.x - area.minX, y: $0.y - area.minY) }
        }
        annotations = layers
        ensureBlurSamplesForAnnotations()
        cropDraft = nil
        selectedID = nil
        tool = .select
        recognizeText()
        recognizeQRCodes()
    }

    // MARK: - Output

    func exportImage(withBackdrop: Bool = true) -> ScreenshotRenderer.Export? {
        ensureBlurSamplesForAnnotations()
        let downscale = UserDefaults.standard.bool(forKey: DefaultsKey.screenshotDownscale)
        return ScreenshotRenderer.renderExport(
            baseImage: baseImage,
            annotations: annotations,
            blurSources: blurSources,
            scale: scale,
            annotationShadowsEnabled: annotationShadowsEnabled,
            watermark: watermarkStyle,
            watermarkImage: watermarkImage,
            style: backdropStyle.sanitized(),
            fill: withBackdrop ? backdropFill : .none,
            downscaleTo1x: downscale,
            spotlightDimStrength: spotlightDimStrength)
    }

    /// Makes the sample a blur area of this style and level paints from, and
    /// says whether it is there. Erasing reads the capture and needs none.
    @discardableResult
    private func ensureBlurSample(_ style: ScreenshotSupport.BlurStyleID, level: Int) -> Bool {
        let cache: ReferenceWritableKeyPath<ScreenshotEditorModel, [Int: CGImage]>
        switch style {
        case .erase: return true
        case .pixelate: cache = \.pixelated
        case .blur: cache = \.softBlurred
        }
        if self[keyPath: cache][level] != nil { return true }
        let sample = style == .blur
            ? ScreenshotRenderer.softBlurredImage(from: baseImage, level: level)
            : ScreenshotRenderer.pixelatedImage(from: baseImage, level: level)
        guard let sample else { return false }
        self[keyPath: cache][level] = sample
        return true
    }

    /// Keeps a sample for each style and level in use and drops the rest.
    private func ensureBlurSamplesForAnnotations() {
        // Determine the required samples in one pass, ignoring erase regions.
        var mosaics = Set<Int>(), blurs = Set<Int>()
        for area in annotations where area.tool == .pixelate {
            switch area.blurStyle {
            case .pixelate: mosaics.insert(area.blurLevel)
            case .blur: blurs.insert(area.blurLevel)
            case .erase: break
            }
        }
        pixelated = pixelated.filter { mosaics.contains($0.key) }
        softBlurred = softBlurred.filter { blurs.contains($0.key) }
        for level in mosaics where pixelated[level] == nil { ensureBlurSample(.pixelate, level: level) }
        for level in blurs where softBlurred[level] == nil { ensureBlurSample(.blur, level: level) }
    }
}

// MARK: - Window controller

/// Hosts one editor window per capture and owns everything with a side
/// effect: clipboard, files, pins, text recognition and the close-confirm.
final class ScreenshotEditorController: NSObject, NSWindowDelegate {
    let model: ScreenshotEditorModel
    let sourceFormat: MediaImageFormat
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var pointerMonitor: Any?

    var protectedWindowIDs: Set<CGWindowID> {
        guard let window, window.isVisible, window.windowNumber > 0 else { return [] }
        return [CGWindowID(window.windowNumber)]
    }
    private var strings: ScreenshotFeatureStrings {
        FeatureStrings.screenshot(L10n.shared.language)
    }

    init(capture: ScreenshotSelectionController.Capture) {
        model = ScreenshotEditorModel(image: capture.image, scale: capture.scale)
        sourceFormat = capture.sourceFormat
        super.init()
    }

    func show() {
        let screen = NSScreen.pointerVisibleFrame
        let minimumSize = ScreenshotSupport.editorMinimumContentSize(visibleSize: screen.size)
        // The hosting view rewrites the window's size limits on its first
        // layout pass, so a contentMinSize set on the window is silently
        // lost. Declare the minimum on the hosted view and track just that:
        // the hosting controller then maintains contentMinSize itself.
        let content = ScreenshotEditorView(model: model, controller: self)
            .frame(minWidth: minimumSize.width, minHeight: minimumSize.height)
        let host = NSHostingController(rootView: content)
        host.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: host)
        // One continuous surface: the canvas fills the window and the
        // controls float over it, so the editor reads as a single object.
        window.title = strings.editorTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // Keep the editor dark so canvas contrast and popovers stay consistent.
        window.appearance = NSAppearance(named: .darkAqua)
        // Content drags edit annotations. Only the title strip moves the window.
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]

        // Chrome must equal the view's designed margins exactly (rail 64 +
        // sides, action band above, style band below), so a fresh window
        // opens with zero leftover stage around the capture.
        let contentSize = ScreenshotSupport.editorContentSize(
            imagePointSize: model.pointSize,
            visibleSize: screen.size)
        window.setContentSize(contentSize)
        window.center()

        self.window = window
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        // Let the window appear before starting competing Vision workloads.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible == true else { return }
            self.model.recognizeText()
            self.model.recognizeQRCodes()
        }
    }

    func close() {
        window?.close()
    }

    /// Closes without the discard confirmation used by the titlebar button.
    func discardAndClose() {
        window?.close()
    }

    // MARK: Keyboard

    private func ownsInput(_ event: NSEvent) -> Bool {
        guard let window else { return false }
        return ScreenshotSupport.editorOwnsKeyEvent(eventWindowNumber: event.windowNumber,
                                                    editorWindowNumber: window.windowNumber,
                                                    editorIsKey: window.isKeyWindow)
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.ownsInput(event), !ShortcutCapture.isCapturing,
                  !(self.window?.firstResponder is NSText), self.model.editingTextID == nil else { return event }
            return self.handleKey(event) ? nil : event
        }
        // A posted Command-C can arrive during a stroke or toolbar drag.
        pointerMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            if let self, self.window?.windowNumber == event.windowNumber {
                self.model.notePointerActivity()
            }
            return event
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.modifierFlags.contains(.control), self.ownsInput(event) else { return event }
            let dy = event.scrollingDeltaY
            if dy != 0 { self.model.adjustZoom(by: 1 + max(-24, min(24, dy)) * 0.014) }
            return nil
        }
    }

    /// Reads and decodes the clipboard image on the shared pasteboard lane,
    /// as opening the clipboard image in the editor does: the read can race
    /// with the clipboard history poll, data another app only promised can
    /// keep it waiting, and a large photo copied in Finder takes a while to
    /// decode. The paste lands only while this editor is still open.
    private func pasteImageFromClipboard() {
        GeneralPasteboardAccess.shared.async({
            autoreleasepool {
                ScreenshotService.clipboardImage(from: .general)
                    .flatMap { ScreenshotService.imageCapture(from: $0) }
            }
        }) { [weak self] capture in
            guard let self, self.window != nil else { return }
            guard let capture, self.model.pasteImage(capture.image) else {
                NSSound.beep()
                return
            }
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = Int(event.keyCode)
        if ScreenshotSupport.editorIgnoresRepeatedOutputKey(
            keyCode: key, command: flags.contains(.command), isRepeat: event.isARepeat) {
            return true
        }

        let orderRaw = UserDefaults.standard.string(forKey: DefaultsKey.screenshotToolOrder)
        let bindingsRaw = UserDefaults.standard.string(forKey: DefaultsKey.screenshotToolShortcuts)
        let enabled = UserDefaults.standard.bool(forKey: DefaultsKey.screenshotToolShortcutsEnabled)
        let number = event.characters?.first.flatMap { Int(String($0)) }
        if let tool = ScreenshotSupport.Tool.shortcutTool(
            keyCode: Int64(key), modifiers: GlobalShortcutModifiers(eventFlags: flags),
            number: number, orderRaw: orderRaw, bindingsRaw: bindingsRaw, enabled: enabled,
            capsLockOn: flags.contains(.capsLock)) {
            model.tool = tool
            return true
        }

        if flags.contains(.command) { return performCommand(key, event: event) }
        guard flags.isDisjoint(with: [.control, .option]) else { return false }
        let cropping = model.tool == .crop && model.cropDraft != nil
        switch key {
        case kVK_Delete, kVK_ForwardDelete: model.deleteSelected()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if cropping { model.applyCrop() } else { copyToClipboard() }
        case kVK_Escape:
            switch model.tool {
            case .expandCanvas: model.leaveCanvasExpansion()
            case .crop where cropping: model.tool = .select
            case _ where !model.selectedWordIndexes.isEmpty: model.clearTextSelection()
            case _ where model.selectedID != nil: model.selectedID = nil
            default: window?.performClose(nil)
            }
        default: return false
        }
        return true
    }

    private func performCommand(_ key: Int, event: NSEvent) -> Bool {
        let shifted = event.modifierFlags.contains(.shift)
        switch key {
        case kVK_ANSI_C:
            if !model.selectedWordIndexes.isEmpty {
                copySelectedText()
            } else {
                let posted = ScreenshotSupport.editorIgnoresPostedCopy(
                    sourceProcessID: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0,
                    ownProcessID: Int64(getpid()), now: ProcessInfo.processInfo.systemUptime,
                    lastPointerActivity: model.lastPointerActivityUptime)
                if !posted { copyToClipboard() }
            }
        case kVK_ANSI_V: pasteImageFromClipboard()
        case kVK_ANSI_S: if shifted { saveAs() } else { save() }
        case kVK_ANSI_Z: if shifted { model.redo() } else { model.undo() }
        case kVK_ANSI_P: pin()
        case kVK_Delete, kVK_ForwardDelete: discardAndClose()
        case kVK_ANSI_0: model.zoomOverride = nil
        case kVK_ANSI_1: model.zoomOverride = 1 / model.scale
        case kVK_ANSI_Equal, kVK_ANSI_Minus: model.adjustZoom(by: key == kVK_ANSI_Equal ? 1.25 : 0.8)
        default: return false
        }
        return true
    }

    // MARK: Export actions

    /// Uploads the rendered editor result without copying the URL or closing
    /// the editor. The view presents the owner controls after it succeeds.
    func share(duration: ScreenshotShareDuration,
               completion: @escaping (ScreenshotShareRecord?) -> Void) {
        guard let export = model.exportImage() else {
            QuickToolHUD.show(icon: "link", message: strings.shareFailedHUD)
            completion(nil)
            return
        }
        Task { @MainActor [weak self] in
            var delivered: ScreenshotShareRecord?
            defer { completion(delivered) }
            guard let self else { return }
            // Check on each side of the network call. The editor can close
            // or sharing can be disabled during either suspension.
            var canShare: Bool {
                self.window != nil && AppFeature.screenshot.isAvailable
                    && UserDefaults.standard.bool(forKey: DefaultsKey.screenshotSharingEnabled)
            }
            let encoding = Task.detached(priority: .userInitiated) {
                ScreenshotRenderer.pngData(from: export.image, scale: export.scale)
            }
            guard let bytes = await encoding.value else {
                QuickToolHUD.show(icon: "link", message: self.strings.shareFailedHUD)
                return
            }
            guard canShare else { return }
            do {
                let link = try await ScreenshotShareService.shared.createLink(pngData: bytes, duration: duration)
                if canShare {
                    self.model.markExported()
                    delivered = link
                } else {
                    try? await ScreenshotShareService.shared.delete(link)
                }
            } catch {
                QuickToolHUD.show(icon: "link", message: self.strings.shareFailedHUD)
                NSSound.beep()
            }
        }
    }

    /// The edited image as it would be saved, in a temporary file for the
    /// system share sheet.
    func shareFile() -> URL? {
        guard let export = model.exportImage() else { return nil }
        return ScreenshotService.temporaryExportFile(image: export.image, scale: export.scale,
                                                     strings: strings, preferredFormat: sourceFormat)
    }

    /// Every final output closes the editor: the capture leaves the app
    /// and the window's job is done, so nothing lingers to tidy up.
    func copyToClipboard() {
        guard let export = model.exportImage() else { return }
        guard Self.copyImage(export, fileNamePrefix: strings.fileNamePrefix) else {
            NSSound.beep()
            return
        }
        model.markExported()
        QuickToolHUD.show(icon: "camera.viewfinder", message: strings.copiedHUD)
        window?.close()
    }

    @discardableResult
    static func copyImage(_ export: ScreenshotRenderer.Export, fileNamePrefix: String,
                          savedFile: URL? = nil) -> Bool {
        guard let data = ScreenshotRenderer.pngData(from: export.image, scale: export.scale)
        else { return false }
        let payload = clipboardPayload(from: export, png: data)
        if UserDefaults.standard.bool(forKey: DefaultsKey.screenshotCopyImageOnly) {
            return copyClipboardPayload(payload)
        }
        // Reuse a saved original only while it matches the encoded bytes.
        if let original = savedFile, payload.matches(original) {
            return copyFile(original, payload: payload, imageOnly: false)
        }
        guard let directory = ScreenshotSupport.copiedFilesDirectory() else { return false }
        let name = ScreenshotSupport.fileName(prefix: fileNamePrefix, date: Date())
        do {
            let staged = try ScreenshotSupport.copiedFile(data: data, name: name, directory: directory)
            let published = copyFile(staged, payload: payload, imageOnly: false)
            if published {
                ScreenshotSupport.pruneCopiedFiles(in: directory, preserving: staged)
            } else {
                try? FileManager.default.removeItem(at: staged)
            }
            return published
        } catch {
            return false
        }
    }

    @discardableResult
    static func copyFile(_ url: URL?, payload: ClipboardPayload,
                         imageOnly: Bool = UserDefaults.standard.bool(
                            forKey: DefaultsKey.screenshotCopyImageOnly)) -> Bool {
        // Chromium treats a file URL as a file even when the same item has
        // PNG/TIFF data. Keep the file representation for apps that need it,
        // and let image-only copies reach image paste targets instead.
        if imageOnly { return copyClipboardPayload(payload) }
        guard let url else { return false }
        return payload.write(file: url)
    }

    struct ClipboardPayload: Sendable {
        let png: Data?
        let tiff: Data?

        func matches(_ file: URL) -> Bool {
            guard let png, let values = try? file.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { return false }
            return (try? Data(contentsOf: file, options: .mappedIfSafe)) == png
        }

        func write(file: URL?) -> Bool {
            let board = NSPasteboard.general
            board.clearContents()
            let item = NSPasteboardItem()
            if let file, !item.setString(file.absoluteString, forType: .fileURL) { return false }
            if let png { item.setData(png, forType: .png) }
            if let tiff { item.setData(tiff, forType: .tiff) }
            guard board.writeObjects([item]) else { return false }
            board.declareYQUtilitiesSource()
            return true
        }
    }

    static func clipboardPayload(from export: ScreenshotRenderer.Export) -> ClipboardPayload {
        clipboardPayload(from: export,
                         png: ScreenshotRenderer.pngData(from: export.image, scale: export.scale))
    }

    static func clipboardPayload(from export: ScreenshotRenderer.Export,
                                 png: Data?) -> ClipboardPayload {
        ClipboardPayload(png: png,
                         tiff: ScreenshotRenderer.tiffData(from: export.image, scale: export.scale))
    }

    @discardableResult
    static func copyClipboardPayload(_ payload: ClipboardPayload) -> Bool {
        guard payload.png != nil || payload.tiff != nil else { return false }
        return payload.write(file: nil)
    }

    private func encodedOutput() -> ScreenshotImageFile? {
        model.exportImage().flatMap { ScreenshotImageFile.encode($0, preferredFormat: sourceFormat) }
    }

    private func writeOutput(_ file: ScreenshotImageFile, to url: URL, automatic: Bool) throws {
        try file.data.write(to: url, options: .atomic)
        if automatic { ScreenshotSupport.markAsScreenCapture(url) }
        model.markExported()
        if automatic {
            let folder = url.deletingLastPathComponent().lastPathComponent
            QuickToolHUD.show(icon: "camera.viewfinder", message: String(format: strings.savedHUDFormat, folder))
        }
        window?.close()
    }

    func save() {
        guard let file = encodedOutput() else { return }
        let (url, consumedNumber) = ScreenshotService.saveDestination(
            strings: strings, fileExtension: file.format.fileExtension)
        do {
            try writeOutput(file, to: url, automatic: true)
        } catch {
            if let consumedNumber {
                ScreenshotService.rewindNumberSequence(toReuse: consumedNumber)
            }
            NSSound.beep()
        }
    }

    func saveAs() {
        guard let window, let file = encodedOutput() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [file.format.contentType]
        panel.nameFieldStringValue = ScreenshotSupport.fileName(
            prefix: strings.fileNamePrefix, date: Date(), fileExtension: file.format.fileExtension)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try self.writeOutput(file, to: url, automatic: false)
            } catch {
                NSSound.beep()
            }
        }
    }

    /// The edited image goes to the shelf as a file named like a saved
    /// capture, and the editor closes as it does after Save.
    func addToShelf() {
        guard let file = encodedOutput() else { return }
        let name = ScreenshotSupport.fileName(prefix: strings.fileNamePrefix, date: Date(),
                                             fileExtension: file.format.fileExtension)
        guard ShelfService.shared.shelveGeneratedFile(file.data, named: name) != nil else {
            NSSound.beep()
            return
        }
        model.markExported()
        QuickToolHUD.show(icon: "tray.full", message: L10n.shared.s.shelfName)
        window?.close()
    }

    /// Pinning snapshots the current export and leaves the editor open.
    func pin() {
        guard let export = model.exportImage(withBackdrop: false) else { return }
        ScreenshotPinController.shared.pin(image: export.image, scale: export.scale)
        model.markExported()
    }

    /// Copies the words selected on the canvas as plain text.
    func copySelectedText() {
        let text = model.selectedText
        guard !text.isEmpty else { return }
        ScreenTextService.copyRecognizedText(text)
    }

    /// Shows the detected code's content in the shared result panel; the
    /// editor stays open behind it so the capture can still be worked on.
    func showQRResult() {
        guard let reading = model.qrReading else { return }
        QRResultController.shared.show(reading: reading)
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isDirty || model.hasPendingTextChanges else { return true }
        let alert = NSAlert()
        alert.messageText = strings.discardTitle
        alert.informativeText = strings.discardMessage
        alert.addButton(withTitle: strings.discardConfirm)
        alert.addButton(withTitle: strings.cancel)
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        if let pointerMonitor {
            NSEvent.removeMonitor(pointerMonitor)
            self.pointerMonitor = nil
        }
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        window?.delegate = nil
        window = nil
        ScreenshotService.shared.editorDidClose(self)
    }
}
