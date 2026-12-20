// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate track scheduling and pass budgeting from AVFoundation operations.

import AVFoundation
import CoreMedia
import Foundation

/// Encodes a video to a chosen file size.
///
/// The resolution mode drives `avconvert`, which only takes presets and so can
/// never aim at a number of megabytes. Reading into a writer can: the bitrate
/// is an explicit setting there, and a bitrate held for a known duration is a
/// file size. Rate control still lands near the budget rather than on it, so a
/// pass that overshoots hands the next one a smaller scale.
enum MediaVideoTargetEncoder {
    struct Source {
        let asset: AVAsset
        let videoTrack: AVAssetTrack
        let audioTracks: [AVAssetTrack]
        let naturalSize: CGSize
        let preferredTransform: CGAffineTransform
        let frameRate: Double
    }

    enum EncodeError: Error {
        case unsupported
        case targetTooSmall
        case cancelled
        case failed(String)
    }

    static let maximumPasses = 3

    /// Returns the size of the file it wrote, always at or under `targetBytes`.
    static func encode(source: Source,
                       trim: MediaTrimRange,
                       targetBytes: Int64,
                       destination: URL,
                       isCancelled: () -> Bool,
                       progress: (Double) -> Void) throws -> Int64 {
        var retry = PassBudget()
        repeat {
            guard let plan = MediaSupport.videoSizePlan(
                targetBytes: targetBytes, duration: trim.duration, sourceSize: source.naturalSize,
                frameRate: source.frameRate, hasAudio: !source.audioTracks.isEmpty, scale: retry.scale
            ) else { throw EncodeError.targetTooSmall }

            try runPass(source: source, trim: trim, plan: plan, destination: destination,
                        isCancelled: isCancelled, progress: progress)
            let written = fileSize(destination)
            if written <= targetBytes { return written }
            if !retry.reduce(actual: written, target: targetBytes) { break }
        } while true

        try? FileManager.default.removeItem(at: destination)
        throw EncodeError.targetTooSmall
    }

    struct PassBudget {
        private var attemptsLeft = maximumPasses - 1
        private(set) var scale = 1.0

        mutating func reduce(actual: Int64, target: Int64) -> Bool {
            guard attemptsLeft > 0,
                  let smaller = MediaSupport.targetRetryScale(current: scale, actualBytes: actual, targetBytes: target)
            else { return false }
            attemptsLeft -= 1
            scale = smaller
            return true
        }
    }

    enum Transfer {
        case video, audio, discardAudio, wait

        /// Only compare timestamps for tracks which can accept a sample now.
        /// A missing audio input differs from an input under backpressure.
        static func next(video: CMTime?, audio: CMTime?, videoReady: Bool, audioReady: Bool?) -> Self {
            let readyVideo = videoReady ? video : nil
            let readyAudio = audioReady == true ? audio : nil
            switch (readyVideo, readyAudio) {
            case let (v?, a?): return v <= a ? .video : .audio
            case (.some, nil): return .video
            case (nil, .some): return .audio
            case (nil, nil): return audio != nil && audioReady == nil ? .discardAudio : .wait
            }
        }
    }

