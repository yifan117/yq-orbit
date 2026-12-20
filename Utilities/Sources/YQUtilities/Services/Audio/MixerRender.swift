// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Share channel routing for constant and sliding gains.
// Modified by YQ Software Solutions on 2026-12-20. Validate tap format flags together and clear output tails by byte range.

import Accelerate
import CoreAudio
import Darwin

/// The sample representation the mixer can render without conversion. A tap
/// tied to a device stream inherits that stream's format; it is not always
/// the interleaved Float32 produced by a stereo mixdown.
struct MixerTapFormat: Equatable {
    let sampleRate: Double
    let channels: Int
    let flags: AudioFormatFlags

    init?(_ format: AudioStreamBasicDescription, allowNonInterleaved: Bool = false) {
        let flags = format.mFormatFlags
        let required = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian
        let checked = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsBigEndian
        guard format.mFormatID == kAudioFormatLinearPCM, flags & checked == required,
              format.mSampleRate > 0, format.mSampleRate.isFinite,
              format.mChannelsPerFrame > 0, format.mBitsPerChannel == 32 else { return nil }

        let planar = flags & kAudioFormatFlagIsNonInterleaved != 0
        let width = planar ? 1 : Int(format.mChannelsPerFrame)
        guard allowNonInterleaved || !planar,
              Int(format.mBytesPerFrame) == width * MemoryLayout<Float>.stride,
              format.mFramesPerPacket == 1, format.mBytesPerPacket == format.mBytesPerFrame else { return nil }
        self.flags = flags
        channels = Int(format.mChannelsPerFrame)
        sampleRate = format.mSampleRate
    }

    /// A direct tap avoids the system's stereo mixdown attenuation on wide
    /// interfaces. Restrict it to one complete stream on the app's own output,
    /// so every captured channel has the same destination and no other stream
    /// or device is dropped. Other routes retain the stereo mixdown path.
    static func usesDeviceStream(processDevices: [[AudioObjectID]], outputDevice: AudioObjectID,
                                 streamCount: Int, startingChannel: UInt32,
                                 format: MixerTapFormat?) -> Bool {
        guard outputDevice != 0, streamCount == 1, startingChannel == 1,
              let format, format.channels > 2 else { return false }
        var connected = false
        for routes in processDevices {
            for route in routes {
                guard route == outputDevice else { return false }
                connected = true
            }
        }
        return connected
    }
}

/// Puts a tapped app's audio onto whatever shape the output device asks for.
///
/// The tap hands over interleaved Float32, validated when it is created. The
/// device on the other side does not have to match. A headset in a call
/// carries one channel, an audio interface can carry eight, and a device that
/// also records puts its own microphone in front of the tap in the same list
/// of buffers. Copying samples straight across without reading those shapes
/// plays the wrong thing at the wrong speed (issue #397): stereo poured into
/// one channel comes out an octave low and half as long, which is why a call
/// turned slow and unintelligible the moment the mixer touched it.
///
/// Everything here runs on the realtime audio thread: no allocation, no
/// locks, one pass over the samples.
enum MixerRender {
    /// How many frames a buffer holds.
    static func frames(bytes: UInt32, channels: UInt32) -> Int {
        guard channels > 0 else { return 0 }
        return Int(bytes) / (MemoryLayout<Float>.size * Int(channels))
    }

