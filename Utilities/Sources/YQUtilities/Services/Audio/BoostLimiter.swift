// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Unify linked gain and delay state across audio layouts.
// Modified by YQ Software Solutions on 2026-12-20. Reuse the frame peak detector for the linked fallback limiter.

import Accelerate
import CoreAudio
import Foundation

/// Keeps boosted audio inside the output's range without chopping the tops
/// off the waveform.
///
/// A boost above 100% pushes loud material past full scale, and clamping the
/// overshoot sample by sample flattens every peak into a burst of harsh
/// crackle for as long as the sound stays loud (issue #326). What a booster
/// needs instead is a peak limiter: quiet passages get the full boost, and
/// when a peak would not fit, the whole signal is momentarily turned down by
/// just enough, which the ear reads as loudness rather than distortion.
///
/// The envelope rises instantly, so no sample ever lands above the ceiling,
/// and it falls back exponentially, so the gain does not chatter between two
/// nearby peaks. All channels of a frame share one gain: reducing them
/// together keeps the stereo image where it was.
///
/// One instance belongs to one audio stream. `process` runs on the realtime
/// audio thread; it allocates nothing and touches only this value.
struct BoostLimiter {
    /// Loudest sample the limiter lets out, about half a decibel below full
    /// scale so the device never receives a sample at the very edge.
    static let ceiling: Float = 0.944

    /// Round the linked gain down if multiplying it back would put the
    /// loudest channel one representable sample above the ceiling.
    static func limitingGain(forPeak peak: Float) -> Float {
        guard peak > ceiling else { return 1 }
        let gain = ceiling / peak
        return gain * peak > ceiling ? gain.nextDown : gain
    }

    /// How long the gain takes to recover after a peak, chosen so speech and
    /// music breathe naturally instead of pumping.
    static let releaseMilliseconds: Double = 160

    /// How much of the previous level survives one sample, so that the
    /// recovery lasts the same fraction of a second whatever the rate.
    ///
    /// This lives outside the limiter on purpose. A device can change its
    /// rate while the audio path stays up, which is exactly what a headset
    /// does when a call takes the microphone, and the engine has to be able
    /// to hand the limiter a new figure without reaching into the state the
    /// audio thread is using. An unreadable rate falls back to the common one.
    static func release(sampleRate: Double) -> Float {
        let rate = sampleRate.isFinite && sampleRate >= 8000 ? sampleRate : 48000
        return Float(exp(-1000.0 / (rate * releaseMilliseconds)))
    }

    private var detector = PeakDetector()

    mutating func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int,
                          release: Float) {
        guard frames > 0, channels > 0 else { return }
        var frame = samples
        for _ in 0..<frames {
            let peak = framePeak(frame, width: channels)
            if let scale = detector.scale(peak, release: release) {
                for c in 0..<channels { frame[c] *= scale }
            }
            frame += channels
        }
    }
}

@inline(__always)
private func framePeak(_ data: UnsafePointer<Float>, width: Int) -> Float {
    var level: Float = 0
    for c in 0..<width { level = max(level, data[c].magnitude) }
    return level
}

private struct PeakDetector {
    private var level: Float = 0

    mutating func scale(_ input: Float, release: Float) -> Float? {
        if input > level { level = input }
        else { level = input + (level - input) * release }
        return level > BoostLimiter.ceiling ? BoostLimiter.limitingGain(forPeak: level) : nil
    }
}

// The attack and the hold are separate clocks. A second peak can steepen
// an unfinished ramp but cannot postpone the protection for the first peak.
private struct LinkedGain {
    private struct Ramp {
        var value: Double
        let slope: Double
        let limit: Float
        var remaining: Int
    }

    private var ramp: Ramp?
    private var hold = 0
    private var value: Float = 1

    var idle: Bool { ramp == nil && hold == 0 && value == 1 }

    mutating func advance(peak: Float, release: Float, snap: Bool) -> Float {
        let window = BoostLookaheadLimiter.lookaheadFrames
        let limit = BoostLimiter.limitingGain(forPeak: peak)
        if limit < 1 { hold = window }
        if limit < (ramp?.limit ?? value) {
            let origin = ramp?.value ?? Double(value)
            let slope = (Double(limit) - origin) / Double(window)
            ramp = Ramp(value: origin, slope: min(ramp?.slope ?? slope, slope),
                        limit: limit, remaining: window)
        }

        if var attack = ramp {
            attack.value += attack.slope
            attack.remaining -= 1
            value = Float(attack.value)
            if attack.remaining > 0 && value > attack.limit {
                ramp = attack
            } else {
                value = attack.limit
                ramp = nil
            }
        } else if limit >= 1 {
            if hold != 0 {
                hold -= 1
            } else {
                value = 1 + (value - 1) * release
                // The buffer-list fast path needs exact unity. Float rounding
                // otherwise stalls recovery just short of it.
                if snap && 1 - value < 0.0005 { value = 1 }
            }
        }
        return value
    }
}

// Frame-major ring. Every slot starts silent, so priming uses the same
// exchange as steady playback. The callback never resizes this storage.
private final class DelayRing {
    let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private var width = 0
    private var cursor = 0
    private(set) var primed = false
    var gain = LinkedGain()

