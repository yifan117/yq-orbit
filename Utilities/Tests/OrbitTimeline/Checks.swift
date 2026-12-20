// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

let suite = TestSuite()
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
OrbitTimelineSlotTests.run(suite)

func drain(until complete: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 5)
    while !complete() && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
    suite.expect(complete(), "asynchronous operation completed")
}

extension Cursor {
    static func check() {
        let pixels = Array(UInt8(0)..<UInt8(48))
        func shape(_ rows: Int, stride: Int = 12) -> Shape? {
            makeShape(pixels, bytesPerRow: stride, rect: CGRect(x: 0, y: 0, width: 2, height: rows),
                      hotSpot: CGPoint(x: -1, y: 7))
        }
        let first = shape(6)
        suite.expect(first?.size == CGSize(width: 2, height: 2) && first?.hotSpot == CGPoint(x: -1, y: 2),
                     "animated cursor uses the first square and caps the hotspot only from above")
        suite.expect(first?.image.dataProvider?.data as Data? == Data(pixels.prefix(24)),
                     "the first frame keeps row order and padding")
        suite.expect(shape(3)?.image.height == 3 && shape(5) == nil && shape(0) == nil
                     && shape(1, stride: 7) == nil, "preserve non-strip heights and reject incomplete pixels")
    }
}
Cursor.check()

let staged = root.appendingPathComponent("staged"), final = root.appendingPathComponent("movie")
for data in [Data([1]), Data([2])] {
    try data.write(to: staged)
    suite.expect(RecorderSupport.commitExport(from: staged, to: final)
                 && (try? Data(contentsOf: final)) == data && !FileManager.default.fileExists(atPath: staged.path),
                 "install and replace consume the finished file")
}
suite.expect(!RecorderSupport.commitExport(from: staged, to: final) && (try? Data(contentsOf: final)) == Data([2]),
             "failed replacement preserves existing contents")

extension Copies {
    func check() throws {
        let url = copyDestination(fileExtension: "gif")!
        suite.expect(url.path == root.appendingPathComponent("fixture/Copied Recordings/clip.gif").path,
                     "copy path belongs to the application cache")
        let expired = url.deletingLastPathComponent().appendingPathComponent("old")
        try Data().write(to: expired)
        try Data().write(to: url)
        try Foundation.FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                                         ofItemAtPath: expired.path)
        copyGIFAndDelete(true)
        suite.expect(destination?.lastPathComponent == "clip 2.gif" && isExporting
                     && !Foundation.FileManager.default.fileExists(atPath: expired.path),
                     "prune old copies while preserving the latest clipboard file")
        clipboardPublication?.cancel()
        GeneralPasteboardAccess.shared.pending?()
        suite.expect(results.isEmpty && RecorderGIFClipboard.attempts == 0, "cancel before decoding")
        isExporting = false
        copyGIFAndDelete(false)
        GeneralPasteboardAccess.shared.pending?()
        suite.expect(results == [true, false] && !isExporting, "publish once and preserve delete intent")
    }
}
try Copies().check()

extension Editor {
    func check() {
        let lanes: [RecorderZoomLane.Kind] = [.zoom, .text, .image, .blur]
        for kind in lanes {
            cutSelection = 0...1
            let id = UUID()
            selectLaneItem(kind, id: id)
            suite.expect(cutSelection == nil && laneSelection(kind) == id
                         && lanes.compactMap(laneSelection) == [id], "lane selection is exclusive")
        }
        isPickingBlurArea = true
        cutSelection = 1...2
        selectLaneItem(.image, id: nil)
        suite.expect(isPickingBlurArea && selectedBlurID != nil && cutSelection != nil, "local deselection")
        selectedZoomID = UUID()
        suppressUndo = true
        documentDidChange(from: document)
        suite.expect(!isPickingBlurArea && selectedZoomID == nil && selectedBlurID == nil
                     && undoStack.isEmpty && events.isEmpty, "suppressed changes still end stale picks")
        suppressUndo = false
        for (changes, result) in [(["time", "audio", "picture"], "composition"),
                                  (["audio", "picture"], "mix"), (["picture"], "preview")] {
            let old = document
            document.changes = Set(changes)
            redoStack = [old]
            documentDidChange(from: old)
            suite.expect(undoStack.last == old && redoStack.isEmpty && events == ["persist", result],
                         "persist before the highest-priority refresh")
            events.removeAll()
        }
        savePreset(named: "  ")
        suite.expect(!isUpdatingPreset, "ignore blank names")
        document.images = ["original"]
        savePreset(named: " test \n")
        document.images = ["later"]
        savePreset(named: "busy")
        drain { !isUpdatingPreset }
        suite.expect(events == ["load", "test", "copy-original"], "snapshot survives edits and a busy request")
        canSave = false
        savePreset(named: "fail")
        drain { !isUpdatingPreset }
        suite.expect(RecorderPresetImageStore.removed == [["copy-later"]] && events.last == "failed",
                     "failed persistence rolls back only the uncommitted copies")
        RecorderPresetImageStore.fail = true
        events = []
        savePreset(named: "capture")
        drain { !isUpdatingPreset }
        suite.expect(events == ["failed"], "capture failure skips preset persistence")
    }
}
Editor().check()

