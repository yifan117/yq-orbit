// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Validate one export source, unify writer completion and stream gap frames on demand.
// Modified by YQ Software Solutions on 2026-12-20: Check GIF raster geometry separately from colour support.

import AVFoundation
import CoreGraphics
import CoreImage
import VideoToolbox

/// Writes the finished file: reads the master, applies the edit and encodes.
///
/// Deliberately AVAssetReader into AVAssetWriter rather than an export
/// session: it is the only route that gives real control over the encoder
/// settings and the output size, and it keeps peak memory flat, because the
/// pixel buffer pool recycles instead of growing with the length of the clip.
final class RecorderExporter {

    final class ShareArtifact {
        let fileURL: URL

        fileprivate init(fileURL: URL) {
            self.fileURL = fileURL
        }

        func discard() {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    enum Output {
        case video
        case gif
    }

    enum Failure: Error, Equatable {
        case noVideo
        case readFailed
        case writeFailed
        case tooLargeForSharing
        case invalidShareArtifact
        case cancelled
    }

    /// Flipped from the main thread and read from the writer queues, so a
    /// cancel lands within a frame instead of at the end of the file.
    private let cancelled = Cancellation()

    func cancel() {
        cancelled.cancel()
    }

    // MARK: - Entry

    private struct Source {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let size: CGSize
        let frameRate: Int

        static func load(_ url: URL, for edit: RecorderEditDocument) async -> Source? {
            let movie = AVURLAsset(url: url)
            guard let track = try? await movie.loadTracks(withMediaType: .video).first,
                  let length = try? await movie.load(.duration),
                  edit.trim(duration: length.seconds).duration > 0 else { return nil }
            let dimensions = (try? await track.load(.naturalSize)) ?? .zero
            let rotation = (try? await track.load(.preferredTransform)) ?? .identity
            let size = RecorderSupport.videoGeometry(naturalSize: dimensions, preferredTransform: rotation).size
            guard size.width > 0, size.height > 0 else { return nil }
            let rate = await RecorderCaptureRate.frameRate(of: track)
            return Source(asset: movie, track: track, size: size, frameRate: rate)
        }
    }

    func export(take: RecorderTakeStore.Take,
                document: RecorderEditDocument,
                output: Output,
                to destination: URL,
                progress: @escaping (Double) -> Void) async -> Failure? {
        guard let source = await Source.load(take.videoURL, for: document) else { return .noVideo }

        // The file is written beside the destination and only takes its place
        // once it is whole. Save as can be pointed at a recording that already
        // exists, and a cancel or a failure halfway through must leave that
        // recording where it is instead of taking it down with the attempt.
        let staged = RecorderSupport.stagingURL(for: destination)
        defer { try? FileManager.default.removeItem(at: staged) }
        let failure: Failure?
        switch output {
        case .video:
            failure = await exportVideo(source, pointerURL: take.pointerURL, document: document,
                                        to: staged, progress: progress)
        case .gif:
            failure = await exportGIF(asset: source.asset, videoTrack: source.track, pointerURL: take.pointerURL,
                                      document: document, sourceSize: source.size, to: staged, progress: progress)
        }
        if let failure { return failure }
        // Finalizing the video or GIF can finish after a cancellation arrives.
        // The destination must still be kept until that last chance to cancel.
        guard !cancelled.isCancelled else { return .cancelled }
        guard RecorderSupport.commitExport(from: staged, to: destination) else {
            return .writeFailed
        }
        return nil
    }

    /// Produces the only artifact the sharing service accepts. There is no
    /// file picker or generic URL entry point: this file can only come from a
    /// take owned by the recorder and the current edit document.
    func exportForSharing(take: RecorderTakeStore.Take,
                          document: RecorderEditDocument,
                          progress: @escaping (Double) -> Void) async
        -> (artifact: ShareArtifact?, failure: Failure?) {
        guard RecorderTakeStore.shared.owns(take) else {
            return (nil, .invalidShareArtifact)
        }
        guard let source = await Source.load(take.videoURL, for: document) else { return (nil, .noVideo) }
        guard let directory = Self.shareDirectory() else { return (nil, .writeFailed) }
        let destination = directory
            .appendingPathComponent(UUID().uuidString, isDirectory: false)
            .appendingPathExtension("mp4")

        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: destination) } }
        var scale = 1.0
        for _ in 0..<3 {
            try? FileManager.default.removeItem(at: destination)
            if let error = await exportVideo(source, pointerURL: take.pointerURL, document: document,
                                             sharingBitRateScale: scale, to: destination, progress: progress) {
                return (nil, error)
            }
            let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if bytes > RecordingSharingSupport.maximumUploadBytes {
                guard let retry = RecordingSharingSupport.retryScale(current: scale, actualBytes: bytes)
                else { break }
                scale = retry
                continue
            }
            guard await Self.isValidShareArtifact(destination, in: directory) else {
                return (nil, .invalidShareArtifact)
            }
            keep = true
            progress(1)
            return (ShareArtifact(fileURL: destination), nil)
        }
        return (nil, .tooLargeForSharing)
    }

    // MARK: - Video

    private static func editedTimeline(_ asset: AVAsset, document: RecorderEditDocument,
                                       duration: Double, audio: Bool) async
        -> (result: RecorderComposition.Result, picture: AVAssetTrack)? {
        let spans = document.keptRanges(duration: duration)
        guard let result = await RecorderComposition.build(from: asset, ranges: spans,
                                                           includesAudio: audio,
                                                           playbackSpeed: document.exportTiming.speed),
              let track = try? await result.asset.loadTracks(withMediaType: .video).first else { return nil }
        return (result, track)
    }

    private func exportVideo(_ source: Source,
                             pointerURL: URL,
                             document: RecorderEditDocument,
                             sharingBitRateScale: Double? = nil,
                             to destination: URL,
                             progress: @escaping (Double) -> Void) async -> Failure? {
        let asset = source.asset
        let frameRate = source.frameRate
        let sourceSize = source.size
        let duration = CMTimeGetSeconds((try? await asset.load(.duration)) ?? .zero)
        let track = RecorderPointerTrack.decoded(try? Data(contentsOf: pointerURL))
        let keepsAnyAudio = document.keepsSystemAudio || document.keepsMicrophone
        guard let (result, timelineVideo) = await Self.editedTimeline(
            asset, document: document, duration: duration, audio: keepsAnyAudio) else { return .readFailed }
        let timeline = result.asset
        let timelineDuration = (try? await timeline.load(.duration)) ?? .zero
        let audioTracks = (try? await timeline.loadTracks(withMediaType: .audio)) ?? []

        let style = document.resolvedBackdrop
        let padding = style.kind == .none ? 0 : style.padding * 0.18
        let fullCanvas = RecorderSupport.canvasSize(source: sourceSize,
                                                    padding: padding,
                                                    aspect: document.resolvedAspect,
                                                    cropsToAspect: style.kind == .none)
        let sharingPlan: RecordingSharingSupport.EncodingPlan?
        let outputFrameRate: Int
        let outputScale: CGFloat
        if let scale = sharingBitRateScale {
            let size = RecorderSupport.outputSize(source: fullCanvas, quality: document.resolvedQuality)
            guard let budget = RecordingSharingSupport.encodingPlan(
                duration: timelineDuration.seconds, baseSize: size, sourceFrameRate: frameRate,
                hasAudio: keepsAnyAudio && !audioTracks.isEmpty, bitRateScale: scale)
            else { return .tooLargeForSharing }
            sharingPlan = budget
            outputFrameRate = budget.frameRate
            outputScale = min(1, min(budget.size.width / max(1, fullCanvas.width),
                                     budget.size.height / max(1, fullCanvas.height)))
        } else {
            sharingPlan = nil
            outputFrameRate = RecorderSupport.exportFrameRate(captured: frameRate, quality: document.resolvedQuality)
            outputScale = document.resolvedQuality.outputScale
        }

        // The export preset is folded into the canvas the composer draws, so
        // the background is rendered at the size it ships at instead of being
        // resampled afterwards.
        //
        // The pointer, the zoom and the fades are solved at the rate the
        // recording was captured at, as the preview and the GIF solve them,
        // and not at the rate the file is written at. A file written at fewer
        // frames then draws what the preview showed at the moments it keeps.
        // Slowed down as well, every frame it writes is a different frame of
        // the recording, and the pointer has to move in each of them rather
        // than in every other one.
        let plan = RecorderComposer.makePlan(document: document,
                                             track: track,
                                             sourceSize: sourceSize,
                                             frameRate: frameRate,
                                             duration: duration,
                                             outputScale: outputScale)
        let composer = plan.map { RecorderComposer(plan: $0) }
        let outputSize = composer?.canvasSize
            ?? sharingPlan?.size
            ?? RecorderSupport.outputSize(source: RecorderSupport.evenSize(sourceSize),
                                          quality: document.resolvedQuality)
        guard let composition = await RecorderComposer.videoComposition(
            track: timelineVideo,
            asset: timeline,
            duration: timelineDuration,
            frameRate: outputFrameRate,
            composer: composer,
            sourceSize: sourceSize,
            outputSize: outputSize,
            playbackSpeed: document.exportTiming.speed)
        else { return .readFailed }

        guard let reader = try? AVAssetReader(asset: timeline),
              let writer = try? AVAssetWriter(outputURL: destination, fileType: .mp4)
        else { return .readFailed }
        writer.shouldOptimizeForNetworkUse = sharingPlan != nil

        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [timelineVideo],
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOutput.videoComposition = composition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { return .readFailed }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderAudioMixOutput?
        if keepsAnyAudio, !audioTracks.isEmpty {
            let output = AVAssetReaderAudioMixOutput(
                audioTracks: audioTracks,
                audioSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true,
                    AVLinearPCMIsNonInterleaved: false,
                    AVLinearPCMIsBigEndianKey: false,
                ])
            output.audioMix = RecorderComposition.audioMix(trackIDs: result.audioTrackIDs,
                                                           document: document)
            if document.exportTiming.speed != 1 {
                // Decode scaled audio edits at their new duration while
                // preserving speech pitch, rather than relabeling PCM times.
                output.audioTimePitchAlgorithm = .spectral
            }
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        let resolved: [String: Any]
        if let sharingPlan {
            resolved = Self.sharingVideoSettings(size: outputSize,
                                                 frameRate: outputFrameRate,
                                                 bitRate: sharingPlan.videoBitRate)
        } else {
            resolved = Self.resolvedVideoSettings(size: outputSize,
                                                  frameRate: outputFrameRate,
                                                  capturedFrameRate: frameRate,
                                                  quality: document.resolvedQuality) {
                writer.canApply(outputSettings: $0, forMediaType: .video)
            }
        }
        guard writer.canApply(outputSettings: resolved, forMediaType: .video) else {
            return .writeFailed
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: resolved)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { return .writeFailed }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: sharingPlan?.audioBitRate ?? 160_000,
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        guard reader.startReading(), writer.startWriting() else { return .writeFailed }
        writer.startSession(atSourceTime: .zero)

        let expectedFrames = max(1, Int((timelineDuration.seconds
            * Double(outputFrameRate)).rounded()))
        let counter = FrameCounter()
        let frameProgress = ProgressThrottle(progress)
        let picture = SteadyEnding(timeline: timelineDuration, frameRate: outputFrameRate) {
            videoOutput.copyNextSampleBuffer()
        } readToTheEnd: {
            reader.status == .reading || reader.status == .completed
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { [cancelled] in
                await Self.pump(input: videoInput,
                                label: "recorder.export.video",
                                cancelled: cancelled) {
                    picture.next()
                } onAppended: {
                    let done = counter.increment()
                    // Weighted so the bar never parks at almost-done while the
                    // sound is still being written. It reaches one when the
                    // file is closed, and not before.
                    frameProgress.report(min(0.9, Double(done) / Double(expectedFrames) * 0.9))
                }
            }
            if let audioInput, let audioOutput {
                group.addTask { [cancelled] in
                    await Self.pump(input: audioInput,
                                    label: "recorder.export.audio",
                                    cancelled: cancelled) {
                        audioOutput.copyNextSampleBuffer()
                    } onAppended: {}
                }
            }
        }

        let wasCancelled = cancelled.isCancelled
        let status = reader.status
        guard !wasCancelled, status == .completed else {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            if wasCancelled { return .cancelled }
            return status == .failed ? .readFailed : .writeFailed
        }
        progress(0.95)
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            return .writeFailed
        }
        progress(1)
        return nil
    }

    /// How many frames at the end of a saved video are always there, one in
    /// every place the frame rate has for them.
    ///
    /// A recording holds a frame only when the screen changes, and one with
    /// nothing drawn on it is saved with the frames it holds alone. Nothing
    /// tells the writer how long the last frame of a file is shown. It reads
    /// that from the gap between two frames stored side by side at the end
    /// of the file, and the encoder stores a frame up to three places away
    /// from where it is shown. With frames a frame apart the gap is one
    /// frame whichever two it is read from. At the end of a recording that
    /// came to rest it was not. The picture of one that ended on a still
    /// screen stopped a frame after the last change: the sound ran on
    /// without it for as long as the screen had rested, and a recording
    /// without sound was saved that much shorter than it was. Where the
    /// last changes were far apart the picture could run past the sound
    /// instead, by as much as the gap between two of them.
    ///
    /// So the end of the file is made steady. The frame before a rest is
    /// written again in every one of the last places that has no frame of
    /// its own, as the recorder writes the last frame of its own file once
    /// more when it stops. Eight is twice as far back as the gap was ever
    /// read from, and eight frames of a picture that does not change cost
    /// next to nothing. A file with every frame drawn has them all already
    /// and is saved exactly as it was.
    static let steadyEndFrames: Int64 = 8

    /// The places, counted in frames from the start of the file, where the
    /// frame in place `last` is written again before the one in place
    /// `next`. `frames` is how many places the file has, and stands in for
    /// `next` once the recording has no more frames.
    static func repeatedFrames(after last: Int64, before next: Int64, of frames: Int64) -> Range<Int64> {
        let lower = max(last + 1, frames - steadyEndFrames)
        let upper = min(next, frames)
        return lower < upper ? lower..<upper : lower..<lower
    }

    /// One input drained on its own queue, the way AVFoundation asks: append
    /// while it says it is ready, return when it is not, and let it call back.
    private static func pump(input: AVAssetWriterInput,
                             label: String,
                             cancelled: Cancellation,
                             next: @escaping () -> CMSampleBuffer?,
                             onAppended: @escaping () -> Void) async {
        let queue = DispatchQueue(label: "com.yqsoftware.utilities." + label, qos: .userInitiated)
        await withCheckedContinuation { continuation in
            let finished = OnceFlag()
            // AVFoundation invokes this callback only on the serial queue above.
            nonisolated(unsafe) let serializedInput = input
            input.requestMediaDataWhenReady(on: queue) {
                while serializedInput.isReadyForMoreMediaData {
                    guard !cancelled.isCancelled, let sample = next(), serializedInput.append(sample) else {
                        guard finished.set() else { return }
                        serializedInput.markAsFinished()
                        continuation.resume()
                        return
                    }
                    onAppended()
                }
            }
        }
    }

    /// How the encoder is asked to spend its time on a saved video.
    ///
    /// An export waits on the encoder and on little else. Left to itself, the
    /// hardware HEVC encoder gives a file the same care frame after frame and
    /// tops out near 4K at 60 frames a second, which a Retina recording almost
    /// fills on its own: a minute of one took 45 s to save on an M4, and a
    /// minute with a background took 63 s. Asked to put speed first it does
    /// the same work in a little over half the time.
    enum EncoderEffort: CaseIterable {
        /// Speed first. What every preset but High asks for.
        case quick
        /// The encoder's full care for every frame. What High asks for: it
        /// takes as long as an export always did and gives the best picture
        /// the bit rate allows.
        case thorough
        /// Full care and frames kept in order, which is what every export
        /// asked for at first and what the other two fall back to.
        case plain

        var prioritizesSpeed: Bool { self == .quick }

        /// Frames the encoder may reorder cost it no time and are worth from
        /// a few tenths of a dB to 2.7 dB at the same bit rate, depending on
        /// the content. With speed first they buy back part of what speed
        /// costs the picture, which then runs from a few tenths of a dB to
        /// about 3 dB below the plain settings and shows in none of the
        /// small text.
        var reordersFrames: Bool { self != .plain }

        /// The same requests as the encoder names them, so the probe tries
        /// what the writer will.
        var encoderProperties: [CFString: Any] {
            var properties: [CFString: Any] = [:]
            if prioritizesSpeed {
                properties[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality] = true
            }
            if reordersFrames {
                properties[kVTCompressionPropertyKey_AllowFrameReordering] = true
            }
            return properties
        }

        static func preferred(for quality: RecorderSupport.Quality) -> EncoderEffort {
            quality.prioritizesEncodingSpeed ? .quick : .thorough
        }
    }

    /// The encoder settings a saved video is written with: what its preset
    /// asks for, then the plain settings, then H.264. For HEVC a step counts
    /// only if the writer takes it and the machine's encoder really encodes
    /// a frame that way.
    static func resolvedVideoSettings(size: CGSize,
                                      frameRate: Int,
                                      capturedFrameRate: Int? = nil,
                                      quality: RecorderSupport.Quality,
                                      hevcEncodes: (Int, Int, [CFString: Any]) -> Bool = {
                                          RecorderWriter.hevcEncodes(width: $0, height: $1, properties: $2)
                                      },
                                      canApply: ([String: Any]) -> Bool) -> [String: Any] {
        let width = Int(size.width)
        let height = Int(size.height)
        let bitScale = RecorderSupport.exportBitScale(captured: capturedFrameRate ?? frameRate,
                                                      saved: frameRate)
        for effort in [EncoderEffort.preferred(for: quality), .plain] {
            let settings = videoSettings(size: size, frameRate: frameRate, quality: quality,
                                         codec: .hevc, effort: effort, bitScale: bitScale)
            if canApply(settings), hevcEncodes(width, height, effort.encoderProperties) { return settings }
        }
        return videoSettings(size: size, frameRate: frameRate, quality: quality,
                             codec: .h264, effort: .plain, bitScale: bitScale)
    }

    static func videoSettings(size: CGSize,
                              frameRate: Int,
                              quality: RecorderSupport.Quality,
                              codec: AVVideoCodecType,
                              effort: EncoderEffort,
                              bitScale: Double = 1) -> [String: Any] {
        let width = Int(size.width)
        let height = Int(size.height)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: RecorderSupport.averageBitRate(width: width,
                                                                     height: height,
                                                                     fps: frameRate,
                                                                     quality: quality,
                                                                     scale: bitScale),
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoMaxKeyFrameIntervalDurationKey: quality.keyframeSeconds,
            AVVideoAllowFrameReorderingKey: effort.reordersFrames,
        ]
        if effort.prioritizesSpeed {
            compression[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String] = true
        }
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        return [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ]
    }

    private static func sharingVideoSettings(size: CGSize,
                                             frameRate: Int,
                                             bitRate: Int) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: frameRate,
                AVVideoMaxKeyFrameIntervalDurationKey: 4,
                AVVideoAllowFrameReorderingKey: true,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
    }

    private static func shareDirectory() -> URL? {
        let manager = FileManager.default
        guard let cache = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = cache
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.yqsoftware.utilities",
                                    isDirectory: true)
            .appendingPathComponent("Temporary Recording Uploads", isDirectory: true)
        do {
            try manager.createDirectory(at: directory,
                                        withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700],
                                      ofItemAtPath: directory.path)
            let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
            let files = try manager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles])
            for file in files {
                let values = try? file.resourceValues(
                    forKeys: [.contentModificationDateKey, .isRegularFileKey])
                if values?.isRegularFile == true,
                   (values?.contentModificationDate ?? .distantFuture) < cutoff {
                    try? manager.removeItem(at: file)
                }
            }
            return directory
        } catch {
            return nil
        }
    }

    private static func isValidShareArtifact(_ url: URL, in directory: URL) async -> Bool {
        guard url.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL,
              RecordingSharingSupport.uploadSize(of: url) != nil else { return false }

        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.load(.tracks), (1...2).contains(tracks.count) else { return false }
        var video: AVAssetTrack?
        var audio: AVAssetTrack?
        for track in tracks {
            switch track.mediaType {
            case .video where video == nil: video = track
            case .audio where audio == nil: audio = track
            default: return false
            }
        }
        func uses(_ track: AVAssetTrack, _ codec: FourCharCode) async -> Bool {
            guard let formats = try? await track.load(.formatDescriptions), !formats.isEmpty else { return false }
            return formats.allSatisfy { CMFormatDescriptionGetMediaSubType($0) == codec }
        }
        guard let video, await uses(video, kCMVideoCodecType_H264) else { return false }
        if let audio { return await uses(audio, kAudioFormatMPEG4AAC) }
        return true
    }

    // MARK: - GIF

    /// Sample the edited timeline and encode it chunk by chunk into a
    /// disk-backed GIF. Decoded frames never exceed one chunk and the encoded
    /// file is not held in memory, however long the recording gets.
    private func exportGIF(asset: AVURLAsset,
                           videoTrack: AVAssetTrack,
                           pointerURL: URL,
                           document: RecorderEditDocument,
                           sourceSize: CGSize,
                           to destination: URL,
                           progress: @escaping (Double) -> Void) async -> Failure? {
        let fps = document.resolvedGIFFrameRate
        let duration = CMTimeGetSeconds((try? await asset.load(.duration)) ?? .zero)
        guard let (result, timelineVideo) = await Self.editedTimeline(
            asset, document: document, duration: duration, audio: false) else { return .readFailed }
        let timeline = result.asset
        let outputDuration = CMTimeGetSeconds((try? await timeline.load(.duration)) ?? .zero)
        let frameCount = RecorderSupport.gifFrameCount(duration: outputDuration, fps: fps)
        guard frameCount > 0 else { return .noVideo }

        // Rendered through the same composer as the video, so a background and
        // a smoothed pointer are in it too, at the editor's GIF scale.
        let frameRate = await RecorderCaptureRate.frameRate(of: videoTrack)
        let track = RecorderPointerTrack.decoded(try? Data(contentsOf: pointerURL))
        let plan = RecorderComposer.makePlan(document: document,
                                             track: track,
                                             sourceSize: sourceSize,
                                             frameRate: frameRate,
                                             duration: duration,
                                             outputScale: CGFloat(document.outputScale(for: .gif)),
                                             outputFormat: .gif)
        let composer = plan.map { RecorderComposer(plan: $0) }
        // GIF dimensions are independent of the video bitrate and size preset.
        let canvas = composer?.canvasSize
            ?? RecorderSupport.gifOutputSize(source: RecorderSupport.evenSize(sourceSize),
                scalePercent: document.resolvedGIFScalePercent)

        let formats = (try? await videoTrack.load(.formatDescriptions)) ?? []
        let characteristics = try? await videoTrack.load(.mediaCharacteristics)
        let canReadDirectly = characteristics?.contains(.containsAlphaChannel) == false
            && Self.supportsFastGIF(formats)
        // Decode imports with special geometry or alpha at presentation size
        // before applying edits. A raw raster can be narrower than the plan,
        // and AV video composition flattens transparent input over black.
        // Pure resizing also stays after decoding so missing frames are reported.
        let renderAfterDecode = composer != nil && (plan?.isScaleOnly == true || !canReadDirectly)
        let renderContext = renderAfterDecode ? CIContext(options: [.cacheIntermediates: false]) : nil
        let generator = AVAssetImageGenerator(asset: timeline)
        defer { generator.cancelAllCGImageGeneration() }
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = composer == nil ? canvas : (renderAfterDecode ? sourceSize : .zero)
        if let composer, !renderAfterDecode {
            guard let composition = await RecorderComposer.videoComposition(
                track: timelineVideo,
                asset: timeline,
                duration: (try? await timeline.load(.duration)) ?? .zero,
                frameRate: frameRate,
                composer: composer,
                sourceSize: sourceSize,
                outputSize: canvas,
                playbackSpeed: document.exportTiming.speed)
            else { return .readFailed }
            generator.videoComposition = composition
        }

        let frameProgress = ProgressThrottle(progress)
        let canUseFastEncoder = canvas.width * canvas.height >= 512 * 512 && canReadDirectly

        func fallback(_ writer: RecorderGIFWriter) async throws -> Failure? {
            var recovery = GIFRecovery<CGImage>()
            let bounds = CGRect(origin: .zero, size: canvas)
            for index in 0..<frameCount {
                if cancelled.isCancelled { return .cancelled }
                let time = CMTime(seconds: Double(index) / Double(fps), preferredTimescale: 600)
                let decoded = try? await generator.image(at: time).image
                if let batch = recovery.receive(decoded, at: index) {
                    for slot in batch.positions {
                        if cancelled.isCancelled { return .cancelled }
                        guard let renderContext, let composer else {
                            try writer.append(batch.frame)
                            continue
                        }
                        let seconds = document.exportTiming.sourceTime(forOutputTime: Double(slot) / Double(fps))
                        let picture = composer.render(CIImage(cgImage: batch.frame), at: seconds)
                        guard let image = renderContext.createCGImage(picture, from: bounds) else { return .readFailed }
                        try writer.append(image)
                    }
                }
                frameProgress.report(min(0.99, Double(index + 1) / Double(frameCount)))
            }
            guard recovery.hasFrames else { return .readFailed }
            if cancelled.isCancelled { return .cancelled }
            try writer.finish()
            return nil
        }

        // Each retry gets a fresh workspace, with progress shared across attempts.
        for fast in canUseFastEncoder ? [true, false] : [false] {
            if cancelled.isCancelled { return .cancelled }
            do {
                let workspace = try RecorderGIFWorkspace()
                defer { workspace.discard() }
                let writer = try RecorderGIFWriter(url: workspace.fileURL, fps: fps)
                if fast, let encoder = RecorderFastGIFWriter(writer: writer, size: canvas,
                    isCancelled: { [cancelled] in cancelled.isCancelled }) {
                    try await writeFastGIFFrames(encoder, timeline: timeline, track: timelineVideo,
                                                  composer: composer, canvas: canvas, timing: document.exportTiming,
                                                  fps: fps, frameCount: frameCount, progress: frameProgress)
                } else if let failure = try await fallback(writer) {
                    return failure
                }
                if cancelled.isCancelled { return .cancelled }
                try FileManager.default.copyItem(at: workspace.fileURL, to: destination)
            } catch RecorderFastGIFWriter.Failure.unavailable where fast {
                continue
            } catch RecorderFastGIFWriter.Failure.cancelled {
                return .cancelled
            } catch {
                return .writeFailed
            }
            progress(1)
            return nil
        }
        return .writeFailed
    }

    /// Fill leading holes with the first picture, then hold the latest
    /// decoded picture. Each output position still receives its own edits.
    struct GIFRecovery<Frame> {
        private var held: Frame?
        private var next = 0
        var hasFrames: Bool { held != nil }

        mutating func receive(_ decoded: Frame?, at index: Int) -> (frame: Frame, positions: Range<Int>)? {
            if let decoded { held = decoded }
            guard let held else { return nil }
            defer { next = index + 1 }
            return (held, next..<(index + 1))
        }
    }

    private func writeFastGIFFrames(_ writer: RecorderFastGIFWriter, timeline: AVAsset, track: AVAssetTrack,
                                    composer: RecorderComposer?, canvas: CGSize, timing: RecorderExportTiming,
                                    fps: Int, frameCount: Int, progress: ProgressThrottle) async throws {
        guard let reader = try? AVAssetReader(asset: timeline),
              let naturalSize = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform)
        else { throw RecorderFastGIFWriter.Failure.unavailable }
        let frames = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        frames.alwaysCopiesSampleData = false
        guard reader.canAdd(frames) else { throw RecorderFastGIFWriter.Failure.unavailable }
        reader.add(frames)
        guard reader.startReading() else { throw RecorderFastGIFWriter.Failure.unavailable }
        defer { reader.cancelReading() }

        let geometry = RecorderSupport.videoGeometry(naturalSize: naturalSize, preferredTransform: transform)
        // Track transforms use a top-left origin; Core Image uses bottom-left.
        let imageTransform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height)
            .concatenating(geometry.transform)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: geometry.size.height))
        let resize = CGAffineTransform(scaleX: canvas.width / geometry.size.width,
                                       y: canvas.height / geometry.size.height)
        var held: CMSampleBuffer?
        var ahead = frames.copyNextSampleBuffer()
        func pixel(at time: CMTime) throws -> CVPixelBuffer {
            while let candidate = ahead, candidate.presentationTimeStamp <= time {
                held = candidate
                ahead = frames.copyNextSampleBuffer()
                if cancelled.isCancelled { throw RecorderFastGIFWriter.Failure.cancelled }
            }
            guard reader.status != .failed, let sample = held,
                  sample.presentationTimeStamp + sample.duration > time,
                  let pixel = sample.imageBuffer,
                  CGFloat(CVPixelBufferGetWidth(pixel)) == naturalSize.width,
                  CGFloat(CVPixelBufferGetHeight(pixel)) == naturalSize.height
            else { throw RecorderFastGIFWriter.Failure.unavailable }
            return pixel
        }
        for slot in 0..<frameCount {
            try autoreleasepool {
                if cancelled.isCancelled { throw RecorderFastGIFWriter.Failure.cancelled }
                let seconds = Double(slot) / Double(fps)
                let image = try pixel(at: CMTime(seconds: seconds, preferredTimescale: 600))
                let source = CIImage(cvPixelBuffer: image).transformed(by: imageTransform)
                let frame = composer?.render(source, at: timing.sourceTime(forOutputTime: seconds))
                    ?? source.transformed(by: resize)
                let bytes = CVPixelBufferGetDataSize(image)
                guard bytes > 0 else { throw RecorderFastGIFWriter.Failure.unavailable }
                try writer.append(frame, sourceBytes: bytes)
            }
            progress.report(min(0.99, Double(slot + 1) / Double(frameCount)))
        }
        try writer.finish()
    }

    static func supportsFastGIF(_ formats: [CMFormatDescription]) -> Bool {
        !formats.isEmpty && formats.allSatisfy(canDecodeGIFRaster)
    }

    private static func canDecodeGIFRaster(_ format: CMFormatDescription) -> Bool {
        let codec = CMFormatDescriptionGetMediaSubType(format)
        guard codec == kCMVideoCodecType_H264 || codec == kCMVideoCodecType_HEVC else { return false }

        // An hvc1 stream can still carry alpha, which NV12 would silently lose.
        let tags = CMFormatDescriptionGetExtensions(format).map { $0 as NSDictionary } ?? [:]
        let alpha = tags[kCMFormatDescriptionExtension_ContainsAlphaChannel] as? NSNumber
        guard alpha?.boolValue != true, tags[kCMFormatDescriptionExtension_AlphaChannelMode] == nil,
              presentsFullRaster(format) else { return false }

        if let primaries = tags[kCMFormatDescriptionExtension_ColorPrimaries] as? String,
           primaries != kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String { return false }
        guard let transfer = tags[kCMFormatDescriptionExtension_TransferFunction] as? String else {
            // Untagged HEVC could be HDR.
            return codec == kCMVideoCodecType_H264
        }
        return transfer == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String
            || transfer == kCMFormatDescriptionTransferFunction_sRGB as String
    }

    private static func presentsFullRaster(_ format: CMFormatDescription) -> Bool {
        // Direct decoding skips both adjustments made by the image generator.
        let pixels = CMVideoFormatDescriptionGetDimensions(format)
        let raster = CGSize(width: Int(pixels.width), height: Int(pixels.height))
        let display = CMVideoFormatDescriptionGetPresentationDimensions(
            format, usePixelAspectRatio: true, useCleanAperture: false
        )
        return display == raster && CMVideoFormatDescriptionGetCleanAperture(format, originIsAtTopLeft: true)
            == CGRect(origin: .zero, size: raster)
    }
}