    /// Inspect only complete source frames the callback actually rendered.
    /// Even very quiet audio on one channel is evidence of a working tap.
    static func containsSignal(_ source: AudioBuffer, frames: Int) -> Bool {
        guard frames > 0, frames <= self.frames(bytes: source.mDataByteSize, channels: source.mNumberChannels),
              let samples = source.mData?.assumingMemoryBound(to: Float.self) else { return false }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(frames * Int(source.mNumberChannels)))
        return peak.isFinite && peak > 0
    }

    /// Which input buffer carries the tap.
    ///
    /// An aggregate presents what its sub-device records first and the tap
    /// after it, so on an output device that also has a microphone the tap is
    /// not buffer zero: rendering that one plays the microphone's silence and
    /// the app goes quiet. The tap is the last buffer with the shape the tap
    /// announced.
    ///
    /// With nothing matching that shape, the tap can still be claimed when the
    /// device brings no input of its own: a single buffer has nowhere else to
    /// come from. Guessing among several would mean playing the device's own
    /// microphone out of its speakers, so the app stays silent instead.
    static func tapBufferIndex(in buffers: UnsafeMutableAudioBufferListPointer,
                               tapChannels: Int) -> Int? {
        // Decide ownership before checking the pointer. Falling back from
        // a matching nil tap could expose microphone samples.
        let match = buffers.indices.last {
            let width = buffers[$0].mNumberChannels
            return width > 0 && (buffers.count == 1 || Int(width) == tapChannels)
        }
        guard let match, buffers[match].mData != nil else { return nil }
        return match
    }

    /// Which source channel feeds one output channel, or nil when the device
    /// has more channels than the tap can fill and the rest must stay silent.
    static func sourceChannel(for outputChannel: Int, sourceChannels: Int) -> Int? {
        if outputChannel < sourceChannels { return outputChannel }
        // A single-channel source belongs in both front channels, not just
        // the left one.
        if sourceChannels == 1, outputChannel == 1 { return 0 }
        return nil
    }

    /// Silences every output frame from `frame` on.
    ///
    /// The output buffer is handed over dirty: it holds whatever CoreAudio
    /// last put in that memory. Frames the tap cannot fill — the tail of a
    /// buffer longer than the tap's, or the whole buffer on a cycle with no
    /// tap to read — used to be left as they were found and played back as a
    /// fragment of older audio (issue #326). Silence is the right content for
    /// a frame with no samples behind it.
    static func silence(_ output: UnsafeMutableAudioBufferListPointer, from frame: Int = 0) {
        for buffer in output {
            guard let bytes = buffer.mData else { continue }
            let size = Int(buffer.mDataByteSize)
            // No format assumptions for suspended callbacks. Partial
            // clears cover complete Float frames only.
            if frame == 0 {
                memset(bytes, 0, size)
            } else {
                let stride = Int(buffer.mNumberChannels) * MemoryLayout<Float>.stride
                guard stride > 0, frame > 0, frame < size / stride else { continue }
                let start = stride * frame
                memset(bytes + start, 0, size - size % stride - start)
            }
        }
    }

    /// Renders one interleaved source buffer onto the output, scaled by
    /// `gain`, and answers how many frames it wrote. Whatever it does not
    /// write it silences, so the caller never has to think about the tail.
    @discardableResult
    static func render(source: AudioBuffer,
                       into output: UnsafeMutableAudioBufferListPointer,
                       gain: Float) -> Int {
        mix(source, output, start: gain, target: nil)
    }

    /// The gain an engine put on the last block it wrote, which the next
    /// block slides away from. Made outside the audio thread and touched only
    /// by it, as `TapLevelRamp` is.
    ///
    /// It holds the gain the engine was given, not where the ramp ended up:
    /// vDSP leaves its start value near the target but not on it, and on a
    /// long block the gap adds up.
    final class AppliedGain {
        fileprivate var value: Float?

        /// A silent callback breaks continuity with the last rendered block.
        /// Resume at the current gain, including a mute requested in the gap.
        func reset() {
            value = nil
        }
    }

    /// Renders like `render(source:into:gain:)`, but a gain that differs from
    /// the one `applied` holds slides to it across the block instead of
    /// stepping at its first sample. A volume change used to reach the audio
    /// as one constant gain per block, so every slider or fader event stepped
    /// the waveform at a block edge and a drag sounded like a zipper.
    ///
    /// A steady gain, an engine's first block and a gain that is not finite
    /// take the constant path, which is `render(source:into:gain:)` as it
    /// was: a steady volume plays the same samples as before, and a first
    /// block has nothing to slide from. A gain that is not finite also
    /// forgets `applied`, so it spoils its own block and nothing after it.
    @discardableResult
    static func render(source: AudioBuffer,
                       into output: UnsafeMutableAudioBufferListPointer,
                       gain: Float,
                       rampingFrom applied: AppliedGain) -> Int {
        guard gain.isFinite else {
            applied.value = nil
            return render(source: source, into: output, gain: gain)
        }
        let start = applied.value ?? gain
        let written = start == gain
            ? render(source: source, into: output, gain: gain)
            : renderSliding(source: source, into: output, from: start, to: gain)
        if written > 0 { applied.value = gain }
        return written
    }

    private static func renderSliding(source: AudioBuffer,
                                      into output: UnsafeMutableAudioBufferListPointer,
                                      from start: Float,
                                      to target: Float) -> Int {
        mix(source, output, start: start, target: target)
    }

    // Nil planes occupy speaker positions, but cannot shorten the block.
    // All writable planes share a frame count, hence a common ramp slope.
    private static func mix(_ source: AudioBuffer, _ output: UnsafeMutableAudioBufferListPointer,
                            start: Float, target: Float?) -> Int {
        var written = 0
        defer { silence(output, from: written) }
        let stride = Int(source.mNumberChannels)
        var count = frames(bytes: source.mDataByteSize, channels: source.mNumberChannels)
        guard count > 0, let samples = source.mData?.assumingMemoryBound(to: Float.self) else { return 0 }
        var speakers = 0
        for buffer in output where buffer.mNumberChannels != 0 {
            speakers += Int(buffer.mNumberChannels)
            if buffer.mData != nil {
                count = min(count, frames(bytes: buffer.mDataByteSize, channels: buffer.mNumberChannels))
            }
        }
        guard count > 0 else { return 0 }
        let length = vDSP_Length(count)
        var step = ((target ?? start) - start) / Float(count)
        var channelStart = start
        var scale = start
        var first = 0
        for buffer in output {
            let width = Int(buffer.mNumberChannels)
            defer { first += width }
            guard width > 0, let dest = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            if output.count == 1 && width == stride {
                if target == nil {
                    vDSP_vsmul(samples, 1, &scale, dest, 1, vDSP_Length(count * width))
                    written = count
                    break
                }
                if width == 2 {
                    vDSP_vrampmul2(samples, samples + 1, 2, &channelStart, &step, dest, dest + 1, 2, length)
                    written = count
                    break
                }
            }
            if speakers == 1 && stride > 1 {
                fold(samples, channels: stride, into: dest, length: length,
                     start: start, step: target == nil ? nil : step)
                written = count
                break
            }
            for c in 0..<width {
                guard let sourceChannel = sourceChannel(for: first + c, sourceChannels: stride) else {
                    vDSP_vclr(dest + c, width, length)
                    continue
                }
                written = count
                if target == nil {
                    vDSP_vsmul(samples + sourceChannel, stride, &scale, dest + c, width, length)
                    continue
                }
                // vDSP advances its start pointer on each call.
                channelStart = start
                vDSP_vrampmul(samples + sourceChannel, stride, &channelStart, &step, dest + c, width, length)
            }
        }
        return written
    }

    private static func fold(_ input: UnsafePointer<Float>, channels: Int,
                             into mono: UnsafeMutablePointer<Float>, length: vDSP_Length,
                             start: Float, step: Float?) {
        let share = start / Float(channels)
        var delta = (step ?? 0) / Float(channels)
        for c in 0..<channels {
            var gain = share
            switch (step != nil, c == 0) {
            case (false, true): vDSP_vsmul(input, channels, &gain, mono, 1, length)
            case (false, false): vDSP_vsma(input + c, channels, &gain, mono, 1, mono, 1, length)
            case (true, true): vDSP_vrampmul(input, channels, &gain, &delta, mono, 1, length)
            case (true, false): vDSP_vrampmuladd(input + c, channels, &gain, &delta, mono, 1, length)
            }
        }
    }
}
