// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Separate stream configuration from startup and share cancellation cleanup.

import AVFoundation
import AppKit
import CoreAudio
import ScreenCaptureKit

/// Why a recording could not start, or why one ended on its own. Kept
/// separate from the system error so the surfaces have one small thing to
/// switch over instead of a numeric table.
enum RecorderFailure: Equatable {
    case permissionDenied
    case noContent
    case streamFailed
    case writerFailed
    case microphoneUnavailable
    case audioDeviceChanged
    case noMedia
    case diskFull
}

protocol RecorderCaptureEngineDelegate: AnyObject {
    /// Called on the engine's own serial queue, never on the main thread.
    func captureEngine(_ engine: RecorderCaptureEngine,
                       didOutput sampleBuffer: CMSampleBuffer,
                       of kind: RecorderCaptureEngine.Kind)
    /// The stream ended without being asked to. Delivered on the main thread.
    func captureEngine(_ engine: RecorderCaptureEngine, didStopWith failure: RecorderFailure)
}

/// Owns the ScreenCaptureKit stream and nothing else: it acquires pixels and
/// system audio and maps their timestamps to the host clock. No compositing happens here,
/// because everything the editor can change has to stay changeable after the
/// recording ends.
final class RecorderCaptureEngine: NSObject {

    enum Kind {
        case video
        case systemAudio
        case microphone
    }

