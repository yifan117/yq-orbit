// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Share audio inputs and sample routing, validate PCM layout and retain timing entries.

import AVFoundation
import AppKit
import CoreMedia
import os.log
import VideoToolbox

/// Writes the master file a recording produces: the pixels exactly as they
/// were on screen, plus one track per sound source. Nothing is composited
/// here and nothing is paced here, so a screen that sits still costs almost
/// nothing and every decision about how the recording finally looks stays
/// open until the editor makes it.
///
/// Everything except `start()` and `finish()` runs on the session's serial
/// writer queue. `finish()` is only called once every source has been stopped
/// and awaited, so no buffer can still be in flight.
final class RecorderWriter {

    private static let preparationQueue = DispatchQueue(label: "com.yqsoftware.utilities.recorder.prepare",
                                                         qos: .userInitiated)
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "yqutilities",
                                    category: "recorder")

    /// Encoder discovery can wait for VideoToolbox. Keep it off the UI thread
    /// and return a fully prepared writer before any capture starts.
    static func prepare(url: URL,
                        pixelSize: CGSize,
                        audioOnly: Bool = false,
                        frameRate: Int,
                        capturesSystemAudio: Bool,
                        capturesMicrophone: Bool,
                        pauseClock: RecorderPauseClock,
                        completion: @escaping (RecorderWriter?) -> Void) {
        preparationQueue.async {
            let writer = RecorderWriter(url: url, pixelSize: pixelSize, audioOnly: audioOnly, frameRate: frameRate,
                                        capturesSystemAudio: capturesSystemAudio,
                                        capturesMicrophone: capturesMicrophone, pauseClock: pauseClock)
            if audioOnly {
                onMainRunLoop { completion(writer) }
            } else {
                DispatchQueue.main.async { completion(writer) }
            }
        }
    }

    /// Audio preparation and finalization must still reach the main thread
    /// while AppKit is waiting for a deferred termination reply.
    static func onMainRunLoop(_ work: @escaping () -> Void) {
        RunLoop.main.perform(inModes: [.default, .modalPanel]) { work() }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    enum AppendOutcome {
        case appended
        case notReady
        case dropped
    }

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput?
    private let systemAudioInput: AVAssetWriterInput?
    private let microphoneInput: AVAssetWriterInput?
    private let pauseClock: RecorderPauseClock
    private var systemAudioConverter: AVAudioConverter?
    private var microphoneConverter: AVAudioConverter?
    private let writesM4A: Bool
    private var m4aAudioEnd: CMTime = .zero

    private var lastVideoSample: CMSampleBuffer?
    private var lastVideoTime: CMTime = .zero
    private var started = false
    private var failed = false
    private var loggedInvalidAudio = false

    /// Frames actually written, so a recording that produced nothing can be
    /// reported as a failure instead of leaving an unplayable file behind.
    private(set) var videoFrameCount = 0

    private(set) var systemAudioBufferCount = 0
    private(set) var microphoneBufferCount = 0

    var didFail: Bool { failed || loggedInvalidAudio || writer.status == .failed }

    var hasRequiredMedia: Bool {
        if videoInput != nil { return videoFrameCount > 0 }
        return (systemAudioInput == nil || systemAudioBufferCount > 0)
            && (microphoneInput == nil || microphoneBufferCount > 0)
            && (systemAudioInput != nil || microphoneInput != nil)
    }

    var hasAnyMedia: Bool {
        if videoInput != nil { return videoFrameCount > 0 }
        return systemAudioBufferCount > 0 || microphoneBufferCount > 0
    }

    var url: URL { writer.outputURL }

    init?(url: URL,
          pixelSize: CGSize,
          audioOnly: Bool = false,
          frameRate: Int,
          capturesSystemAudio: Bool,
          capturesMicrophone: Bool,
          pauseClock: RecorderPauseClock) {
        guard !audioOnly || capturesSystemAudio || capturesMicrophone else { return nil }
        let container = RecorderTakeStore.AudioContainer(systemAudio: capturesSystemAudio,
                                                         microphone: capturesMicrophone)
        let writesM4A = audioOnly && container == .m4a
        guard let writer = try? AVAssetWriter(outputURL: url,
                                              fileType: writesM4A ? .m4a : .mov) else { return nil }
        // Fragmented MOV preserves recoverable media if the app is interrupted.
        // Plain M4A uses its standard AAC container metadata and finalization.
        if !writesM4A {
            writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)
        }

        var videoInput: AVAssetWriterInput?
        if !audioOnly {
            let width = Int(pixelSize.width)
            let height = Int(pixelSize.height)
            let settings = Self.videoSettings(width: width,
                                              height: height,
                                              frameRate: frameRate,
                                              codec: .hevc)
            let resolved = writer.canApply(outputSettings: settings, forMediaType: .video)
                && Self.hevcEncodes(width: width, height: height)
                ? settings
                : Self.videoSettings(width: width,
                                     height: height,
                                     frameRate: frameRate,
                                     codec: .h264)
            guard writer.canApply(outputSettings: resolved, forMediaType: .video) else { return nil }

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: resolved)
            videoInput = input
            input.expectsMediaDataInRealTime = true
            input.metadata = RecorderCaptureRate.trackMetadata(frameRate: frameRate)
            guard writer.canAdd(input) else { return nil }
            writer.add(input)
        }

        func connect(_ source: RecorderAudioSource) -> AVAssetWriterInput? {
            let channel = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings)
            channel.expectsMediaDataInRealTime = true
            if !writesM4A { channel.metadata = source.trackMetadata }
            guard writer.canAdd(channel) else { return nil }
            writer.add(channel)
            return channel
        }

        let systemAudioInput = capturesSystemAudio ? connect(.system) : nil
        let microphoneInput = capturesMicrophone ? connect(.microphone) : nil
        if audioOnly {
            guard !capturesSystemAudio || systemAudioInput != nil,
                  !capturesMicrophone || microphoneInput != nil else { return nil }
        }
        self.writer = writer
        self.writesM4A = writesM4A
        self.videoInput = videoInput
        self.systemAudioInput = systemAudioInput
        self.microphoneInput = microphoneInput
        self.pauseClock = pauseClock
    }

    // MARK: - Settings

    /// `canApply` accepts HEVC for sizes the machine's encoder then rejects on
    /// the first frame (-12902 on some Intel Macs for small frames), which
    /// fails the whole file. Encoding one blank frame is the only reliable test.
    /// `properties` are set on the encoder first, and one it does not take is
    /// a refusal too, so a writer is never handed a setting its encoder lacks.
    static func hevcEncodes(width: Int, height: Int, properties: [CFString: Any] = [:]) -> Bool {
        func encodeBlankFrame(in session: VTCompressionSession) -> Bool {
            var buffer: CVPixelBuffer?
            let allocation = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard allocation == noErr, let buffer else { return false }

            // Submission may succeed even when the encoder rejects the frame later.
            let delivered = Locked(false)
            var flags = VTEncodeInfoFlags()
            let submission = VTCompressionSessionEncodeFrame(
                session, imageBuffer: buffer, presentationTimeStamp: .zero, duration: .invalid,
                frameProperties: nil, infoFlagsOut: &flags
            ) { status, _, sample in
                delivered.set(status == noErr && sample != nil)
            }
            return submission == noErr
                && VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) == noErr
                && delivered.value
        }

        var candidate: VTCompressionSession?
        let creation = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &candidate)
        guard creation == noErr, let session = candidate else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        for (key, value) in properties {
            guard VTSessionSetProperty(session, key: key, value: value as CFTypeRef) == noErr
            else { return false }
        }
        return encodeBlankFrame(in: session)
    }

    private final class Locked: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Bool
        init(_ value: Bool) { stored = value }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return stored }
        func set(_ value: Bool) { lock.lock(); stored = value; lock.unlock() }
    }

    private static func videoSettings(width: Int,
                                      height: Int,
                                      frameRate: Int,
                                      codec: AVVideoCodecType) -> [String: Any] {
        let bitRate = RecorderSupport.averageBitRate(width: width,
                                                     height: height,
                                                     fps: frameRate,
                                                     quality: RecorderSupport.takeQuality)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: RecorderSupport.takeQuality.keyframeSeconds,
            // No reordering: screen content gains little from it and the
            // editor scrubs a file without B-frames far more smoothly.
            AVVideoAllowFrameReorderingKey: false,
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        return [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
    }

    private static let audioSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2,
        AVEncoderBitRateKey: 160_000,
    ]

    // MARK: - Writing

    func start() -> Bool {
        guard writer.startWriting() else { return false }
        return true
    }

    func beginSession(at time: CMTime) {
        guard !started, time.isNumeric, pauseClock.begin(at: time.seconds) else { return }
        writer.startSession(atSourceTime: .zero)
        started = true
    }

    @discardableResult
    func append(_ sampleBuffer: CMSampleBuffer,
                kind: RecorderCaptureEngine.Kind) -> AppendOutcome {
        guard started, !failed else { return .dropped }
        let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard presentation.isValid else { return .dropped }
        let duration = CMSampleBufferGetDuration(sampleBuffer)
        let span = duration.isValid && !duration.isIndefinite ? max(0, duration.seconds) : 0
        guard let offset = pauseClock.sampleTime(start: presentation.seconds, duration: span) else { return .dropped }
        let time = CMTime(seconds: offset, preferredTimescale: 600_000_000)

        let channel: AVAssetWriterInput?
        switch kind {
        case .video: channel = videoInput
        case .microphone: channel = microphoneInput
        case .systemAudio: channel = systemAudioInput
        }
        guard let channel else { return .dropped }
        guard channel.isReadyForMoreMediaData else { return .notReady }

        // A startup delay stretches only the first picture. Audio and later
        // pictures retain their positions on the common capture clock.
        if kind == .video {
            let timestamp: CMTime = videoFrameCount == 0 ? .zero : time
            guard let picture = RecorderSampleTiming.retimed(sampleBuffer, to: timestamp),
                  appendPrepared(picture, to: channel) else { return .dropped }
            lastVideoSample = sampleBuffer
            lastVideoTime = timestamp
            videoFrameCount += 1
            return .appended
        }
        guard let pcm = convert(sampleBuffer, source: kind),
              let sound = audioSample(pcm, at: time) else {
            reportInvalidAudio(kind)
            return .dropped
        }
        guard appendPrepared(sound, to: channel) else { return .dropped }
        if writesM4A { m4aAudioEnd = time + CMSampleBufferGetDuration(pcm) }
        if kind == .microphone { microphoneBufferCount += 1 }
        else { systemAudioBufferCount += 1 }
        return .appended
    }

    private func appendPrepared(_ sample: CMSampleBuffer, to input: AVAssetWriterInput) -> Bool {
        let accepted = input.append(sample)
        if !accepted { failed = true }
        return accepted
    }

    private func convert(_ sampleBuffer: CMSampleBuffer, source: RecorderCaptureEngine.Kind) -> CMSampleBuffer? {
        switch source {
        case .microphone:
            let interleaved = Self.interleavedAudioSample(sampleBuffer, converter: &microphoneConverter)
            return interleaved
        case .systemAudio:
            let interleaved = Self.interleavedAudioSample(sampleBuffer, converter: &systemAudioConverter)
            return interleaved
        case .video:
            return nil
        }
    }

    /// AVFoundation's M4A writer joins AAC samples across timestamp gaps.
    /// Supply the missing frames explicitly. The pause clock has already
    /// removed paused time before this method runs.
    private func audioSample(_ sample: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        guard writesM4A, time > m4aAudioEnd else {
            return RecorderSampleTiming.retimed(sample, to: time)
        }
        guard let format = sample.formatDescription, let pcm = format.audioStreamBasicDescription,
              let rate = CMTimeScale(exactly: pcm.mSampleRate), rate > 0 else { return nil }

        // Keep the fractional frame in the timestamp so the first captured
        // frame still lands exactly at the requested time.
        let gap = (time - m4aAudioEnd).convertScale(rate, method: .roundTowardZero)
        guard gap.value > 0 else { return RecorderSampleTiming.retimed(sample, to: time) }
        guard let padding = Int(exactly: gap.value), let data = sample.dataBuffer else { return nil }
        let width = Int(pcm.mBytesPerFrame)
        let (total, overflow) = sample.numSamples.addingReportingOverflow(padding)
        guard !overflow, width > 0, data.dataLength % width == 0,
              data.dataLength / width == sample.numSamples else { return nil }

        // Reference the same second of silence for every full second and
        // a slice of it for any remaining frames.
        let blockFrames = min(padding, Int(rate))
        let (length, tooLarge) = blockFrames.multipliedReportingOverflow(by: width)
        guard !tooLarge else { return nil }
        do {
            let zeros = try CMBlockBuffer(length: length)
            try zeros.fillDataBytes(with: 0)
            let joined = try CMBlockBuffer()
            let (blocks, remainder) = padding.quotientAndRemainder(dividingBy: blockFrames)
            for _ in 0..<blocks { try joined.append(bufferReference: zeros) }
            if remainder > 0 { try joined.append(bufferReference: zeros[..<(remainder * width)]) }
            try joined.append(bufferReference: data)

            let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate),
                                            presentationTimeStamp: time - gap, decodeTimeStamp: .invalid)
            return try CMSampleBuffer(dataBuffer: joined, formatDescription: format, numSamples: total,
                                      sampleTimings: [timing], sampleSizes: [width])
        } catch {
            return nil
        }
    }

    private func reportInvalidAudio(_ kind: RecorderCaptureEngine.Kind) {
        guard !loggedInvalidAudio else { return }
        loggedInvalidAudio = true
        Self.log.error("Dropping invalid or unsupported recorder audio from \(String(describing: kind), privacy: .public)")
    }

    private struct PCM {
        let source: AVAudioFormat
        let frames: AVAudioFrameCount
        let channels: AVAudioChannelLayout
        let rate: Double
        let planar: Bool

        init?(_ sample: CMSampleBuffer) {
            guard CMSampleBufferDataIsReady(sample),
                  let format = sample.formatDescription,
                  var stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  stream.mFormatID == kAudioFormatLinearPCM,
                  stream.mSampleRate.isFinite, stream.mSampleRate > 0,
                  let length = Int32(exactly: sample.numSamples), length > 0 else { return nil }
            let width = stream.mChannelsPerFrame
            let stride = stream.mBytesPerFrame
            let frames = AVAudioFrameCount(length)
            let separate = stream.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
            guard width > 0, stride > 0,
                  let bytes = UInt32(exactly: UInt64(frames) * UInt64(stride)) else { return nil }
            // Alignment gaps between planes are legal. Validate each plane
            // independently, including the number of channels it describes.
            let valid = try? sample.withAudioBufferList(blockBufferMemoryAllocator: nil, flags: []) { list, _ in
                guard list.count == (separate ? Int(width) : 1) else { return false }
                for buffer in list {
                    guard buffer.mData != nil, buffer.mDataByteSize == bytes,
                          buffer.mNumberChannels == (separate ? 1 : width) else { return false }
                }
                return true
            }
            guard valid == true else { return nil }
            let tag: AudioChannelLayoutTag
            switch width {
            case 1: tag = kAudioChannelLayoutTag_Mono
            case 2: tag = kAudioChannelLayoutTag_Stereo
            default: tag = kAudioChannelLayoutTag_DiscreteInOrder | width
            }
            let supplied = CMAudioFormatDescriptionGetChannelLayout(format, sizeOut: nil)
            guard let channels = supplied.map({ AVAudioChannelLayout(layout: $0) }) ?? AVAudioChannelLayout(layoutTag: tag),
                  let source = AVAudioFormat(streamDescription: &stream, channelLayout: channels) else { return nil }
            self.frames = frames
            self.channels = channels
            self.source = source
            rate = stream.mSampleRate
            planar = separate
        }
    }

    /// Give the encoder consistent Float32 PCM, including integer and mono
    /// inputs. Preserve the device's timing, sample rate and channel layout.
    static func interleavedAudioSample(_ sample: CMSampleBuffer,
                                       converter: inout AVAudioConverter?) -> CMSampleBuffer? {
        guard let layout = PCM(sample) else { return nil }
        let sourceFormat = layout.source
        let count = layout.frames
        if sourceFormat.commonFormat == .pcmFormatFloat32, !layout.planar { return sample }
        if converter?.inputFormat != sourceFormat {
            let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                sampleRate: layout.rate, interleaved: true, channelLayout: layout.channels)
            converter = AVAudioConverter(from: sourceFormat, to: outputFormat)
        }
        guard let converter,
              let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: count),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: count)
        else { return nil }
        input.frameLength = count
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(count),
            into: input.mutableAudioBufferList) == noErr else { return nil }
        do { try converter.convert(to: output, from: input) }
        catch { return nil }
        guard output.frameLength == count else { return nil }

        guard var timing = try? sample.sampleTimingInfos(), !timing.isEmpty else { return nil }
        let timingCount = timing.count
        var result: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: output.format.formatDescription,
            sampleCount: Int(output.frameLength), sampleTimingEntryCount: timingCount, sampleTimingArray: &timing,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &result) == noErr,
            let result,
            CMSampleBufferSetDataBufferFromAudioBufferList(result, blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: output.audioBufferList) == noErr,
            CMSampleBufferSetDataReady(result) == noErr else { return nil }
        return result
    }

    /// Closes the file. The last frame is written once more at the moment the
    /// person pressed stop, otherwise a recording that ended on a still screen
    /// would be as short as its last change instead of as long as it felt.
    func finish(at wallClockEnd: CMTime,
                appendFinalFrameIfReady: (AVAssetWriterInput, CMSampleBuffer) -> AppendOutcome = {
                    guard $0.isReadyForMoreMediaData else { return .notReady }
                    return $0.append($1) ? .appended : .dropped
                }) async -> Bool {
        func offerClosingFrame(_ frame: CMSampleBuffer, to input: AVAssetWriterInput, at end: CMTime) async {
            guard end > lastVideoTime, let tail = RecorderSampleTiming.retimed(frame, to: end) else { return }
            let deadline = ContinuousClock.now + .milliseconds(250)
            while writer.status == .writing, ContinuousClock.now < deadline {
                switch appendFinalFrameIfReady(input, tail) {
                case .appended, .dropped:
                    return
                case .notReady:
                    do { try await Task.sleep(for: .milliseconds(5)) }
                    catch { return }
                }
            }
        }

        guard writer.status == .writing else { return false }
        guard started, !failed, hasAnyMedia else {
            writer.cancelWriting()
            return false
        }

        // Drain audio first so interleaving cannot stall the last video frame.
        systemAudioInput?.markAsFinished()
        microphoneInput?.markAsFinished()
        if let input = videoInput, let frame = lastVideoSample {
            lastVideoSample = nil
            let elapsed = pauseClock.elapsed(at: wallClockEnd.seconds)
            let end = CMTime(seconds: elapsed, preferredTimescale: 600_000_000)
            await offerClosingFrame(frame, to: input, at: end)
            // A cancelled wait or a rejected frame still leaves a usable take.
            guard writer.status == .writing else { return false }
            writer.endSession(atSourceTime: end)
        }
        videoInput?.markAsFinished()
        guard writer.status == .writing else { return false }
        await writer.finishWriting()
        return writer.status == .completed
    }

    func cancel() {
        lastVideoSample = nil
        guard writer.status == .writing else { return }
        writer.cancelWriting()
    }
}
