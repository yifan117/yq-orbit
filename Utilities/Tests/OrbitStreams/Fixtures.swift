// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AVFoundation
import ScreenCaptureKit

// Step through a worker pass and its main queue reply independently.
final class Tasks {
    static let main = Tasks(), worker = Tasks()
    static func global(qos: DispatchQoS.QoSClass) -> Tasks {
        precondition(qos == .utility)
        return worker
    }
    var pending = [() -> Void]()
    func async(_ task: @escaping () -> Void) { pending.append(task) }
    func drain() {
        while !pending.isEmpty { pending.removeFirst()() }
    }
}

final class Engine {
    typealias DispatchQueue = Tasks
    final class SCStream {}
    let lifecycleLock = NSLock()
    var lifecycle = RecorderCaptureLifecycle()
    var stream: SCStream?
    var delegate: Engine? { self }
    var failures = [RecorderFailure]()
    func captureEngine(_ engine: Engine, didStopWith reason: RecorderFailure) {
        precondition(engine === self && stream == nil && !lifecycle.acceptsSamples)
        failures.append(reason)
    }
}

final class Mic: @unchecked Sendable {
    enum NotificationCenter { static let `default` = Foundation.NotificationCenter() }
    let queue = DispatchQueue(label: "test.mic")
    var targetClock: Int? = 1
    var observers = [NSObjectProtocol]()
    var session: Mic { self }
    var isRunning = true
    var stops = 0
    func stopRunning() {
        dispatchPrecondition(condition: .onQueue(queue))
        precondition(observers.isEmpty)
        NotificationCenter.default.post(name: .init("failure"), object: nil)
        stops += 1
        isRunning = false
    }
}

enum MixerRender {}

final class Tap: @unchecked Sendable {
    typealias CMClock = Int
    typealias AudioDeviceIOProcID = Int
    static var processes = [AudioObjectID]()
    static var own: AudioObjectID? = 9
    static var device: String? = "speaker"
    static var rate = 48_000.0
    static let teardownQueue = Tasks()
    static var destroyed = [String]()
    static func processObject(for pid: pid_t) -> AudioObjectID? { own }
    static func processObjects(for pid: pid_t, excluding own: AudioObjectID) -> [AudioObjectID] {
        precondition(pid == 42 && own == 9)
        return processes
    }
    static func hostDeviceUID() -> String? { device }
    static func nominalSampleRate(of device: AudioObjectID) -> Double { rate }
    static func AudioDeviceDestroyIOProcID(_ device: AudioObjectID, _ proc: Int) {
        destroyed.append("io \(proc) on \(device)")
    }
    static func AudioHardwareDestroyAggregateDevice(_ id: AudioObjectID) { destroyed.append("device \(id)") }
    static func AudioHardwareDestroyProcessTap(_ id: AudioObjectID) { destroyed.append("tap \(id)") }

    let queue: DispatchQueue, pid: pid_t?, ownProcess: AudioObjectID
    var clock: Int?
    var events = [String]()
    var stopped = false, awaitingApp = false, deviceChangeReported = false
    var aggregateID: AudioObjectID = 0
    var hostDeviceUID: String?
    var sampleRate = 0.0
    var onDeviceChange: (() -> Void)?, onReaderLost: (() -> Void)?
    var buildOK = true
    func buildTap(around ids: [AudioObjectID]? = nil) -> Bool {
        events.append(ids.map { "app \($0)" } ?? "global")
        return ids != [99]
    }
    func followProcesses() { events.append("level") }
    func watchDefaultOutputDevice() { events.append("output") }
    func watchProcessList() { events.append("watch") }
    func buildPipeline() {
        dispatchPrecondition(condition: .onQueue(queue))
        events.append("build")
        aggregateID = buildOK ? 10 : 0
        hostDeviceUID = Self.device
        sampleRate = Self.rate
    }
    func teardownPipeline() {
        events.append("end")
        aggregateID = 0
    }
    // INSERT INITIALIZER
}