    weak var delegate: RecorderCaptureEngineDelegate?

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.recorder.capture",
                                      qos: .userInitiated)
    private let lifecycleLock = NSLock()
    private var lifecycle = RecorderCaptureLifecycle()
    private var stream: SCStream?

    /// True while pixels are being delivered. Read from the main thread.
    var isRunning: Bool {
        lifecycleLock.withLock { lifecycle.isRunning }
    }

    // MARK: - Lifecycle

    /// Builds the filter and starts the stream. Existing ordinary YQUtilities
    /// windows remain recordable, while new app chrome stays excluded.
    func start(region: RecorderSupport.Region?,
               frameRate: Int,
               capturesSystemAudio: Bool,
               excludedWindowNumbers: [Int],
               willStartCapture: (CMTime) -> Void,
               isCancelled: @escaping () -> Bool) async -> RecorderFailure? {
        guard lifecycleLock.withLock({ self.stream == nil }), !isCancelled() else {
            return .streamFailed
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
        } catch {
            return Self.failure(for: error)
        }
        guard !isCancelled() else { return .streamFailed }

        // Keep the call and optional binding as separate type-checking targets.
        // Older Swift compilers otherwise crash in their constraint walker when
        // this expression sits inside the larger async start routine.
        let preparedFilter: SCContentFilter?
        if let region {
            preparedFilter = Self.filter(for: region, in: content, excluding: excludedWindowNumbers)
        } else {
            preparedFilter = content.displays.first.map {
                SCContentFilter(display: $0, excludingWindows: [])
            }
        }
        guard let filter = preparedFilter else { return .noContent }

        let configuration = Self.configuration(for: region, frameRate: frameRate, capturesSystemAudio: capturesSystemAudio)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        var outputs: [SCStreamOutputType] = []
        if region != nil { outputs.append(.screen) }
        if capturesSystemAudio { outputs.append(.audio) }
        do {
            for type in outputs { try stream.addStreamOutput(self, type: type, sampleHandlerQueue: queue) }
            guard !isCancelled(), reserve(stream) else { return .streamFailed }
            willStartCapture(CMClockGetTime(CMClockGetHostTimeClock()))
            try await stream.startCapture()
        } catch {
            let failure = Self.failure(for: error)
            await abandon(stream)
            return failure
        }
        guard !isCancelled() else {
            await abandon(stream)
            return .streamFailed
        }
        let running = lifecycleLock.withLock { self.stream === stream && lifecycle.didStart() }
        if running { return nil }
        await drain(stream)
        return .streamFailed
    }

    private func reserve(_ candidate: SCStream) -> Bool {
        lifecycleLock.withLock {
            guard stream == nil, lifecycle.beginStart() else { return false }
            stream = candidate
            return true
        }
    }

    private func abandon(_ candidate: SCStream) async {
        lifecycleLock.withLock {
            lifecycle.stop()
            if stream === candidate { stream = nil }
        }
        await drain(candidate)
    }

    func stop() async {
        let active = lifecycleLock.withLock { () -> SCStream? in
            lifecycle.stop()
            defer { stream = nil }
            return stream
        }
        await drain(active)
    }

    private func drain(_ active: SCStream?) async {
        try? await active?.stopCapture()
        // A callback already admitted by the lifecycle must reach the
        // writer before the session enqueues its final barrier.
        queue.sync {}
    }

    private static func configuration(for region: RecorderSupport.Region?, frameRate: Int,
                                      capturesSystemAudio: Bool) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        if let region {
            configuration.width = Int(region.pixelRect.width)
            configuration.height = Int(region.pixelRect.height)
            configuration.minimumFrameInterval = CMTime(value: 1,
                                                        timescale: CMTimeScale(frameRate))
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB
            // An independent window keeps the output dimensions chosen when the
            // recording starts. Scaling it into that output makes later window
            // resizes follow the recording instead of leaving an empty frame.
            configuration.scalesToFit = region.windowID != nil
            configuration.preservesAspectRatio = true
            configuration.captureResolution = .best
            // The pointer is drawn by us afterwards, from the track the sampler
            // keeps, so it can be smoothed and pressed. Leaving the system one in
            // the frame would put two pointers in the video.
            configuration.showsCursor = false
            configuration.shouldBeOpaque = true
            // Shadows belong to the desktop, not to the thing being recorded, and
            // they would be baked into the frame the background is drawn behind.
            configuration.ignoreShadowsDisplay = true
            configuration.ignoreShadowsSingleWindow = true
            if region.windowID == nil {
                configuration.sourceRect = region.displayPointRect
            }
        } else {
            // A legitimate display filter, but no screen output or video encoder.
            configuration.width = 2
            configuration.height = 2
            configuration.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
            configuration.showsCursor = false
        }
        if capturesSystemAudio {
            configuration.capturesAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
            // A HUD of ours making a sound has no business in the recording.
            configuration.excludesCurrentProcessAudio = true
        }

        return configuration
    }

    // MARK: - Filter

    private static func filter(for region: RecorderSupport.Region,
                               in content: SCShareableContent,
                               excluding windowNumbers: [Int]) -> SCContentFilter? {
        let windows = content.windows
        if let target = region.windowID, let match = windows.first(where: { $0.windowID == target }) {
            return SCContentFilter(desktopIndependentWindow: match)
        }

        // Display capture excludes the whole app, including future overlays. Admit
        // only ordinary windows present in this snapshot, in their original order.
        guard let display = content.displays.first(where: { $0.displayID == region.displayID }) else {
            return nil
        }
        let pid = NSRunningApplication.current.processIdentifier
        let protected = Set(windowNumbers.lazy.map { CGWindowID($0) })
        var application = content.applications.first { $0.processID == pid }
        var exceptions: [SCWindow] = []
        for window in windows {
            guard let owner = window.owningApplication, owner.processID == pid else { continue }
            if application == nil { application = owner }
            if !protected.contains(window.windowID) { exceptions.append(window) }
        }
        guard let application else { return nil }
        return SCContentFilter(display: display, excludingApplications: [application],
                               exceptingWindows: exceptions)
    }

    private static func failure(for error: Error) -> RecorderFailure {
        let nsError = error as NSError
        guard nsError.domain == SCStreamErrorDomain,
              let code = SCStreamError.Code(rawValue: nsError.code)
        else { return .streamFailed }
        switch code {
        case .userDeclined:
            return .permissionDenied
        case .noWindowList, .noDisplayList, .noCaptureSource:
            return .noContent
        default:
            return .streamFailed
        }
    }
}

/// Audio-only takes follow the defaults that supplied their selected tracks.
/// This also covers ScreenCaptureKit audio on systems without a process tap.
final class RecorderAudioDeviceWatch: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "com.yqsoftware.utilities.recorder.audio-devices")
    private let lock = NSLock()
    private var onChange: (() -> Void)?
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    private init(onChange: @escaping () -> Void) { self.onChange = onChange }

    static func start(microphone: Bool, systemAudio: Bool, onChange: @escaping () -> Void) -> RecorderAudioDeviceWatch? {
        let watch = RecorderAudioDeviceWatch(onChange: onChange)
        if microphone && !watch.observe(kAudioHardwarePropertyDefaultInputDevice) { return nil }
        if systemAudio && !watch.observe(kAudioHardwarePropertyDefaultOutputDevice) { return nil }
        return watch
    }

    private func observe(_ selector: AudioObjectPropertySelector) -> Bool {
        let address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        func device() -> AudioObjectID? {
            var property = address
            var id = AudioObjectID(0)
            var size = UInt32(MemoryLayout.size(ofValue: id))
            return AudioObjectGetPropertyData(system, &property, 0, nil, &size, &id) == noErr ? id : nil
        }
        guard let original = device() else { return false }
        let check = { [weak self] in
            guard let current = device(), current != original else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let callback = self.lock.withLock {
                    defer { self.onChange = nil }
                    return self.onChange
                }
                callback?()
            }
        }
        let listener: AudioObjectPropertyListenerBlock = { _, _ in check() }
        var property = address
        guard AudioObjectAddPropertyListenerBlock(system, &property, Self.queue, listener) == noErr else { return false }
        listeners.append((address, listener))
        // The default could have changed between the baseline and registration.
        check()
        return true
    }

    func stop() {
        let removed = lock.withLock {
            onChange = nil
            defer { listeners.removeAll() }
            return listeners
        }
        guard !removed.isEmpty else { return }
        // A stalled HAL should never hold up finalizing the recording.
        Self.queue.async {
            for (var address, listener) in removed {
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address,
                                                       Self.queue, listener)
            }
        }
    }

    deinit { stop() }
}