extension Stage {
    func check() {
        model.selectedBlurID = UUID()
        model.selectedZoomID = UUID()
        model.isAimingZoom = true
        handleStageTap()
        model.isAimingZoom = false
        model.isPickingBlurArea = true
        handleStageTap()
        suite.expect(model.selectedZoomID != nil && model.events.isEmpty, "picker taps stay in the picker")
        model.isPickingBlurArea = false
        handleStageTap()
        suite.expect(model.selectedZoomID == nil && model.selectedBlurID != nil, "release zoom first")
        handleStageTap()
        handleStageTap()
        suite.expect(model.selectedBlurID == nil && model.events == ["play"], "release blur before playing")
    }
}
Stage(model: Editor()).check()

extension Service {
    func check() {
        let clock = ClockHost.Clock.main
        tickCountdown(region: 7, generation: 1)
        let lateCancel = QuickToolHUD.cancel
        clock.advance()
        clock.advance()
        lateCancel?()
        suite.expect(starts == [7] && QuickToolHUD.ticks == [2, 1, 0] && pendingStartGeneration == 1,
                     "expire once and ignore late HUD taps")
        pendingStartGeneration = 2
        countdownRemaining = 1
        tickCountdown(region: 8, generation: 2)
        lateCancel?()
        suite.expect(countdown != nil, "a stale cancel cannot withdraw the next request")
        AppFeature.available = false
        clock.advance()
        suite.expect(starts == [7] && countdown == nil && pendingStartGeneration == 3,
                     "lost authorization invalidates the live countdown")

        for fail in [false, true] {
            updateAudioFile({
                if fail { throw CancellationError() }
            }) { saved in
                suite.expect(Thread.isMainThread && self.pendingAudioWork.wait(timeout: .now()) == .timedOut,
                             "the lease covers completion on the main thread")
                self.results.append(String(saved))
            }
            drain { pendingAudioWork.wait(timeout: .now()) == .success }
        }
        updateAudioFile({}) { _ in fatalError("delivery during termination") }
        isTerminating = true
        drain { pendingAudioWork.wait(timeout: .now()) == .success }
        suite.expect(results == ["true", "refresh", "false", "refresh"], "refresh after each delivered result")
    }
}
Service().check()

let stream = Stream()
let source = Stream.SCStream()
stream.stream = source
func emit(_ type: Stream.SCStreamOutputType, _ buffer: Stream.CMSampleBuffer = .init()) {
    stream.stream(source, didOutputSampleBuffer: buffer, of: type)
}
emit(.audio)
_ = stream.lifecycle.beginStart()
stream.stream(Stream.SCStream(), didOutputSampleBuffer: .init(), of: .audio)
emit(.screen)
emit(.other)
emit(.audio, .init(valid: false))
emit(.audio, .init(convertible: false))
emit(.audio)
emit(.screen, .init(pixels: true))
source.synchronizationClock = nil
emit(.audio)
source.synchronizationClock = 7
stream.lifecycle.stop()
emit(.audio)
suite.expect(stream.kinds == [.systemAudio, .video], "only active, convertible audio and pixel frames reach the host clock")

let mic = Mic()
var micDone = false
Task { @MainActor in
    let refused = await mic.start(synchronizingTo: 1)
    suite.expect(!refused && mic.targetClock == nil && mic.session.events == ["begin", "commit"],
                 "a rejected output leaves a balanced, empty session")
    mic.session.accepts = true
    let started = await mic.start(synchronizingTo: 2)
    let repeated = await mic.start(synchronizingTo: 3)
    suite.expect(started && repeated && mic.targetClock == 3 && mic.observers.count == 2
                 && mic.session.events == ["begin", "commit", "begin", "input", "output", "delegate",
                                           "commit", "start", "start"], "retry once and reuse configuration")
    let settings = mic.session.output?.audioSettings
    suite.expect(settings?[AVLinearPCMBitDepthKey] as? Int == 32
                 && settings?[AVLinearPCMIsFloatKey] as? Bool == true
                 && settings?[AVLinearPCMIsNonInterleaved] as? Bool == false
                 && settings?[AVSampleRateKey] == nil, "interleaved float PCM keeps the device rate")
    var interruptions = 0
    mic.onUnavailable = { interruptions += 1 }
    func interrupt() {
        Mic.NotificationCenter.default.post(name: Mic.AVCaptureSession.wasInterruptedNotification, object: mic.session)
    }
    interrupt()
    await mic.stop()
    interrupt()
    suite.expect(interruptions == 1 && mic.observers.isEmpty, "one interruption callback until stopped")
    micDone = true
}
drain { micDone }

typealias HAL = Routes.RouteHAL
HAL.devices = [HAL.input: 1, HAL.output: 2]
HAL.changeOnRegistration = HAL.input
var changes = 0
let watch = Routes.RecorderAudioDeviceWatch.start(microphone: true, systemAudio: true) {
    suite.expect(Thread.isMainThread, "device changes arrive on main")
    changes += 1
}
let listeners = HAL.listeners
HAL.devices[HAL.output] = 0
listeners[HAL.output]?.notify()
var delivered = false
DispatchQueue.main.async { delivered = true }
drain { delivered }
suite.expect(changes == 1 && listeners.count == 2, "registration race and subsequent disconnect share one callback")
watch?.stop()
listeners[HAL.input]?.queue.sync {}
suite.expect(HAL.listeners.isEmpty, "stop removes both listeners")
suite.finish()
