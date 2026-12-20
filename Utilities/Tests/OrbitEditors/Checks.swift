// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

// Substitutes for the operating system. No event is posted or cursor moved.
struct NSEvent {
    let locationInWindow: CGPoint
    init(_ x: CGFloat) { locationInWindow = CGPoint(x: x, y: 12) }
}
enum NSCursor {
    case openHand, closedHand
    func set() {}
}
class Surface {
    let bounds = CGRect(x: 0, y: 0, width: 128, height: 24)
    var window: Surface?
    var needsDisplay = false
    func makeFirstResponder(_ view: Surface) {}
    func convert(_ point: CGPoint, from: Surface?) -> CGPoint { point }
}
typealias NSTrackingArea = Int
enum RecorderTimeline { enum Edge { case start, end } }

final class RecorderEditorModel {
    let duration = 16.0
    var sourceTime = 11.5
    let pointerTrack = Track()
    struct Track {
        let clicks = [(time: 12.0, isDown: false), (time: 12.5, isDown: true)]
    }
    typealias Kind = RecorderZoomLane.Kind
    let items = [RecorderZoomLane.Item(id: UUID(), start: 2, end: 8, label: "", glyph: "")]
    var selected: UUID?
    var moves = [Double]()
    var edges = [RecorderTimeline.Edge]()
    var inserts = [Double]()
    var commits = 0
    func laneItems(_ kind: Kind) -> [RecorderZoomLane.Item] { items }
    func laneSelection(_ kind: Kind) -> UUID? { selected }
    func selectLaneItem(_ kind: Kind, id: UUID?) { selected = id }
    func commitZoomEdit() { commits += 1 }
    func addLaneItem(_ kind: Kind, at time: Double) { inserts.append(time) }
    func moveLaneItem(_ kind: Kind, id: UUID, to time: Double) { moves.append(time) }
    func resizeLaneItem(_ kind: Kind, id: UUID, edge: RecorderTimeline.Edge, to time: Double) {
        edges.append(edge)
        moves.append(time)
    }
}

func checkLane(_ suite: TestSuite) {
    let lane = RecorderZoomLane.ZoomLaneView()
    let model = RecorderEditorModel()
    lane.model = model
    lane.mouseDown(with: NSEvent(40))
    lane.mouseDragged(with: NSEvent(43))
    suite.expect(model.selected == model.items.first?.id && model.moves.isEmpty, "press selects before move")
    lane.mouseDragged(with: NSEvent(44))
    lane.mouseDragged(with: NSEvent(80))
    lane.mouseUp(with: NSEvent(80))
    suite.expect(model.moves == [2.5, 7], "move includes first threshold event, keeps offset and ignores own start")
    lane.mouseDown(with: NSEvent(14))
    lane.mouseDragged(with: NSEvent(16))
    suite.expect(model.moves.count == 2, "edge press has a three-point threshold")
    lane.mouseDragged(with: NSEvent(17))
    lane.mouseUp(with: NSEvent(17))
    lane.mouseDown(with: NSEvent(64))
    lane.mouseDragged(with: NSEvent(96))
    lane.mouseUp(with: NSEvent(96))
    suite.expect(model.edges == [.start, .end] && model.moves.suffix(2) == [2.125, 11.5],
                 "edge hit slop and playhead priority over equidistant mouse downs")
    for x: CGFloat in [120, 120, 121, 98, 96] {
        lane.mouseDown(with: NSEvent(x))
        lane.mouseUp(with: NSEvent(x))
    }
    suite.expect(model.inserts == [15, 16, 12.5, 11.5] && model.commits == 8,
                 "first empty press deselects, snap excludes exact radius and releases, each up commits")
}

final class Canvas {
    enum Tool { case select, expandCanvas }
    var model: Canvas { self }
    var tool = Tool.select
    let backdropPaddingPixels: CGFloat = 10
    let imageSize = CGSize(width: 780, height: 380)
    var zoomOverride: CGFloat?
    var currentDisplayZoom: CGFloat = 0
    var expansionDragZoom: CGFloat?
    static let canvasMargin: CGFloat = 14
    static let cropLoupeSize: CGFloat = 72
}

func checkCanvas(_ suite: TestSuite) {
    let canvas = Canvas()
    let size = CGSize(width: 428, height: 428)
    suite.expect(canvas.zoomFactor(available: size) == 0.5, "padded width determines fitted zoom")
    canvas.tool = .expandCanvas
    suite.expect(canvas.zoomFactor(available: size) == 0.375, "expansion reserves space for handles")
    canvas.zoomOverride = 2
    canvas.expansionDragZoom = 0.8
    suite.expect(canvas.zoomFactor(available: size) == 0.8 && canvas.currentDisplayZoom == 0.375,
                 "a frozen expansion drag leaves display zoom untouched")
    canvas.expansionDragZoom = nil
    suite.expect(canvas.zoomFactor(available: size) == 2, "manual zoom wins after release")
    suite.expect(canvas.imagePoint(from: CGPoint(x: 10, y: 60), zoom: 2) == CGPoint(x: -5, y: 20),
                 "image coordinates can extend into the margin")
    let edge = canvas.cropLoupePosition(for: CGPoint(x: 390, y: 5), zoom: 1, canvasSize: size)
    suite.expect(edge == CGPoint(x: 350, y: 65), "loupe flips left and down at top right")
    let tiny = canvas.cropLoupePosition(for: .zero, zoom: 1, canvasSize: CGSize(width: 40, height: 36))
    suite.expect(tiny == CGPoint(x: 20, y: 18), "tiny canvas centres loupe on both axes")
}

