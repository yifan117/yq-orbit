// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Unify sampling and click envelopes, process motion in runs.
// Modified by YQ Software Solutions on 2026-12-20 — Resolve the latest live click before computing ring progress.

import CoreGraphics
import Foundation

/// The maths behind the two effects that make a recording read as produced:
/// a pointer that glides instead of jittering, and a picture that leans in
/// when something is clicked.
///
/// All of it is pure and offline, which is the whole advantage: the recording
/// is already finished, so the smoothing can look at the future as well as the
/// past. A filter that only sees the past buys smoothness with lag, and lag is
/// exactly what makes a smoothed pointer feel wrong.
enum RecorderMotion {

    // MARK: - Track

    struct Sample: Equatable {
        /// Seconds from the start of the recording.
        var time: Double
        /// Position inside the recorded area, 0...1, top-left origin. Storing
        /// it normalized means a later crop or a different export size cannot
        /// invalidate the track.
        var point: CGPoint
        /// Which pointer image was on screen, as an index into the track's
        /// shape table. The pointer changes over text, over a link and at a
        /// window edge, and a recording that ignores that looks wrong in a way
        /// people notice immediately without being able to name.
        var shapeIndex: Int
        /// Whether the system was showing a pointer at all. Hiding it happens
        /// constantly, while typing and during full-screen video, and it does
        /// not change which shape is current, so it has to be recorded on its
        /// own or the export paints a pointer over moments that had none.
        var isPointerVisible: Bool

        init(time: Double,
             point: CGPoint,
             shapeIndex: Int = 0,
             isPointerVisible: Bool = true) {
            self.time = time
            self.point = point
            self.shapeIndex = shapeIndex
            self.isPointerVisible = isPointerVisible
        }
    }

    struct Click: Equatable {
        var time: Double
        var isDown: Bool
    }

    // MARK: - Uniform grid

    /// Emit each frame in the interval owned by a sample. An exact tie
    /// passes to the last sample at that timestamp. Only position interpolates.
    private static func grid<Value>(_ samples: [Sample], rate: Int, duration: Double,
                                    empty: Value,
                                    value: (Sample, Sample?, Double) -> Value) -> [Value] {
        let fps = Double(max(rate, 1))
        let count = max(1, Int((duration * fps).rounded()))
        guard !samples.isEmpty else { return Array(repeating: empty, count: count) }
        let step = 1 / fps
        var result: [Value] = []
        result.reserveCapacity(count)
        for i in samples.indices {
            let next = i + 1 < samples.count ? samples[i + 1] : nil
            while result.count < count {
                let time = Double(result.count) * step
                if let next, next.time <= time { break }
                result.append(value(samples[i], next, time))
            }
            if result.count == count { break }
        }
        return result
    }

    static func resampled(_ samples: [Sample], frameRate: Int, duration: Double) -> [CGPoint] {
        grid(samples, rate: frameRate, duration: duration, empty: .zero) { left, right, time in
            guard let right else { return left.point }
            let delta = right.time - left.time
            let fraction = delta > 0 ? min(1, max(0, (time - left.time) / delta)) : 0
            return interpolate(left.point, right.point, fraction)
        }
    }

