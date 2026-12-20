// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Resolve metadata consistently and place audio against successful video edits.

import AVFoundation

private func trackIdentifier<Value>(_ track: AVAssetTrack,
                                    decode: (String) -> Value?) async -> Value? {
    guard let entries = try? await track.load(.metadata) else { return nil }
    for entry in entries where entry.identifier == .quickTimeMetadataContentIdentifier {
        if let text = try? await entry.load(.stringValue), let value = decode(text) { return value }
    }
    return nil
}

/// The two sound sources a take can carry. Their stable identifiers live in
/// track metadata so new recordings never depend on track order.
enum RecorderAudioSource: String, CaseIterable, Hashable {
    case system
    case microphone

    private var contentIdentifier: String {
        "com.yqsoftware.utilities.recorder.audio." + rawValue
    }

    var trackMetadata: [AVMetadataItem] {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.value = contentIdentifier as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return [item]
    }

    static func tracks(in asset: AVAsset) async -> [RecorderAudioSource: AVAssetTrack] {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return [:] }
        let tags = Dictionary(uniqueKeysWithValues: allCases.map { ($0.contentIdentifier, $0) })
        var assigned = [Self: AVAssetTrack]()
        var spare = [AVAssetTrack]()
        for track in tracks {
            let source = await trackIdentifier(track) { tags[$0] }
            guard let source, assigned[source] == nil else {
                spare.append(track)
                continue
            }
            assigned[source] = track
        }
        // A duplicate tag and an untagged track have equal priority. Preserve
        // file order among both after all explicit assignments are settled.
        let missing = allCases.filter { assigned[$0] == nil }
        for (source, track) in zip(missing, spare) { assigned[source] = track }
        return assigned
    }
}

/// The rate a take was captured at, which its video track carries in metadata.
///
/// A recording holds a frame only when the screen changes, so the rate its
/// file reports is an average that sinks while the screen sits still: a
/// recording made at 30 frames a second that rests for half of its length
/// reports 15. Working the capture rate back from that average got it wrong
/// both ways. Such a recording was drawn and saved at 60, twice the frames it
/// holds, which doubled the time it took and the size of the file whenever
/// a pointer, a zoom or anything else was drawn on it. And a recording made
/// at 60 whose average happened to land on 30 was saved at 30, without half
/// of its frames. A file that does not say, an imported video or a take from
/// before the rate was kept, is still read by its average.
enum RecorderCaptureRate {
    private static let prefix = "com.yqsoftware.utilities.recorder.video.rate."

    static func trackMetadata(frameRate: Int) -> [AVMetadataItem] {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.value = (prefix + String(frameRate)) as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return [item]
    }

    /// The rate a metadata value names, when it is one a recording is made at.
    static func frameRate(named value: String) -> Int? {
        guard value.hasPrefix(prefix), let rate = Int(value.dropFirst(prefix.count)),
              RecorderSupport.frameRates.contains(rate) else { return nil }
        return rate
    }

    static func resolved(stored: Int?, nominal: Float) -> Int {
        if let stored { return stored }
        guard nominal.isFinite else { return RecorderSupport.sanitizedFrameRate(0) }
        return RecorderSupport.sanitizedFrameRate(Int(nominal.rounded()))
    }

    /// The rate a take's video is drawn and saved at.
    static func frameRate(of track: AVAssetTrack) async -> Int {
        let stored = await trackIdentifier(track, decode: frameRate(named:))
        let nominal = (try? await track.load(.nominalFrameRate)) ?? 60
        return resolved(stored: stored, nominal: nominal)
    }
}

/// Turns the stretches of a recording that survive the trim and the cuts into
/// one continuous asset.
///
/// Both the editor preview and the export read from this, which is what makes
/// the preview honest: a piece cut out of the middle is genuinely absent while
/// scrubbing, not hidden by a player that skips over it.
enum RecorderComposition {

    struct Result {
        let asset: AVMutableComposition
        let audioTrackIDs: [RecorderAudioSource: CMPersistentTrackID]
        let duration: CMTime
    }

    static func audioMix(trackIDs: [RecorderAudioSource: CMPersistentTrackID],
                         document: RecorderEditDocument) -> AVAudioMix? {
        guard !trackIDs.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = RecorderAudioSource.allCases.compactMap { source in
            guard let trackID = trackIDs[source] else { return nil }
            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = trackID
            let kept: Bool
            let gain: Double
            switch source {
            case .system:
                kept = document.keepsSystemAudio
                gain = document.systemAudioGain
            case .microphone:
                kept = document.keepsMicrophone
                gain = document.microphoneGain
            }
            parameters.setVolume(kept ? Float(RecorderSupport.sanitizedAudioGain(gain)) : 0,
                                 at: .zero)
            return parameters
        }
        return mix
    }

