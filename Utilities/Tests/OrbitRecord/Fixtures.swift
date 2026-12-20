// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Synthetic windows, audio lifecycle, media jobs and result cards.

import AVFoundation
import SwiftUI

enum RecorderSupport {}
enum RecorderWriter {}
enum RecorderFailure { case writerFailed }
struct RecorderPauseClock {}
enum DefaultsKey { static let recorderCountdown = "delay" }
enum ScreenCaptureTool { case recording }
enum ScreenshotSupport { static let allowedDelays = [0, 3, 5, 10] }
enum ScreenshotCountdownTests {
    enum QuickToolHUD { static var usePanel = false }
    enum LiveHUD {
        static func showCountdown(_ value: Int, for tool: ScreenCaptureTool, onCancel: () -> Void) { fatalError() }
        static func endCountdown(for tool: ScreenCaptureTool) { fatalError() }
    }
}

enum Capture {
    struct NSRunningApplication {
        static let current = Self(processIdentifier: 7)
        let processIdentifier: Int
    }
    struct App { let processID: Int, name: String }
    struct SCWindow { let windowID: CGWindowID, owningApplication: App? }
    struct Display { let displayID: CGDirectDisplayID }
    struct SCShareableContent {
        var windows: [SCWindow]
        var displays: [Display]
        var applications: [App]
    }
    struct SCContentFilter {
        let selection: [CGWindowID]
        let exclusion: String?
        init(desktopIndependentWindow window: SCWindow) {
            selection = [window.windowID]
            exclusion = nil
        }
        init(display: Display, excludingApplications apps: [App], exceptingWindows windows: [SCWindow]) {
            selection = windows.map(\.windowID)
            exclusion = apps.first?.name
        }
    }

    static func check(_ t: TestSuite) {
        let own = App(processID: 7, name: "owner")
        let foreign = App(processID: 8, name: "other")
        var content = SCShareableContent(windows: [own, foreign, own, nil, own].enumerated().map {
            SCWindow(windowID: UInt32($0.offset), owningApplication: $0.element)
        }, displays: [.init(displayID: 1)], applications: [foreign])
        func select(_ window: CGWindowID?, display: CGDirectDisplayID = 1) -> SCContentFilter? {
            let region = RecorderSupport.Region(displayID: display, windowID: window, pixelRect: .zero,
                                                anchorRect: .zero, scale: 1)
            return filter(for: region, in: content, excluding: [0, 0, 1])
        }
        t.expect(select(1, display: 9)?.selection == [1], "a direct window takes precedence over display filters")
        let fallback = select(99)
        t.expect(fallback?.exclusion == "owner" && fallback?.selection == [2, 4],
                 "a missing target falls back to display capture using even a protected window's owner")
        content.applications.append(App(processID: 7, name: "listed"))
        t.expect(select(nil)?.exclusion == "listed" && select(nil, display: 9) == nil,
                 "prefer the listed application and require the requested display")
        content.windows = []
        content.applications = [foreign]
        t.expect(select(nil) == nil, "refuse display capture without an app exclusion")
    }
}

final class Tap {
    final class Watch { var stopped = false; func stop() { stopped = true } }
    static var objects = [Int]()
    static var destroyed = [Int]()
    static func processObjects(for pid: Int, excluding own: Int) -> [Int] { objects }
    static func destroy(aggregateID: Int, ioProc: Int?, tapID: Int) { destroyed.append(tapID) }
    let pid: Int? = 4, ownProcess = 5
    var clock: Int?
    var stopped = false, awaitingApp = true, allowed = true
    var tapped = [Int](), aggregateID = 0, tapID = 0
    var levelWatch: Watch?
    var onReaderLost: (() -> Void)?
    var steps = [String]()
    @available(macOS 14.4, *)
    func buildTap(around current: [Int]) -> Bool {
        steps.append("build")
        guard allowed else { return false }
        tapped = current
        tapID = 21
        return true
    }
    func followProcesses() { levelWatch = Watch(); steps.append("follow") }
    func buildPipeline() { aggregateID = 22; steps.append("start") }
    func teardownPipeline() { aggregateID = 0; steps.append("stop") }