    init(_ channels: Int) {
        capacity = max(1, channels)
        let size = capacity * BoostLookaheadLimiter.lookaheadFrames
        storage = .allocate(capacity: size)
        storage.initialize(repeating: 0, count: size)
    }

    deinit { storage.deallocate() }

    func invalidate() { width = 0 }

    func prepare(_ channels: Int) {
        guard width != channels else { return }
        width = channels
        cursor = 0
        primed = false
        gain = LinkedGain()
        storage.update(repeating: 0, count: width * BoostLookaheadLimiter.lookaheadFrames)
    }

    @inline(__always)
    func next() -> UnsafeMutablePointer<Float> {
        let slot = storage + cursor
        cursor += width
        if cursor == width * BoostLookaheadLimiter.lookaheadFrames {
            cursor = 0
            primed = true
        }
        return slot
    }

    @inline(__always)
    static func exchange(_ input: UnsafeMutablePointer<Float>, slot: UnsafeMutablePointer<Float>,
                         count: Int, scale: Float?) {
        for c in 0..<count {
            let previous = slot[c]
            slot[c] = input[c]
            if let scale { input[c] = previous * scale }
            else { input[c] = previous }
        }
    }
}

final class BoostLookaheadLimiter {
    static let lookaheadFrames = 256
    private let ring: DelayRing

    init(channels: Int) { ring = DelayRing(channels) }

    @discardableResult
    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int,
                 release: Float) -> Bool {
        guard frames > 0, channels > 0, channels <= ring.capacity else { return false }
        ring.prepare(channels)
        var frame = samples
        for _ in 0..<frames {
            let gain = ring.gain.advance(peak: framePeak(frame, width: channels), release: release, snap: false)
            DelayRing.exchange(frame, slot: ring.next(), count: channels, scale: gain)
            frame += channels
        }
        return true
    }
}

final class BoostLookaheadBufferListLimiter {
    private struct Plane {
        var data: UnsafeMutablePointer<Float>
        let width: Int
    }

    private let ring: DelayRing
    private let planes: UnsafeMutablePointer<Plane>

    init(channelCapacity: Int) {
        ring = DelayRing(channelCapacity)
        planes = .allocate(capacity: ring.capacity)
    }

    deinit { planes.deallocate() }

    func reset() { ring.invalidate() }
    var isIdle: Bool { ring.gain.idle }

    private func quietBlock(count: Int, frames: Int) -> Bool {
        guard ring.primed && isIdle else { return false }
        for i in 0..<count {
            let plane = planes[i]
            var peak: Float = 0
            vDSP_maxmgv(plane.data, 1, &peak, vDSP_Length(frames * plane.width))
            guard peak <= BoostLimiter.ceiling else { return false }
        }
        return true
    }

    @discardableResult
    func process(_ buffers: UnsafeMutableAudioBufferListPointer,
                 frames: Int,
                 release: Float) -> Bool {
        guard frames > 0 else { return false }
        var used = 0
        var width = 0
        for i in 0..<buffers.count {
            let buffer = buffers[i]
            let count = Int(buffer.mNumberChannels)
            guard count > 0, let data = buffer.mData else { continue }
            guard count <= ring.capacity - width else { return false }
            planes[used] = Plane(data: data.assumingMemoryBound(to: Float.self), width: count)
            used += 1
            width += count
        }
        guard used > 0 else { return false }
        ring.prepare(width)
        let bypass = quietBlock(count: used, frames: frames)
        for _ in 0..<frames {
            var scale: Float?
            if !bypass {
                var peak: Float = 0
                for i in 0..<used {
                    let plane = planes[i]
                    peak = max(peak, framePeak(plane.data, width: plane.width))
                }
                scale = ring.gain.advance(peak: peak, release: release, snap: true)
            }
            var slot = ring.next()
            for i in 0..<used {
                let plane = planes[i]
                DelayRing.exchange(plane.data, slot: slot, count: plane.width, scale: scale)
                planes[i].data += plane.width
                slot += plane.width
            }
        }
        return true
    }
}

/// Zero-lookahead fallback for an unexpected output shape. It still links all
/// buffers, so the whole callback has one latency and one gain.
struct BoostBufferListLimiter {
    private var detector = PeakDetector()

    mutating func process(_ buffers: UnsafeMutableAudioBufferListPointer,
                          frames: Int,
                          release: Float) {
        guard frames > 0 else { return }
        for frame in 0..<frames {
            var loudest: Float = 0
            for buffer in buffers {
                let width = Int(buffer.mNumberChannels)
                guard width > 0, let data = buffer.mData else { continue }
                let start = data.assumingMemoryBound(to: Float.self) + frame * width
                loudest = max(loudest, framePeak(start, width: width))
            }
            guard let gain = detector.scale(loudest, release: release) else { continue }
            for buffer in buffers {
                let width = Int(buffer.mNumberChannels)
                guard width > 0, let data = buffer.mData else { continue }
                let start = data.assumingMemoryBound(to: Float.self) + frame * width
                for c in 0..<width { start[c] *= gain }
            }
        }
    }
}
