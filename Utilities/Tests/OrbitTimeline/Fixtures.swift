// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AVFoundation
import CoreAudio
import SwiftUI

enum Cursor {}
enum RecorderZoomLane {}
enum RecorderSupport { typealias Region = Int }
enum RecorderWriter {}
enum ClockHost {}

struct RecorderEditDocument: Equatable {
    struct Blur: Equatable { let id: UUID }
    var blurs: [Blur] = []
    var images: [String] = []
    var changes: Set<String> = []
    func affectsTiming(_ next: Self) -> Bool { next.changes.contains("time") }
    func affectsAudio(_ next: Self) -> Bool { next.changes.contains("audio") }
    func affectsPicture(_ next: Self) -> Bool { next.changes.contains("picture") }
}

struct RecorderPresetImageStore {
    static var fail = false
    static var removed: [[String]] = []
    func capture(_ images: [String]) -> [String]? {
        Self.fail ? nil : images.map { "copy-" + $0 }
    }
    func remove(_ images: [String]) { Self.removed.append(images) }
}

final class Editor {
    var selectedZoomID: UUID?, selectedBlurID: UUID?, selectedTextID: UUID?, selectedImageID: UUID?
    var cutSelection: ClosedRange<Double>?
    var isPickingBlurArea = false, isAimingZoom = false, isUpdatingPreset = false
    var document = RecorderEditDocument(), suppressUndo = false, canSave = true
    var undoStack = [RecorderEditDocument](), redoStack = [RecorderEditDocument]()
    var events = [String]()
    let player = 0
    func aim(at: CGPoint, in size: CGSize) {}
    func zoom(_ id: UUID) -> UUID? { nil }
    func endPickingBlurArea() { isPickingBlurArea = false }
    func togglePlay() { events.append("play") }
    func persist() { events.append("persist") }
    func rebuildComposition() { events.append("composition") }
    func applyAudioMix() { events.append("mix") }
    func rebuildPreview() { events.append("preview") }
    func loadEditPresets() { events.append("load") }
    func savePreset(named name: String, document: RecorderEditDocument) -> Bool {
        events += [name] + document.images
        return canSave
    }
    func reportPresetImageFailure() { events.append("failed") }
}

struct Stage {
    let model: Editor
    struct Strings { let zoomPickSpotHint = "pick" }
    let strings = Strings()
    func PlayerSurface(player: Int) -> some View { EmptyView() }
    func blurPicker(in size: CGSize) -> some View { EmptyView() }
}

enum ScreenshotSupport {
    static func fileName(prefix: String, date: Date, fileExtension: String) -> String {
        prefix + "." + fileExtension
    }
}

final class Copies {
    final class FileManager: Foundation.FileManager, @unchecked Sendable {
        static let isolated = FileManager()
        override func urls(for directory: SearchPathDirectory, in domainMask: SearchPathDomainMask) -> [URL] {
            [URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)]
        }
    }
    enum Bundle { static let main = (id: 0, bundleIdentifier: Optional("fixture")) }
    struct Strings { let fileNamePrefix = "clip", exportFailed = "failed" }
    let strings = Strings()
    enum QuickToolHUD { static func show(icon: String, message: String) { fatalError() } }
    enum Output { case gif }
    var model: Copies { self }
    var isExporting = false
    var clipboardPublication: RecorderClipboardPublication?
    var destination: URL?
    var results = [Bool]()
    func run(_ output: Output, to url: URL, rememberDestination: Bool, onSuccess: (URL) -> Void) {
        precondition(!rememberDestination)
        destination = url
        onSuccess(url)
    }
    func finishClipboardPublication(_ published: Bool, deletesRecording: Bool) {
        results += [published, deletesRecording]
    }
    final class GeneralPasteboardAccess {
        static let shared = GeneralPasteboardAccess()
        var pending: (() -> Void)?
        func async(_ work: @escaping () -> Bool, then completion: @escaping (Bool) -> Void) {
            pending = { completion(work()) }
        }
    }
    enum RecorderGIFClipboard {
        static var attempts = 0
        static func publish(fileURL: URL, shouldPublish: () -> Bool) -> Bool {
            attempts += 1
            return shouldPublish()
        }
    }
}