    static func audioSlice(window: CMTimeRange, track: CMTimeRange, output: CMTime)
        -> (range: CMTimeRange, start: CMTime)? {
        let audible = window.intersection(track)
        guard audible.isValid, !audible.isEmpty else { return nil }
        return (audible, output + (audible.start - window.start))
    }

    static func build(from asset: AVAsset,
                      ranges: [ClosedRange<Double>],
                      includesAudio: Bool,
                      playbackSpeed: Double = 1) async -> Result? {
        guard !ranges.isEmpty else { return nil }
        let composition = AVMutableComposition()
        guard let sourceVideo = try? await asset.loadTracks(withMediaType: .video).first,
              let video = composition.addMutableTrack(withMediaType: .video,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }
        video.preferredTransform = (try? await sourceVideo.load(.preferredTransform)) ?? .identity

        let sourceAudio = includesAudio ? await RecorderAudioSource.tracks(in: asset) : [:]
        var audio: [(source: RecorderAudioSource, from: AVAssetTrack,
                     sourceRange: CMTimeRange, to: AVMutableCompositionTrack)] = []
        for source in RecorderAudioSource.allCases {
            guard let from = sourceAudio[source] else { continue }
            guard let track = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let sourceRange = (try? await from.load(.timeRange)) ?? .invalid
            audio.append((source, from, sourceRange, track))
        }

        // Only successfully inserted video advances the output clock.
        // Audio gaps are measured from each accepted window independently.
        var cursor = CMTime.zero
        for interval in ranges {
            let span = CMTime(seconds: interval.upperBound - interval.lowerBound, preferredTimescale: 600)
            guard span.seconds > 0 else { continue }
            let origin = CMTime(seconds: interval.lowerBound, preferredTimescale: 600)
            let window = CMTimeRange(start: origin, duration: span)
            guard (try? video.insertTimeRange(window, of: sourceVideo, at: cursor)) != nil else { continue }
            for lane in audio {
                guard let slice = audioSlice(window: window, track: lane.sourceRange, output: cursor)
                else { continue }
                try? lane.to.insertTimeRange(slice.range, of: lane.from, at: slice.start)
            }
            cursor = cursor + span
        }
        guard cursor.seconds > 0 else { return nil }
        let timing = RecorderExportTiming(speed: playbackSpeed)
        if timing.speed != 1 {
            // Scale the whole edited timeline once, including audio gaps and
            // offsets. Retiming only video timestamps would leave PCM audio
            // at its old duration. The default preview path stays untouched.
            let outputDuration = CMTime(
                seconds: timing.outputTime(forSourceTime: cursor.seconds),
                preferredTimescale: 60_000)
            composition.scaleTimeRange(CMTimeRange(start: .zero, duration: cursor),
                                       toDuration: outputDuration)
            cursor = outputDuration
        }
        return Result(asset: composition,
                      audioTrackIDs: Dictionary(uniqueKeysWithValues: audio.map {
                          ($0.source, $0.to.trackID)
                      }),
                      duration: cursor)
    }
}

/// A small, fixed summary of an audio track for the editor timeline. Reading
/// happens once off the main thread and keeps no decoded audio afterwards.
enum RecorderAudioWaveform {
    static func load(asset: AVAsset,
                     track: AVAssetTrack,
                     duration: Double,
                     count: Int) -> [Float] {
        guard duration > 0, count > 0, let reader = try? AVAssetReader(asset: asset) else { return [] }
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: MemoryLayout<Float>.size * 8,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var peaks = [Float](repeating: 0, count: count)
        func accumulate(_ sample: CMSampleBuffer) {
            guard let format = CMSampleBufferGetFormatDescription(sample),
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return }
            let channels = max(1, Int(stream.mChannelsPerFrame))
            let rate = max(1, stream.mSampleRate)
            let origin = max(0, CMSampleBufferGetPresentationTimeStamp(sample).seconds)

            // The reader delivers one interleaved buffer. Keep its storage alive
            // for the entire scan, even when the underlying blocks are split.
            try? sample.withAudioBufferList(blockBufferMemoryAllocator: nil, flags: []) { buffers, _ in
                guard let audio = buffers.first, let data = audio.mData else { return }
                let capacity = Int(audio.mDataByteSize) / MemoryLayout<Float>.stride
                let frames = min(capacity / channels, CMSampleBufferGetNumSamples(sample))
                let values = data.assumingMemoryBound(to: Float.self)
                var offset = 0
                for frame in 0..<frames {
                    let seconds = origin + Double(frame) / rate
                    let bin = min(count - 1, max(0, Int(seconds / duration * Double(count))))
                    var magnitude: Float = 0
                    for _ in 0..<channels {
                        magnitude = max(magnitude, abs(values[offset]))
                        offset += 1
                    }
                    peaks[bin] = max(peaks[bin], min(1, magnitude))
                }
            }
        }

        while let sample = output.copyNextSampleBuffer() {
            guard !Task.isCancelled else {
                reader.cancelReading()
                return []
            }
            accumulate(sample)
        }
        return peaks
    }
}