    private static func runPass(source: Source,
                                trim: MediaTrimRange,
                                plan: MediaVideoSizePlan,
                                destination: URL,
                                isCancelled: () -> Bool,
                                progress: (Double) -> Void) throws {
        try? FileManager.default.removeItem(at: destination)
        guard let reader = try? AVAssetReader(asset: source.asset),
              let writer = try? AVAssetWriter(outputURL: destination, fileType: .mp4)
        else { throw EncodeError.unsupported }

        let start = CMTime(seconds: trim.start, preferredTimescale: 600)
        reader.timeRange = CMTimeRange(start: start,
                                       duration: CMTime(seconds: trim.duration, preferredTimescale: 600))
        // A file that exists to be uploaded is read from the front.
        writer.shouldOptimizeForNetworkUse = true

        let videoOutput = AVAssetReaderTrackOutput(track: source.videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw EncodeError.unsupported }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderAudioMixOutput?
        if !source.audioTracks.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: source.audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        let settings = videoSettings(plan: plan, frameRate: source.frameRate)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw EncodeError.unsupported
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = false
        // The frames are encoded at their natural orientation and the rotation
        // travels as metadata, so a portrait source stays portrait.
        videoInput.transform = source.preferredTransform
        guard writer.canAdd(videoInput) else { throw EncodeError.unsupported }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: plan.audioBitRate,
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        guard reader.startReading(), writer.startWriting() else {
            throw EncodeError.failed(writer.error?.localizedDescription ?? "Encoder unavailable.")
        }
        writer.startSession(atSourceTime: start)

        try transfer(videoOutput: videoOutput, videoInput: videoInput, audioOutput: audioOutput,
                     audioInput: audioInput, reader: reader, writer: writer,
                     expectedFrames: max(1, Int((trim.duration * max(1, source.frameRate)).rounded())),
                     isCancelled: isCancelled, progress: progress)
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        if reader.status == .failed {
            writer.cancelWriting()
            throw EncodeError.failed(reader.error?.localizedDescription ?? "Video could not be read.")
        }

        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        while semaphore.wait(timeout: .now() + .milliseconds(50)) == .timedOut {
            if isCancelled() {
                writer.cancelWriting()
                throw EncodeError.cancelled
            }
        }
        guard writer.status == .completed else { throw writeFailure(writer) }
    }

    private static func transfer(videoOutput: AVAssetReaderOutput, videoInput: AVAssetWriterInput,
                                 audioOutput: AVAssetReaderOutput?, audioInput: AVAssetWriterInput?,
                                 reader: AVAssetReader, writer: AVAssetWriter, expectedFrames: Int,
                                 isCancelled: () -> Bool, progress: (Double) -> Void) throws {
        var video = videoOutput.copyNextSampleBuffer()
        var audio = audioOutput?.copyNextSampleBuffer()
        var frames = 0
        while video != nil || audio != nil {
            guard !isCancelled() else {
                reader.cancelReading()
                writer.cancelWriting()
                throw EncodeError.cancelled
            }

            let action = Transfer.next(video: video.map(CMSampleBufferGetPresentationTimeStamp),
                                       audio: audio.map(CMSampleBufferGetPresentationTimeStamp),
                                       videoReady: video != nil && videoInput.isReadyForMoreMediaData,
                                       audioReady: audio == nil ? nil : audioInput?.isReadyForMoreMediaData)
            switch action {
            case .video:
                guard let sample = video, videoInput.append(sample) else { throw writeFailure(writer) }
                frames += 1
                progress(min(0.99, Double(frames) / Double(expectedFrames)))
                video = videoOutput.copyNextSampleBuffer()
            case .audio:
                guard let sample = audio, audioInput?.append(sample) == true else { throw writeFailure(writer) }
                audio = audioOutput?.copyNextSampleBuffer()
            case .discardAudio:
                audio = nil
            case .wait:
                guard writer.status == .writing else { throw writeFailure(writer) }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }

    private static func writeFailure(_ writer: AVAssetWriter) -> EncodeError {
        .failed(writer.error?.localizedDescription ?? "Video could not be encoded.")
    }

    private static func videoSettings(plan: MediaVideoSizePlan, frameRate: Double) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(plan.size.width),
            AVVideoHeightKey: Int(plan.size.height),
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: plan.videoBitRate,
                AVVideoExpectedSourceFrameRateKey: Int(MediaSupport.sanitizedFPS(frameRate,
                                                                                fallback: 30,
                                                                                maxFPS: 60)),
                AVVideoMaxKeyFrameIntervalDurationKey: 4,
                AVVideoAllowFrameReorderingKey: true,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
    }

    private static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}