final class Service {
    enum AppFeature {
        case screenRecorder
        static var available = true
        var isAvailable: Bool { Self.available }
    }
    enum QuickToolHUD {
        enum Tool { case recording }
        static var cancel: (() -> Void)?
        static var ticks = [Int]()
        static func showCountdown(_ value: Int, for tool: Tool, onCancel: @escaping () -> Void) {
            ticks.append(value)
            cancel = onCancel
        }
        static func endCountdown(for tool: Tool) { ticks.append(0) }
    }
    struct Indicator { func hide() {} }
    var indicator: Indicator?
    var isAwaitingMicrophone = false, isPreparingRecording = false, isPendingAudioStart = false
    var countdown: DispatchWorkItem?
    var countdownRemaining = 2, pendingStartGeneration = 1, starts = [Int]()
    func beginRecording(region: Int, generation: Int) { starts.append(region) }
    var isTerminating = false
    let pendingAudioWork = DispatchGroup()
    var results = [String]()
    func refreshRecoverableAudio() { results.append("refresh") }
}

final class Stream {
    final class SCStream { var synchronizationClock: Int? = 7 }
    enum SCStreamOutputType { case audio, screen, other }
    struct CMSampleBuffer { var valid = true, pixels = false, convertible = true, time = 0 }
    func CMSampleBufferIsValid(_ buffer: CMSampleBuffer) -> Bool { buffer.valid }
    static func carriesPixels(_ buffer: CMSampleBuffer) -> Bool { buffer.pixels }
    func CMClockGetHostTimeClock() -> Int { 10 }
    enum RecorderSampleTiming {
        static func converted(_ buffer: CMSampleBuffer, from: Int, to: Int) -> CMSampleBuffer? {
            buffer.convertible ? CMSampleBuffer(time: to - from) : nil
        }
    }
    var lifecycle = RecorderCaptureLifecycle(), stream: SCStream?
    let lifecycleLock = NSLock()
    var delegate: Stream? { self }
    var kinds = [Kind]()
    func captureEngine(_ engine: Stream, didOutput buffer: CMSampleBuffer, of kind: Kind) {
        precondition(buffer.time == 3)
        kinds.append(kind)
    }
}

final class Mic: @unchecked Sendable {
    typealias CMClock = Int
    enum AVCaptureDevice {
        enum Media { case audio }
        static func `default`(for media: Media) -> Int? { 1 }
    }
    struct AVCaptureDeviceInput { init(device: Int) throws {} }
    final class AVCaptureAudioDataOutput {
        var audioSettings: [String: Any]?
        func setSampleBufferDelegate(_ owner: Mic, queue: DispatchQueue) {
            precondition(owner.queue === queue)
            owner.session.events.append("delegate")
        }
    }
    final class AVCaptureSession: NSObject {
        static let runtimeErrorNotification = Notification.Name("error")
        static let wasInterruptedNotification = Notification.Name("interrupt")
        var events = [String](), accepts = false, isRunning = false
        var output: AVCaptureAudioDataOutput?
        func beginConfiguration() { events.append("begin") }
        func commitConfiguration() { events.append("commit") }
        func canAddInput(_ input: AVCaptureDeviceInput) -> Bool { true }
        func canAddOutput(_ output: AVCaptureAudioDataOutput) -> Bool { accepts }
        func addInput(_ input: AVCaptureDeviceInput) { events.append("input") }
        func addOutput(_ output: AVCaptureAudioDataOutput) { self.output = output; events.append("output") }
        func startRunning() { events.append("start"); isRunning = true }
        func stopRunning() { isRunning = false }
    }
    enum NotificationCenter { static let `default` = Foundation.NotificationCenter() }
    let session = AVCaptureSession(), queue = DispatchQueue(label: "test.mic")
    var configured = false, targetClock: Int?, observers = [NSObjectProtocol]()
    var onUnavailable: (() -> Void)?
}
