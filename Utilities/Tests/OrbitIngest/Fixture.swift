// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

@main enum IngestChecks {
    @MainActor static func main() async {
        let suite = TestSuite()
        await Capture.check(suite)
        Conversion().check(suite)
        suite.finish()
    }
}

private final class Capture {
    // Hold the start task until the test has inspected the indicator.
    struct Task {
        static var pending: (@MainActor () async -> Void)?
        @discardableResult init(_ work: @escaping @MainActor () async -> Void) { Self.pending = work }
        static func sleep(nanoseconds: UInt64) async throws { precondition(nanoseconds == 120_000_000) }
        @MainActor static func drain() async {
            let next = pending
            pending = nil
            await next?()
        }
    }
    struct NSScreen {
        let displayID: Int
        static let screens = [Self(displayID: 2), Self(displayID: 8)]
    }
    enum RecorderFailure { case audioDeviceChanged, interrupted }
    struct RecorderSupport {
        static func elapsedLabel(seconds: Int) -> String { String(seconds) }
    }
    struct ScreenshotService {
        static let shared = Self()
        func protectedWindowIDsForCapture(honoursVisibilityPreference: Bool) -> [UInt32] {
            honoursVisibilityPreference ? [] : [4, 5]
        }
    }
    enum QuickToolHUD {
        static var currentWindowNumber: Int? = 7
        static var icon = ""
        static func show(icon: String, message: String) { self.icon = icon }
    }
    final class RecorderIndicator {
        var screen: Int?
        var elapsed = ""
        var hidden = false
        let excludedWindowNumbers = [5, 6]
        init(onPause: @escaping () -> Void, onStop: @escaping () -> Void) {}
        func show(on screen: NSScreen?, tooltip: String, pauseTooltip: String, resumeTooltip: String, stopTooltip: String) {
            self.screen = screen?.displayID
        }
        func update(elapsed: String) { self.elapsed = elapsed }
        func hide() { hidden = true }
    }
    final class RecorderTakeStore {
        static let shared = RecorderTakeStore()
        var discarded = [Int]()
        func delete(_ take: Int) { discarded.append(take) }
    }
    final class RecorderSession {
        let take: Int
        init(_ id: Int) { take = id }
        var region: NSScreen? = NSScreen.screens.last
        var isAudioOnly: Bool { region == nil }
        var onUnexpectedStop: ((RecorderFailure) -> Void)?
        var onMicrophoneUnavailable: (() -> Void)?
        var hasCapturedAudio = false
        var failure: RecorderFailure?
        var excluded: [Int]?
        var duringStart: (() -> Void)?
        func start(frameRate: Int, capturesSystemAudio: Bool, excludedWindowNumbers: [Int]) async -> RecorderFailure? {
            precondition(frameRate == 30 && capturesSystemAudio)
            excluded = excludedWindowNumbers.sorted()
            duringStart?()
            return failure
        }
    }
    struct Strings {
        let indicatorTooltip = "", pauseButton = "", resumeButton = "", stopButton = ""
        let audioDeviceChangedHUD = "changed", microphoneUnavailableHUD = "mic"
    }
    let strings = Strings()
    var session: RecorderSession?
    var indicator: RecorderIndicator?
    var isFinishing = false
    var authorised = true
    var started = 0
    var reports = [RecorderFailure]()
    var stops = [String?]()
    func pendingStartIsAuthorized(_ generation: Int) -> Bool { generation == 3 && authorised }
    func recordingDidStart() { started += 1 }
    func togglePause() {}
    func stop(reason: String? = nil, interrupted: Bool = false) { if interrupted { stops.append(reason) } }
    func report(_ failure: RecorderFailure) { reports.append(failure) }

    @MainActor static func check(_ suite: TestSuite) async {
        let store = RecorderTakeStore.shared
        for id in 0...5 {
            let owner = Capture()
            let item = RecorderSession(id)
            if id == 1 { item.region = nil }
            if id >= 2 { item.failure = .interrupted }
            if id == 3 { item.hasCapturedAudio = true }
            if id == 4 { item.duringStart = { owner.authorised = false } }
            owner.startPreparedRecording(item, frameRate: 30, capturesSystemAudio: true, generation: 3)
            let badge = owner.indicator
            suite.expect(badge?.elapsed == "0" && badge?.screen == item.region?.displayID && item.excluded == nil,
                         "show the indicator on the selected display before starting")
            if id == 5 { owner.session = nil }
            await Task.drain()
            item.duringStart = nil
            suite.expect(item.excluded == (id == 5 ? nil : [4, 5, 6, 7]), "deduplicate protected and transient windows")
            switch id {
            case 0, 1:
                item.onMicrophoneUnavailable?()
                suite.expect(owner.started == 1 && QuickToolHUD.icon == "mic.slash", "show a warning without ending capture")
                item.onUnexpectedStop?(.audioDeviceChanged)
                suite.expect(owner.stops == [id == 1 ? "changed" : nil]
                             && owner.reports == (id == 1 ? [.audioDeviceChanged] : []), "route device changes by source")
            case 2:
                suite.expect(owner.session == nil && owner.indicator == nil && badge?.hidden == true
                             && owner.reports == [.interrupted], "unusable take releases its indicator")
            case 3:
                suite.expect(owner.stops.count == 1 && owner.reports == [.interrupted]
                             && owner.session === item, "finish interrupted audio with its session intact")
            default:
                suite.expect(owner.started == 0 && owner.reports.isEmpty && owner.stops.isEmpty,
                             "abandoned start before or after suspension has no result")
            }
        }
        suite.expect(store.discarded == [2], "only discard empty failed takes")
    }
}