/// Small thread-safe helpers the export queues share.
private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

/// The frames of a saved video as its reader hands them on, with the frame
/// before a rest written again wherever `RecorderExporter.repeatedFrames`
/// asks. Asked for frames only from the queue the video input is drained on.
private final class SteadyEnding: @unchecked Sendable {
    private let scale: CMTimeScale
    private let frames: Int64
    private let read: () -> CMSampleBuffer?
    private let readToTheEnd: () -> Bool
    private var last: (frame: CMSampleBuffer, place: Int64)?
    private var gap: Range<Int64> = 0..<0
    private var upcoming: (frame: CMSampleBuffer, place: Int64)?
    private var ended = false

    init(timeline: CMTime,
         frameRate: Int,
         read: @escaping () -> CMSampleBuffer?,
         readToTheEnd: @escaping () -> Bool) {
        scale = CMTimeScale(max(1, frameRate))
        // A file holds one frame for each that starts before the edit ends.
        frames = timeline.isNumeric
            ? CMTimeConvertScale(timeline, timescale: scale, method: .roundAwayFromZero).value
            : 0
        self.read = read
        self.readToTheEnd = readToTheEnd
    }

    func next() -> CMSampleBuffer? {
        // Keep just the two frames bordering a rest. Materialize one
        // retimed sample per pull, including at the end of the file.
        while true {
            if let previous = last, let position = gap.first {
                gap = gap.dropFirst()
                let time = CMTime(value: position, timescale: scale)
                if let copy = RecorderSampleTiming.retimed(previous.frame, to: time) { return copy }
                continue
            }
            if let upcoming {
                last = upcoming
                self.upcoming = nil
                return upcoming.frame
            }
            guard !ended else { last = nil; return nil }
            if let sample = read() {
                let stamp = CMSampleBufferGetPresentationTimeStamp(sample)
                guard stamp.isNumeric else { return sample }
                let index = CMTimeConvertScale(stamp, timescale: scale, method: .roundHalfAwayFromZero).value
                upcoming = (sample, index)
            } else {
                ended = true
                guard readToTheEnd() else { last = nil; return nil }
            }
            if let previous = last {
                gap = RecorderExporter.repeatedFrames(after: previous.place, before: upcoming?.place ?? frames,
                                                       of: frames)
            }
        }
    }
}

private final class FrameCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

/// Passes progress on at most ten times a second, and only once it has
/// moved by half a percent. Frames are appended far faster than that, and
/// every report redraws the editor on the main thread (#3075).
private final class ProgressThrottle: @unchecked Sendable {
    private static let interval: TimeInterval = 0.1
    private static let step = 0.005
    private let lock = NSLock()
    private let forward: (Double) -> Void
    private var lastValue = 0.0
    private var lastTime = -TimeInterval.infinity

    init(_ forward: @escaping (Double) -> Void) {
        self.forward = forward
    }

    func report(_ value: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard value - lastValue >= Self.step, now - lastTime >= Self.interval else {
            lock.unlock()
            return
        }
        lastValue = value
        lastTime = now
        lock.unlock()
        forward(value)
    }
}

/// Guards the single resume of a continuation: the ready callback can fire
/// again after the last buffer, and resuming twice is a crash.
private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func set() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !used else { return false }
        used = true
        return true
    }
}