    func check(_ t: TestSuite) {
        guard #available(macOS 14.4, *) else { return }
        var losses = 0
        onReaderLost = { losses += 1 }
        func update(_ list: [Int]) {
            Self.objects = list
            rebuildTapIfProcessesChanged()
        }
        update([1])
        clock = 1
        update([])
        t.expect(awaitingApp && steps.isEmpty, "wait for both clock and first process")
        update([1, 2])
        update([2, 1])
        update([])
        t.expect(!awaitingApp && steps == ["build", "follow", "start"], "empty or reordered processes keep the tap")
        let watch = levelWatch
        update([2])
        t.expect(steps.suffix(4) == ["stop", "build", "follow", "start"] && watch?.stopped == true
                 && Self.destroyed == [21] && tapped == [2] && losses == 0,
                 "replacement retires the previous watch before starting the changed process set")
        let replacement = levelWatch
        allowed = false
        update([3])
        update([4])
        t.expect(steps.suffix(2) == ["stop", "build"] && replacement?.stopped == true && levelWatch == nil
                 && Self.destroyed == [21, 21] && tapID == 0 && losses == 1,
                 "failed replacement retires the old tap and level watch once")
    }
}

func waitUntil(_ ready: () -> Bool) -> Bool {
    let limit = Date(timeIntervalSinceNow: 3)
    while !ready() && Date() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
    return ready()
}

struct RecorderSession {
    let isAudioOnly: Bool
    func stop() async -> Bool { true }
}

final class Stop {
    var session: RecorderSession?
    var isFinishing = false, isPreparingRecording = false, isRecording = false
    let pendingAudioWork = DispatchGroup()
    var events = [String]()
    func invalidatePendingStart() { events.append("invalidate") }
    func endRecordingSurfaces() { isRecording = false; events.append("close") }
    func finishStop(_ session: RecorderSession, written: Bool, cancelsAudioStartup: Bool, reason: String?) {
        precondition(Thread.isMainThread && written && reason == "test")
        precondition((pendingAudioWork.wait(timeout: .now()) == .timedOut) == session.isAudioOnly)
        events.append(cancelsAudioStartup ? "cancel" : "finish")
    }

    static func check(_ t: TestSuite) {
        let pending = Stop()
        pending.isPreparingRecording = true
        pending.stop()
        t.expect(pending.events == ["invalidate"], "stop cancels a pending writer")
        for (audio, recording, interrupted, result) in [(true, false, false, "cancel"),
            (true, true, false, "finish"), (true, false, true, "finish"), (false, false, false, "finish")] {
            let service = Stop()
            service.session = RecorderSession(isAudioOnly: audio)
            service.isRecording = recording
            service.stop(reason: "test", interrupted: interrupted)
            service.stop()
            t.expect(waitUntil { service.events.count == 3 } && service.events == ["invalidate", "close", result]
                     && service.pendingAudioWork.wait(timeout: .now()) == .success,
                     "single stop completion for audio=\(audio) active=\(recording) interrupted=\(interrupted)")
        }
    }
}

final class Jobs {
    let lock = NSLock()
    let queue = DispatchQueue(label: "record.tests")
    var workspace: MediaWorkspaceSelection?
    var operationID: UUID?
    private var token: MediaCancellationToken?
    var state: MediaServiceState = .idle
    var activeProcess: Int?, activeVisionRequest: Int?