final class Export {
    var media: Export { self }
    var workspace: Export { self }
    var host: Export? { self }
    weak var lastExport: Export?
    let trimStart = 1.5, trimEnd = 3.5, videoQuality = 0.68, gifFPS = 12.0
    let videoMaxDimension = 1280, videoTargetMegabytes = 15, gifTargetMegabytes = 5, gifWidth = 720
    let videoSizing = MediaSizingMode.targetSize, gifSizing = MediaSizingMode.resolution
    let gifLoops = true, textAccurate = false, isRunning = false
    var imageSaveInSubfolder = true, serviceIsRunning = false
    var selectedTool = MediaTool.videoCompressor
    var inputURLs = [URL]()
    var inputURL: URL? { inputURLs.first }
    var outputURL: URL?
    let inputImageSize: CGSize? = nil
    var pendingDrop: UUID? = UUID()
    var localMessage: String?
    struct Localisation {
        struct Labels { let mediaErrorNoFile = "empty" }
        enum Language: String { case en }
        let s = Labels()
        let language = Language.en
    }
    let l10n = Localisation()
    static let imageOutputSubfolderName = "Converted"
    let currentImageOptions = MediaImageOptions(quality: 0.7, maxDimension: 800, format: .png, stripMetadata: true)
    var currentResizeMode: MediaImageResizeMode { currentImageOptions.resizeMode }
    var calls = [String]()
    func applyInputs(_ urls: [URL], for tool: MediaTool) { inputURLs = urls }
    func rejectUnsupportedInput() { calls.append("reject") }
    func compressVideo(inputURL: URL, outputURL: URL, options: MediaVideoOptions, workspace: Export) {
        calls.append(outputURL.lastPathComponent)
        suite.expect(options.start == 1.5 && options.end == 3.5 && options.keepAudio && options.codec == .h264
                     && options.quality == 0.68 && options.fps == 30 && options.maxDimension == 1280
                     && options.sizing == .targetSize && options.targetBytes == MediaSupport.targetBytes(megabytes: 15),
                     "video options preserve trims and target size")
    }
    func makeGIF(inputURL: URL, outputURL: URL, options: MediaGIFOptions, workspace: Export) {
        calls.append(outputURL.lastPathComponent)
        suite.expect(options.loops && options.width == 720 && options.fps == 12 && options.quality == 0.74
                     && options.start == 1.5 && options.end == 3.5, "GIF options preserve trims and cadence")
    }
    func extractText(inputURL: URL, outputURL: URL?, options: MediaTextOptions, workspace: Export) {
        calls.append(outputURL?.lastPathComponent ?? "")
        suite.expect(!options.accurate && options.languageCorrection, "OCR correction stays enabled")
    }
    func processImages(inputURLs: [URL], outputDirectory: URL, options: MediaImageOptions, workspace: Export) {
        calls.append(outputDirectory.lastPathComponent)
    }
    func compressImage(inputURL: URL, outputURL: URL, options: MediaImageOptions, workspace: Export) {
        calls.append(outputURL.lastPathComponent)
    }
}

let suite = TestSuite()
checkCanvas(suite)
checkLane(suite)
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let video = folder.appendingPathComponent("sample.mp4")
let picture = folder.appendingPathComponent("sample.jpg")
try Data().write(to: video)
try Data().write(to: picture)
let job = Export()
job.run()
suite.expect(job.localMessage == "empty" && job.lastExport == nil, "missing input does not start a job")
job.inputURLs = [video]
job.serviceIsRunning = true
job.run()
suite.expect(job.calls.isEmpty && job.pendingDrop != nil, "busy service leaves the selection alone")
job.serviceIsRunning = false
job.run()
suite.expect(job.lastExport === job && job.pendingDrop == nil && job.localMessage == nil,
             "launch registers the workspace and invalidates a pending drop")
job.selectedTool = .gifMaker
job.outputURL = nil
job.run()
job.selectedTool = .textExtractor
job.inputURLs = [picture]
job.outputURL = nil
job.run()
job.selectedTool = .imageCompressor
job.outputURL = folder.appendingPathComponent("custom.png")
job.run()
job.outputURL = folder.appendingPathComponent("batch")
job.inputURLs = [picture, picture]
job.run()
job.imageSaveInSubfolder = false
job.run()
job.selectedTool = .videoCompressor
job.run()
suite.expect(job.calls == ["sample-compressed.mp4", "sample.gif", "sample-text.txt", "custom.png",
                           "Converted", "batch", "reject"] && job.inputURLs.isEmpty,
             "export dispatch preserves naming, manual destinations and batch routing")
suite.finish()