private final class Conversion {
    final class Pipe {
        var fileHandleForReading: Pipe { self }
        var readabilityHandler: ((Pipe) -> Void)?
        var availableData = Data()
    }
    final class Process {
        var executableURL: URL?
        var arguments: [String]?
        var standardOutput: Pipe?
        var standardError: Pipe?
        var terminationStatus = 0
        var isRunning = false
        var terminated = false
        func terminate() { terminated = true }
    }
    enum State { case running(progress: Double, message: String) }
    let id = UUID()
    var process: Process!
    var progress: Double?
    var log = ""
    var cancel = false
    func launch(process: Process, operationID: UUID, token: MediaCancellationToken) throws {
        precondition(operationID == id && process.standardOutput === process.standardError)
        self.process = process
        if let pipe = process.standardOutput {
            pipe.availableData = Data(log.utf8)
            pipe.readabilityHandler?(pipe)
        }
        process.terminationStatus = log.isEmpty ? 0 : 1
        process.isRunning = true
        if cancel { token.cancel() }
    }
    func publish(_ state: State, operationID: UUID) {
        if case let .running(value, message) = state {
            precondition(operationID == id && message == "video")
            progress = value
            process.isRunning = false
        }
    }
    func convert(_ quality: Double) -> MediaFailure? {
        let options = MediaVideoOptions(start: 0, end: 8, quality: quality, maxDimension: 1280,
                                        fps: 30, keepAudio: true, codec: .h264)
        do {
            try convertVideo(inputURL: URL(fileURLWithPath: "/a b.mov"), stagedOutputURL: URL(fileURLWithPath: "/c.mp4"),
                             trim: MediaTrimRange(start: 1.25, end: 4.125), options: options,
                             displaySize: CGSize(width: 1080, height: 1920), started: Date(timeIntervalSince1970: 0),
                             operationID: id, token: MediaCancellationToken())
            return nil
        } catch let error as MediaFailureBox { return error.failure }
        catch { preconditionFailure("unexpected conversion error") }
    }
    func check(_ suite: TestSuite) {
        suite.expect(convert(0.82) == nil && process.executableURL?.path == "/usr/bin/avconvert"
                     && process.arguments == ["--source", "/a b.mov", "--preset", "PresetHighestQuality",
                                              "--output", "/c.mp4", "--replace", "--progress", "--start", "1.250",
                                              "--duration", "2.875", "--multiPass"] && progress == 0.95,
                     "high quality, trim precision, paths and progress ceiling")
        log = "  \n"
        suite.expect(convert(0.81) == .failed("avconvert failed.")
                     && process.arguments?.contains("Preset1280x720") == true
                     && process.arguments?.contains("--multiPass") == false, "preset and empty diagnostic fallback")
        let tail = String(repeating: "é", count: 8_000)
        log = "discard" + tail
        suite.expect(convert(0.7) == .failed(tail), "retain only the last 8000 characters")
        cancel = true
        suite.expect(convert(0.7) == .cancelled && process.terminated
                     && process.standardOutput?.readabilityHandler == nil, "cancel detaches pipe and terminates")
        checkDrawing(suite)
    }

    func checkDrawing(_ suite: TestSuite) {
        func bitmap(_ width: Int, _ height: Int) -> CGContext {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        let tile = bitmap(20, 10)
        tile.setFillColor(gray: 1, alpha: 1)
        tile.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let logo = tile.makeImage()
        func pixels(_ mark: MediaImageWatermark) -> Int {
            let canvas = bitmap(100, 100)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
            drawWatermark(mark, logo: logo, canvasSize: NSSize(width: 100, height: 100))
            let data = canvas.data!.assumingMemoryBound(to: UInt32.self)
            return (0..<10000).filter { data[$0] != 0 }.count
        }
        var mark = MediaImageWatermark(kind: .logo, logoPath: "tile", margin: 10, scale: 0.4)
        suite.expect(pixels(.off) == 0 && pixels(mark) == 800, "logo preserves its aspect ratio")
        mark.kind = .textAndLogo
        mark.text = "  Sample text  "
        let combined = pixels(mark)
        mark.text = "Sample text"
        suite.expect(combined == pixels(mark), "trim surrounding whitespace before measuring text")
        mark.kind = .text
        let text = pixels(mark)
        suite.expect(text > 0 && combined > 0 && combined != text, "scaled combined mark includes the logo and text")
        print("Watermark ink counts \(combined) \(text)")
    }
}