    func check(_ t: TestSuite) {
        let owner = MediaWorkspaceSelection(), other = MediaWorkspaceSelection()
        run(.gifMaker, workspace: owner) { _, token in
            token.cancel()
            throw MediaFailureBox(.unsupported)
        }
        run(.textExtractor, workspace: other) { _, _ in t.expect(false, "duplicate job ran") }
        t.expect(owner.state == .running(progress: 0, message: MediaTool.gifMaker.rawValue)
                 && other.state == .idle, "duplicate request cannot replace the running workspace")
        t.expect(waitUntil { owner.state == .failed(.unsupported) } && operationID == nil,
                 "typed errors keep their meaning and release the slot")
        run(.textExtractor, workspace: other) { _, token in
            token.cancel()
            throw CancellationError()
        }
        t.expect(waitUntil { other.state == .cancelled } && owner.state == .failed(.unsupported),
                 "untyped errors consult the current cancellation token")
        run(.videoCompressor, workspace: owner) { _, _ in
            throw NSError(domain: "Synthetic", code: 1, userInfo: [NSLocalizedDescriptionKey: "test failure"])
        }
        t.expect(waitUntil { owner.state == .failed(.failed("test failure")) },
                 "uncancelled errors preserve the localised message")
        let asset = AVMutableComposition()
        let token = MediaCancellationToken()
        do {
            _ = try loadVideoMetadata(from: AVMutableComposition(), includeGeometry: false, token: token)
            t.expect(false, "duration-only reads still require video")
        } catch { t.expect((error as? MediaFailureBox)?.failure == .noVideoTrack, "missing track error") }
        let video = asset.addMutableTrack(withMediaType: .video, preferredTrackID: 10)
        let transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 80, ty: 0)
        video?.preferredTransform = transform
        do {
            // Empty ranges alone need not extend a composition's reported duration.
            let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!)
                .appendingPathComponent("silence.caf")
            do {
                let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
                let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000)!
                pcm.frameLength = pcm.frameCapacity
                pcm.floatChannelData![0].update(repeating: 0, count: Int(pcm.frameLength))
                try AVAudioFile(forWriting: url, settings: format.settings).write(from: pcm)
            }
            let span = CMTimeRange(start: .zero, duration: CMTime(seconds: 2, preferredTimescale: 30))
            try asset.insertTimeRange(span, of: AVURLAsset(url: url), at: .zero)
            let brief = try loadVideoMetadata(from: asset, includeGeometry: false, token: token)
            let full = try loadVideoMetadata(from: asset, includeGeometry: true, token: token)
            t.expect(brief.duration == 2 && brief.displaySize == .zero && brief.geometry == nil,
                     "trim requests load duration alone")
            t.expect(full.duration == 2 && full.geometry?.videoTrack === video
                     && full.geometry?.preferredTransform == transform && full.geometry?.audioTracks.count == 1,
                     "geometry requests retain the selected video and all audio tracks")
        } catch { t.expect(false, "synthetic composition failed: \(error)") }
        token.cancel()
        do {
            _ = try loadVideoMetadata(from: asset, includeGeometry: true, token: token)
            t.expect(false, "cancelled metadata escaped the async bridge")
        } catch { t.expect((error as? MediaFailureBox)?.failure == .cancelled, "metadata honours cancellation") }
    }
}

extension View { func panelCard() -> some View { self } }
@MainActor struct Card {
    struct Strings {
        let mediaCompleted = "Done", mediaOpenInFinder = "Show", mediaCopyText = "Copy", mediaRunAgain = "Run"
        let mediaEmptyText = "Empty", mediaResultSavedFormat = "%@", mediaResultSizeFormat = "%@ to %@"
        let mediaResultGrewCaption = "Larger", copySummary = "Copy summary"
        let batchPartialFormat = "%d / %d", batchSavedFormat = "%d", batchSummaryHeaderFormat = "%d / %d"
        let batchSummaryItemFormat = "%@ to %@", savedBytesFormat = "Saved %@", grewBytesFormat = "Grew %@"
    }
    struct Localization { let s = Strings() }
    let l10n = Localization(), imageText = Strings(), workspace = MediaWorkspaceSelection()
    let compact = true, serviceIsRunning = false
    final class Preview { var errors = [MediaFailure]() }
    let preview = Preview()
    func message(for error: MediaFailure) -> String { preview.errors.append(error); return "failed" }
    func copy(_ text: String) { fatalError() }
    func run() { fatalError() }
    func check(_ t: TestSuite) {
        let input = URL(fileURLWithPath: "/fixture/input")
        let file = URL(fileURLWithPath: "/fixture/output")
        let failures: [MediaFailure?] = [.unsupported, nil, .sameOutput, .noInput, .imageTooLarge]
        let items = failures.map { MediaImageBatchItemResult(inputURL: input, outputURL: $0 == nil ? file : nil,
                                                           originalBytes: 1, outputBytes: 2, failure: $0) }
        let result = MediaResult(tool: .imageCompressor, inputURL: input, outputURL: file,
                                 originalBytes: 1, outputBytes: 2, elapsed: 1, text: nil, imageBatchItems: items)
        _ = resultCard(result)
        t.expect(preview.errors == [.unsupported, .sameOutput, .noInput], "only first three failures formatted in input order")
    }
}

@main enum RecordChecks {
    @MainActor static func main() {
        let suite = TestSuite()
        OrbitRecordRegressionTests.run(suite)
        Capture.check(suite)
        Tap().check(suite)
        Stop.check(suite)
        Jobs().check(suite)
        Card().check(suite)
        suite.finish()
    }
}