    private static func interpolate(_ a: CGPoint, _ b: CGPoint, _ amount: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * amount, y: a.y + (b.y - a.y) * amount)
    }

    static func resampledVisibility(_ samples: [Sample],
                                    frameRate: Int,
                                    duration: Double) -> [Bool] {
        grid(samples, rate: frameRate, duration: duration, empty: true) { held, _, _ in
            held.isPointerVisible
        }
    }

    static func resampledShapes(_ samples: [Sample], frameRate: Int, duration: Double) -> [Int] {
        grid(samples, rate: frameRate, duration: duration, empty: 0) { held, _, _ in held.shapeIndex }
    }

    // MARK: - Zero-phase smoothing

    /// How far a smoothing preset lets the pointer lag behind the truth, as a
    /// cutoff in hertz. Lower is calmer.
    enum Smoothing: String, CaseIterable {
        case off, light, smooth, cinematic

        var cutoff: Double {
            switch self {
            case .off: return 0
            case .light: return 4.0
            case .smooth: return 2.0
            case .cinematic: return 1.2
            }
        }
    }

    static func sanitizedSmoothing(_ raw: String?) -> Smoothing {
        Smoothing(rawValue: raw ?? "") ?? .smooth
    }

    /// Running the same one-pole forward and then backward gives zero phase,
    /// but it also squares the magnitude response, so each pass has to be set
    /// wider than the cutoff we actually want. The factor is exact:
    /// 1 / sqrt(sqrt(2) - 1).
    static let filtfiltWidening = 1.553773974

    static func onePoleAlpha(cutoff: Double, dt: Double) -> Double {
        guard cutoff > 0, dt > 0 else { return 1 }
        return 1 - exp(-2 * .pi * cutoff * dt)
    }

    /// Constant left padding starts at equilibrium. Only the right pad
    /// needs storage, to seed the return pass after the last sample.
    static func filtfilt(_ values: [Double], alpha: Double) -> [Double] {
        guard values.count > 1, (0 < alpha && alpha < 1) else { return values }
        var state = values[0]
        func advance(_ sample: Double) -> Double {
            state += alpha * (sample - state)
            return state
        }
        var filtered = values.map(advance)
        let tail = min(values.count, max(1, Int((3 / alpha).rounded())))
        let boundary = values[values.count - 1]
        let padding = (0..<tail).map { _ in advance(boundary) }
        for sample in padding.reversed() { _ = advance(sample) }
        for i in filtered.indices.reversed() { filtered[i] = advance(filtered[i]) }
        return filtered
    }

    static func smoothedPath(_ points: [CGPoint],
                             smoothing: Smoothing,
                             frameRate: Int) -> [CGPoint] {
        guard smoothing != .off, points.count > 1 else { return points }
        let dt = 1.0 / Double(max(1, frameRate))
        let alpha = onePoleAlpha(cutoff: smoothing.cutoff * filtfiltWidening, dt: dt)
        let xs = filtfilt(points.map { Double($0.x) }, alpha: alpha)
        let ys = filtfilt(points.map { Double($0.y) }, alpha: alpha)
        return zip(xs, ys).map { CGPoint(x: $0, y: $1) }
    }

    // MARK: - Click anchoring

    /// A plain low-pass rounds corners, so the smoothed pointer is NOT on the
    /// button at the instant it is pressed, which is the single most visible
    /// way this effect can look broken. Around every press the path is blended
    /// back to the truth, and for the whole press-to-release it IS the truth,
    /// or a dragged thing would come away from the pointer.
    static let clickAnchorWindow: Double = 0.12

    static func anchorWeight(at time: Double, clicks: [Click]) -> Double {
        var cursor = 0
        return anchorWeight(at: time, clicks: clicks, cursor: &cursor)
    }

    /// Requires `clicks` in ascending time order and, when `cursor` is
    /// carried across calls, ascending `time` too. It steps only past a
    /// release: a press weighs on every moment until its release arrives.
    static func anchorWeight(at time: Double, clicks: [Click], cursor: inout Int) -> Double {
        clickWeight(at: time, events: clicks, cursor: &cursor, punch: false)
    }

    /// Both effects hold through a drag. The punch winds up before a
    /// press and recovers after a paired release. Position snaps on either
    /// side of any event, including a release with no recorded press.
    private static func clickWeight(at time: Double, events: [Click],
                                    cursor: inout Int, punch: Bool) -> Double {
        let window = punch ? pressPunchWindow : clickAnchorWindow
        var held: Double?
        var peak = 0.0
        for i in cursor..<events.count {
            let event = events[i]
            let t = event.time
            if held == nil && t > time + window { break }
            if !punch && abs(t - time) <= window {
                peak = max(peak, smoothstep(1 - abs(t - time) / window))
            }
            if event.isDown {
                held = t
                if punch, time >= t - window, time <= t {
                    peak = max(peak, smoothstep((time - (t - window)) / window))
                }
                continue
            }
            if let start = held {
                if time >= start && time <= t { peak = 1 }
                if punch, time > t, time <= t + window {
                    peak = max(peak, smoothstep(1 - (time - t) / window))
                }
                held = nil
            }
            if t + window < time { cursor = i + 1 }
        }
        if let final = events.last, final.isDown, final.time <= time { return 1 }
        return punch ? min(1, peak) : peak
    }

    static func anchored(_ smoothed: [CGPoint],
                         raw: [CGPoint],
                         clicks: [Click],
                         frameRate: Int) -> [CGPoint] {
        guard !clicks.isEmpty, smoothed.count == raw.count else { return smoothed }
        let step = 1.0 / Double(max(1, frameRate))
        var cursor = 0
        return smoothed.indices.map { index in
            let weight = anchorWeight(at: Double(index) * step, clicks: clicks, cursor: &cursor)
            guard weight > 0 else { return smoothed[index] }
            return interpolate(smoothed[index], raw[index], weight)
        }
    }

    // MARK: - Shaking

    /// Shaking the mouse to find the pointer is a gesture, not noise: a
    /// low-pass turns it into a blurry wobble. Inside a shake the raw path is
    /// used untouched.
    static let shakeWindow: Double = 0.1
    static let shakeDistance: Double = 0.015
    static let shakeReversals = 3

    static func isShaking(_ points: [CGPoint], around index: Int, frameRate: Int) -> Bool {
        let frames = Int((shakeWindow * Double(max(1, frameRate))).rounded())
        let radius = max(1, frames / 2)
        let first = max(0, index - radius)
        let last = min(points.count - 1, index + radius)
        guard last - first > shakeReversals else { return false }

        // A vertical step contributes distance but cannot reverse the
        // horizontal direction.
        var distance: CGFloat = 0
        var rightward: Bool?
        var turns = 0
        for i in first..<last {
            let dx = points[i + 1].x - points[i].x
            let dy = points[i + 1].y - points[i].y
            distance += (dx * dx + dy * dy).squareRoot()
            if dx > 0 || dx < 0 {
                if let prior = rightward, prior != (dx > 0) { turns += 1 }
                rightward = dx > 0
            }
        }
        return turns >= shakeReversals && distance > shakeDistance * 4
    }

    // MARK: - Easing

    static func smoothstep(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x * x * (3 - 2 * x)
    }

    /// Second derivative zero at both ends too. This is the one that reads as
    /// expensive, so it drives the zoom amount.
    static func smootherstep(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x * x * x * (10 - 15 * x + 6 * x * x)
    }

    /// How solid something laid over the picture is at a moment, eased at both
    /// ends so it never appears or vanishes on a single frame. A block too
    /// short to hold the whole ramp gets a shorter one rather than none.
    static func overlayOpacity(at time: Double,
                               start: Double,
                               end: Double,
                               fade: Double) -> Double {
        let duration = end - start
        guard duration > 0, time >= start, time <= end else { return 0 }
        let ramp = min(fade, duration / 2)
        guard ramp > 0 else { return 1 }
        if time < start + ramp { return smoothstep((time - start) / ramp) }
        if time > end - ramp { return smoothstep((end - time) / ramp) }
        return 1
    }

    // MARK: - Zoom segments

    struct ZoomSegment: Equatable {
        var start: Double
        var end: Double

        var duration: Double { max(0, end - start) }
    }

    /// Because the recording is already finished, the zoom can start BEFORE
    /// the click that causes it. That pre-roll is what makes the effect look
    /// deliberate instead of reactive, and it is impossible to do live.
    static let zoomLeadIn: Double = 0.3
    static let zoomHold: Double = 2.5
    static let zoomMinimumDuration: Double = 0.9
    /// The press that stops the recording must never cause a zoom.
    static let zoomIgnoreTail: Double = 1.0
    static let zoomEndMargin: Double = 0.8
    /// Typing after a click belongs to that click's zoom. The wider start
    /// window covers the natural pause between focusing a field and writing.
    static let typingZoomTail: Double = 1.4
    static let typingZoomContinuation: Double = 8.0

    static func zoomSegments(clicks: [Click],
                             typingTimes: [Double] = [],
                             duration: Double) -> [ZoomSegment] {
        guard duration > 0 else { return [] }
        let times = clicks.compactMap { click -> Double? in
            guard click.isDown, click.time < duration - zoomIgnoreTail else { return nil }
            return click.time
        }.sorted()
        guard var first = times.first else { return [] }

        // Form groups on the press clock before typing extends any group.
        func start(_ press: Double) -> Double { max(0.001, press - zoomLeadIn) }
        var last = first
        var groups: [ZoomSegment] = []
        for t in times.dropFirst() {
            if start(t) - (last + zoomHold) > zoomHold {
                groups.append(ZoomSegment(start: start(first), end: last + zoomHold))
                first = t
            }
            last = t
        }
        groups.append(ZoomSegment(start: start(first), end: last + zoomHold))

        // A keystroke belongs to the latest group already started. An older
        // group's tail can only have been extended before that group began.
        var current = 0
        for t in typingTimes.filter(\.isFinite).sorted() {
            while current + 1 < groups.count && groups[current + 1].start <= t {
                current += 1
            }
            guard t >= groups[current].start,
                  t <= groups[current].end + typingZoomContinuation else { continue }
            groups[current].end = max(groups[current].end, t + typingZoomTail)
        }
        let limit = max(0, duration - zoomEndMargin)
        for i in groups.indices { groups[i].end = min(limit, groups[i].end) }
        return groups.filter { $0.duration >= zoomMinimumDuration }
    }

    static let zoomRampIn: Double = 0.42
    static let zoomRampOut: Double = 0.65

    static func zoomProgress(at time: Double, segments: [ZoomSegment]) -> Double {
        for segment in segments where time >= segment.start - 0.001 && time <= segment.end + zoomRampOut {
            if time <= segment.start + zoomRampIn {
                return smootherstep((time - segment.start) / zoomRampIn)
            }
            if time >= segment.end {
                return smootherstep(1 - (time - segment.end) / zoomRampOut)
            }
            return 1
        }
        return 0
    }

    // MARK: - Viewport

    /// The zoomed viewport is parameterized by where it sits in its OWN travel
    /// range rather than by an absolute origin, so it is inside the frame by
    /// construction: no clamping afterwards, and therefore no visible sticking
    /// when the pointer reaches an edge.
    static let edgeBand: Double = 0.25

    static func travelParameter(focus: Double) -> Double {
        let band = edgeBand
        return min(1, max(0, (focus - band) / (1 - 2 * band)))
    }

    /// Travel for a spot somebody aimed at by hand. Deliberately NOT the
    /// automatic formula: that one has an edge band so following the pointer
    /// stays calm, and it would quietly move a hand-picked target sitting near
    /// an edge, which arrives as "it did not zoom where I clicked".
    static func travelParameter(exactFocus focus: Double, zoom: Double) -> Double {
        let visible = 1 / max(1, zoom)
        let span = 1 - visible
        guard span > 0.0001 else { return 0.5 }
        return min(1, max(0, (focus - visible / 2) / span))
    }

    /// Top-left origin of the visible part of the frame, in 0...1.
    static func viewportOrigin(travel: CGPoint, zoom: Double) -> CGPoint {
        let span = max(0, 1 - 1 / max(1, zoom))
        return CGPoint(x: min(1, max(0, travel.x)) * span,
                       y: min(1, max(0, travel.y)) * span)
    }

    // MARK: - Focus clusters

    /// Aiming at the live pointer makes the picture drift constantly and reads
    /// as seasickness. Samples are grouped into boxes sized as a fraction of
    /// what is CURRENTLY visible, and the zoom aims at the centre of the group
    /// it is in. Wider than tall on purpose: sideways travel reads as normal,
    /// vertical travel is what turns the stomach.
    static let clusterWidthFraction: Double = 0.5
    static let clusterHeightFraction: Double = 0.7

    struct FocusCluster: Equatable {
        var time: Double
        var center: CGPoint
    }

    static func focusClusters(_ points: [CGPoint],
                              frameRate: Int,
                              zoom: Double) -> [FocusCluster] {
        let tick = 1 / Double(max(frameRate, 1))
        let width = clusterWidthFraction / max(1, zoom)
        let height = clusterHeightFraction / max(1, zoom)
        var result: [FocusCluster] = []
        var start = 0
        while start < points.count {
            var box = CGRect(origin: points[start], size: .zero)
            var next = start + 1
            while next < points.count {
                let candidate = box.union(CGRect(origin: points[next], size: .zero))
                guard candidate.width <= width, candidate.height <= height else { break }
                box = candidate
                next += 1
            }
            let focus = CGPoint(x: box.midX, y: box.midY)
            result.append(FocusCluster(time: Double(start) * tick, center: focus))
            start = next
        }
        return result
    }

    static func focus(at time: Double, clusters: [FocusCluster]) -> CGPoint {
        var cursor = 0
        return focus(at: time, clusters: clusters, cursor: &cursor)
    }

    /// Requires `clusters` in ascending time order and, when `cursor` is
    /// carried across calls, ascending `time` too.
    static func focus(at time: Double, clusters: [FocusCluster], cursor: inout Int) -> CGPoint {
        guard let first = clusters.first else { return CGPoint(x: 0.5, y: 0.5) }
        var current = cursor == 0 ? first.center : clusters[cursor - 1].center
        while cursor < clusters.count, clusters[cursor].time <= time {
            current = clusters[cursor].center
            cursor += 1
        }
        return current
    }

    // MARK: - Spring

    /// A critically damped spring, stepped at a fixed rate. The zoom retargets
    /// while it is moving, and a spring carries its velocity across a retarget,
    /// where a fixed-duration curve would have to restart and pop.
    struct Spring: Equatable {
        var value: Double
        var velocity: Double = 0

        static let stiffness: Double = 200
        static let mass: Double = 2.25
        static let damping: Double = 40

        mutating func step(toward target: Double, dt: Double) {
            guard dt > 0 else { return }
            let acceleration = (Self.stiffness * (target - value) - Self.damping * velocity)
                / Self.mass
            velocity += acceleration * dt
            value += velocity * dt
        }
    }

    /// Runs a spring over a whole timeline in fixed small steps, which keeps
    /// the result identical no matter what frame rate the export uses.
    static func springed(_ targets: [Double], frameRate: Int) -> [Double] {
        guard targets.count > 1 else { return targets }
        // Build one frame's integration schedule, including any fractional
        // step at its end, and reuse it across the entire path.
        let period = 1 / Double(max(1, frameRate))
        let quantum = 1.0 / 240
        var schedule: [Double] = []
        var elapsed = 0.0
        while elapsed < period {
            schedule.append(min(period - elapsed, quantum))
            elapsed += quantum
        }
        var state = Spring(value: targets[0])
        return targets.map { target in
            for dt in schedule { state.step(toward: target, dt: dt) }
            return state.value
        }
    }

    // MARK: - Standing still

    /// A pointer parked in a corner for the whole video is the thing that
    /// makes a recording look like a recording. It fades out after a while of
    /// not moving and comes back before it moves again, which is only possible
    /// because the whole path is known before any of it is drawn.
    static let idleDelay: Double = 2.5
    static let idleFadeOut: Double = 0.4
    static let idleFadeIn: Double = 0.25
    /// Below this much travel per frame the pointer counts as parked.
    static let idleTravel: Double = 0.0006

    static func pointerOpacity(_ points: [CGPoint], frameRate: Int) -> [Double] {
        guard points.count > 1 else { return [1] }
        let tick = 1 / Double(max(1, frameRate))
        // Store only the time since movement. Consume it in reverse and
        // replace each entry with its final opacity once the next move is known.
        var channel = Array(repeating: 0.0, count: points.count)
        for i in points.indices.dropFirst() {
            let dx = points[i].x - points[i - 1].x
            let dy = points[i].y - points[i - 1].y
            if (dx * dx + dy * dy).squareRoot() > idleTravel { continue }
            channel[i] = channel[i - 1] + tick
        }
        var lead = Double.infinity
        for i in channel.indices.reversed() {
            let idle = channel[i]
            let fade = min(1, max(0, (idle - idleDelay) / idleFadeOut))
            let wake = max(0, 1 - lead / idleFadeIn)
            channel[i] = 1 - smoothstep(fade - wake)
            lead = idle == 0 ? 0 : lead + tick
        }
        return channel
    }

    // MARK: - Click feedback

    /// The pointer presses in and comes back. It reads as a physical click and
    /// costs one multiply, and because the recording is finished the press can
    /// begin before the button actually goes down.
    static let pressPunchWindow: Double = 0.13
    static let pressPunchScale: Double = 0.8

    static func pressScale(at time: Double, clicks: [Click]) -> Double {
        var cursor = 0
        return pressScale(at: time, clicks: clicks, cursor: &cursor)
    }

    /// Requires `clicks` in ascending time order and, when `cursor` is
    /// carried across calls, ascending `time` too.
    static func pressScale(at time: Double, clicks: [Click], cursor: inout Int) -> Double {
        let weight = clickWeight(at: time, events: clicks, cursor: &cursor, punch: true)
        return 1 - (1 - pressPunchScale) * weight
    }

    static let ringDuration: Double = 0.4
    static let ringRadius: Double = 22

    static func ringProgress(at time: Double, clicks: [Click]) -> Double? {
        var cursor = 0
        return ringProgress(at: time, clicks: clicks, cursor: &cursor)
    }

    /// Requires `clicks` in ascending time order and, when `cursor` is
    /// carried across calls, ascending `time` too.
    static func ringProgress(at time: Double, clicks: [Click], cursor: inout Int) -> Double? {
        // Retire releases as well as presses, but keep the exact last frame.
        // A burst restarts one ring. Resolve its start before normalising once.
        var latestPress: Double?
        for i in clicks.indices.dropFirst(cursor) {
            let event = clicks[i]
            if event.time > time { break }
            if time - event.time > ringDuration {
                cursor = i + 1
            } else if event.isDown {
                latestPress = max(latestPress ?? event.time, event.time)
            }
        }
        return latestPress.map { (time - $0) / ringDuration }
    }
}