enum AppFeature {
    case screenRecorder
    var isAvailable: Bool { true }
}
enum DefaultsKey { case recorderFrameRate, recorderSystemAudio, recorderMicrophone }
struct UserDefaults {
    static let standard = Self()
    func integer(forKey key: DefaultsKey) -> Int { 31 }
    func bool(forKey key: DefaultsKey) -> Bool { true }
}
final class Permissions {
    static let shared = Permissions()
    var screenRecording = false, accessibility = false
    enum Grant { case granted, denied }
    var microphone = Grant.denied
    var requests = [String]()
    func requestScreenRecording() { requests.append("screen") }
    func requestAccessibility() { requests.append("accessibility") }
}
enum QuickToolHUD {
    static var messages = [String]()
    static func show(icon: String, message: String) { messages.append(message) }
}
final class RecorderTakeStore {
    struct Take {
        let id: UUID
        let videoURL = URL(fileURLWithPath: "/fixture/video.mov")
    }
    static let shared = RecorderTakeStore()
    var next: Take?
    var deleted = [UUID]()
    var bytes: Int64 = 0
    var queries = 0
    func freeBytes() -> Int64 { queries += 1; return bytes }
    func makeTake() -> Take? { defer { next = nil }; return next }
    func delete(_ take: Take) { deleted.append(take.id) }
}
final class RecorderPauseClock {}
final class RecorderWriter {
    static var replies = [(RecorderWriter?) -> Void]()
    static var clock: RecorderPauseClock?
    var cancelled = false
    func cancel() { cancelled = true }
    static func prepare(url: URL, pixelSize: CGSize, frameRate: Int, capturesSystemAudio: Bool,
                        capturesMicrophone: Bool, pauseClock: RecorderPauseClock,
                        completion: @escaping (RecorderWriter?) -> Void) {
        precondition(pixelSize.width == 64 && frameRate == 60 && capturesSystemAudio && !capturesMicrophone)
        clock = pauseClock
        replies.append(completion)
    }
}
final class RecorderSession {
    let take: RecorderTakeStore.Take
    var isPaused = false, accepts = true
    var calls = [String]()
    init(take: RecorderTakeStore.Take, region: RecorderSupport.Region, writer: RecorderWriter,
         pauseClock: RecorderPauseClock, capturesSystemAudio: Bool, capturesMicrophone: Bool) {
        precondition(pauseClock === RecorderWriter.clock && capturesSystemAudio && !capturesMicrophone)
        self.take = take
    }
    func pause(at time: Double) -> Bool { calls.append("pause"); return accepts }
    func resume(at time: Double) -> Bool { calls.append("resume"); return accepts }
    func elapsed(at time: Double) -> Double { precondition(time == 15); return 7.9 }
}
final class Indicator {
    var events = [String]()
    func hide() { events.append("hide") }
    func update(elapsed: String) { events.append(elapsed) }
    func update(paused: Bool) { events.append(paused ? "paused" : "playing") }
}
final class Service {
    typealias DispatchQueue = Tasks
    var indicator: Indicator? = Indicator()
    var session: RecorderSession?
    var isTerminating = false, isFinishing = false, isAwaitingMicrophone = false
    var isPreparingRecording = false, isRecording = false, isPaused = false, isCheckingDisk = false
    var countdown: Int?
    var pendingStartGeneration = 1, elapsedSeconds = 0, warnings = 0
    var stops = [String]()
    let strings = (recordFailed: "failed", stoppedNoSpaceHUD: "low")
    func CACurrentMediaTime() -> Double { 15 }
    func reportNoSpace() { warnings += 1 }
    func stop(reason: String) {
        precondition(!isCheckingDisk)
        stops.append(reason)
    }
    func startPreparedRecording(_ session: RecorderSession, frameRate: Int,
                                capturesSystemAudio: Bool, generation: Int) {
        precondition(!isPreparingRecording && frameRate == 60 && capturesSystemAudio)
        self.session = session
        isRecording = true
    }
}