/// Captures the default microphone only while a recording asks for it. Its
/// sample timestamps are converted onto the recording's host clock before the
/// writer sees them, so system sound, voice and picture keep one timeline.
final class RecorderMicrophoneCapture: NSObject,
                                       AVCaptureAudioDataOutputSampleBufferDelegate,
                                       @unchecked Sendable {
    var onSample: ((CMSampleBuffer) -> Void)?
    /// Runtime failures stop an audio-only take instead of silently dropping voice.
    var onUnavailable: (() -> Void)?

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.recorder.microphone",
                                      qos: .userInitiated)
    private let session = AVCaptureSession()
    private var targetClock: CMClock?
    private var configured = false
    private var observers: [NSObjectProtocol] = []

    func start(synchronizingTo clock: CMClock) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard configureIfNeeded() else {
                    continuation.resume(returning: false)
                    return
                }
                targetClock = clock
                if observers.isEmpty {
                    for name in [AVCaptureSession.runtimeErrorNotification,
                                 AVCaptureSession.wasInterruptedNotification] {
                        observers.append(NotificationCenter.default.addObserver(
                            forName: name, object: session, queue: .main) { [weak self] _ in
                                self?.onUnavailable?()
                            })
                    }
                }
                session.startRunning()
                continuation.resume(returning: session.isRunning)
            }
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                observers.forEach(NotificationCenter.default.removeObserver)
                observers.removeAll()
                if session.isRunning { session.stopRunning() }
                targetClock = nil
                continuation.resume()
            }
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private func configureIfNeeded() -> Bool {
        if configured { return true }
        guard let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device)
        else { return false }

        let output = AVCaptureAudioDataOutput()
        // USB microphones can expose integer PCM while the audio system runs
        // in Float32. Request one representation before handing samples off,
        // leaving the device's sample rate and channel layout intact.
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        configured = true
        return true
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let sourceClock = session.synchronizationClock,
              let targetClock,
              CMSampleBufferIsValid(sampleBuffer)
        else { return }
        guard let synchronized = RecorderSampleTiming.converted(sampleBuffer,
            from: sourceClock, to: targetClock)
        else { return }
        onSample?(synchronized)
    }

}

// MARK: - Stream callbacks

extension RecorderCaptureEngine: SCStreamOutput {
    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard lifecycleLock.withLock({
            lifecycle.acceptsSamples && self.stream === stream
        }),
              CMSampleBufferIsValid(sampleBuffer),
              let clock = stream.synchronizationClock else { return }
        let kind: Kind
        switch type {
        case .screen:
            guard Self.carriesPixels(sampleBuffer) else { return }
            kind = .video
        case .audio:
            kind = .systemAudio
        default:
            return
        }
        guard let synchronized = RecorderSampleTiming.converted(sampleBuffer,
            from: clock, to: CMClockGetHostTimeClock()) else { return }
        delegate?.captureEngine(self, didOutput: synchronized, of: kind)
    }

    /// A screen buffer only counts when the display actually changed and the
    /// buffer really carries an image. Appending an idle or blank frame would
    /// fault the writer, and the recording is written at a variable rate on
    /// purpose, so a still screen costs nothing.
    private static func carriesPixels(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return false }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let raw = attachments.first?[.status] as? Int,
            let status = SCFrameStatus(rawValue: raw)
        else { return false }
        return status == .complete || status == .started
    }
}

extension RecorderCaptureEngine: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let shouldReport = lifecycleLock.withLock { () -> Bool in
            guard lifecycle.acceptsSamples, self.stream === stream else { return false }
            lifecycle.stop()
            self.stream = nil
            return true
        }
        guard shouldReport else { return }
        let failure = Self.failure(for: error)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.captureEngine(self, didStopWith: failure)
        }
    }
}
