// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// YQ modification 2026-12-20 — Share trimmed intervals and zoom editing constraints.
// YQ modification 2026-12-20 — Reuse the compiled time map for editor seeks through cut regions.

import CoreGraphics
import Foundation

/// A block that can be picked up and stretched on a lane: a caption, a
/// picture, a blur. They behave identically on the timeline, so one
/// implementation of moving and stretching serves every kind.
protocol RecorderTimelineBlock {
    var id: UUID { get }
    var start: Double { get set }
    var end: Double { get set }
    var duration: Double { get }
}

/// The editable timeline: what is kept, what is cut out of the middle, and
/// where the picture leans in.
///
/// Everything is keyed in the RECORDING's own time, never in the finished
/// video's time. That single choice is what makes cutting a piece out of the
/// middle safe: the pointer track, the zooms and anything else keyed to time
/// all keep pointing at the same moments, and only one function has to know
/// how the two clocks line up.
enum RecorderTimeline {

    // MARK: - Pieces

    /// A stretch of the recording that is thrown away.
    struct Cut: Codable, Equatable {
        var start: Double
        var end: Double

        var duration: Double { max(0, end - start) }
    }

    /// One lean-in. Generated from a click to begin with, then owned by
    /// whoever touches it: the recorder never quietly regenerates these,
    /// because that is how an editor loses somebody's work.
    struct ZoomSegment: Codable, Equatable, Identifiable {
        var id: UUID
        var start: Double
        var end: Double
        var amount: Double
        /// Where it looks, in the recorded area's own 0...1 space. Nil means
        /// follow the pointer, which is what an automatic zoom does.
        var focusX: Double?
        var focusY: Double?

        init(id: UUID = UUID(),
             start: Double,
             end: Double,
             amount: Double,
             focusX: Double? = nil,
             focusY: Double? = nil) {
            self.id = id
            self.start = start
            self.end = end
            self.amount = amount
            self.focusX = focusX
            self.focusY = focusY
        }

        var duration: Double { max(0, end - start) }

        var followsPointer: Bool { focusX == nil || focusY == nil }

        var focus: CGPoint? {
            guard let focusX, let focusY else { return nil }
            return CGPoint(x: focusX, y: focusY)
        }
    }

    /// Short enough to be a beat, long enough to be seen. A drag that would
    /// make a piece shorter than this stops instead of producing something
    /// that cannot be grabbed again.
    static let minimumSegment: Double = 0.4
    static let minimumCut: Double = 0.1

    // MARK: - Normalizing

    /// Cuts, in order, merged where they touch, inside the recording, and
    /// never so short that they would be invisible.
    static func normalized(cuts: [Cut], duration: Double) -> [Cut] {
        guard duration > 0 else { return [] }
        var intervals: [Cut] = []
        for cut in cuts where cut.start.isFinite && cut.end.isFinite {
            let clipped = Cut(start: max(0, cut.start), end: min(duration, cut.end))
            if clipped.duration >= minimumCut { intervals.append(clipped) }
        }
        intervals.sort { $0.start < $1.start }
        // Compact the union in place. The prefix through tail is disjoint.
        guard !intervals.isEmpty else { return [] }
        var tail = 0
        for i in intervals.indices.dropFirst() {
            let next = intervals[i]
            if next.start > intervals[tail].end {
                tail += 1
                intervals[tail] = next
            } else if next.end > intervals[tail].end {
                intervals[tail].end = next.end
            }
        }
        intervals.removeSubrange((tail + 1)...)
        return intervals
    }

    /// Zooms in order and never overlapping. An overlap is resolved by moving
    /// the later one's start, not by dropping either: the person put both
    /// there on purpose.
    static func normalized(segments: [ZoomSegment], duration: Double) -> [ZoomSegment] {
        guard duration > 0 else { return [] }
        // Sort by the clipped start so equally early segments keep input order.
        let ordered = segments.filter {
            $0.start.isFinite && $0.end.isFinite && $0.amount.isFinite
        }.sorted { max(0, $0.start) < max(0, $1.start) }
        var accepted: [ZoomSegment] = []
        var available = 0.0
        for var zoom in ordered {
            zoom.start = max(available, zoom.start)
            zoom.end = min(duration, zoom.end)
            guard zoom.duration >= minimumSegment else { continue }
            zoom.amount = RecorderSupport.sanitizedZoomAmount(zoom.amount)
            zoom.focusX = zoom.focusX.map { min(1, max(0, $0)) }
            zoom.focusY = zoom.focusY.map { min(1, max(0, $0)) }
            accepted.append(zoom)
            available = zoom.end
        }
        return accepted
    }

    // MARK: - What is kept

    /// Compile the holes once per edit. Output frames reuse the surviving spans.
    struct TimeMap {
        let ranges: [ClosedRange<Double>]
        private let fallback: Double

        init(trim: RecorderSupport.Trim, cuts: [Cut]) {
            fallback = trim.start
            guard trim.duration > 0 else { ranges = []; return }
            var kept: [ClosedRange<Double>] = []
            var head = trim.start
            func emit(until end: Double) {
                if end - head > 0.001 { kept.append(head...end) }
            }
            for cut in cuts.sorted(by: { $0.start < $1.start }) {
                let stop = min(cut.end, trim.end)
                guard stop > max(cut.start, trim.start), stop > head else { continue }
                emit(until: cut.start)
                head = stop
            }
            emit(until: trim.end)
            ranges = kept
        }

        var duration: Double {
            ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
        }

        func source(at output: Double) -> Double {
            // Subtract each span separately. Prefix sums round differently at
            // joins, where selecting the next frame could skip a privacy mask.
            var offset = max(0, output)
            for span in ranges {
                let length = span.upperBound - span.lowerBound
                if offset <= length { return span.lowerBound + offset }
                offset -= length
            }
            return ranges.last?.upperBound ?? fallback
        }

        func output(at source: Double) -> Double? {
            offset(for: source, snapping: false)
        }

        /// In a gap the editor jumps to the nearest surviving start. Prefer
        /// the first start on ties, including when all distances overflow.
        func seekOffset(for source: Double) -> Double? {
            offset(for: source, snapping: true)
        }

        private func offset(for source: Double, snapping: Bool) -> Double? {
            var nearest: (distance: Double, offset: Double)?
            var elapsed = 0.0
            for range in ranges {
                let delta = source - range.lowerBound
                if range.contains(source) { return elapsed + delta }
                if snapping, nearest == nil || abs(delta) < (nearest?.distance ?? .infinity) {
                    nearest = (abs(delta), elapsed)
                }
                if !(source > range.upperBound) { break }
                elapsed += range.upperBound - range.lowerBound
            }
            return nearest?.offset
        }
    }

    static func keptRanges(trim: RecorderSupport.Trim, cuts: [Cut]) -> [ClosedRange<Double>] {
        TimeMap(trim: trim, cuts: cuts).ranges
    }

    static func outputDuration(trim: RecorderSupport.Trim, cuts: [Cut]) -> Double {
        TimeMap(trim: trim, cuts: cuts).duration
    }

    static func sourceTime(forOutput output: Double,
                           trim: RecorderSupport.Trim,
                           cuts: [Cut]) -> Double {
        TimeMap(trim: trim, cuts: cuts).source(at: output)
    }

    static func outputTime(forSource source: Double,
                           trim: RecorderSupport.Trim,
                           cuts: [Cut]) -> Double? {
        TimeMap(trim: trim, cuts: cuts).output(at: source)
    }

    // MARK: - Evaluating

    /// How far into a lean-in the picture is at a moment of the recording,
    /// how strong that lean-in is, and where it is aimed. Nothing is happening
    /// when the progress is zero.
    struct ZoomState: Equatable {
        var progress: Double
        var amount: Double
        var focus: CGPoint?
    }

    /// The segment that OWNS this moment always wins over the one before it
    /// fading out. Two zooms that touch have to hand over directly: reading
    /// the earlier one's ramp-out first would zoom the picture all the way
    /// back out and then snap into the second one.
    static func zoomState(at time: Double, segments: [ZoomSegment]) -> ZoomState {
        evaluate(time, candidates: segments[...])
    }

    /// For ascending source times in a plan with normalised zooms. At
    /// most two candidates matter, the last zoom to end and the next one.
    static func zoomState(at time: Double, normalized segments: [ZoomSegment],
                          cursor: inout Int) -> ZoomState {
        while cursor < segments.count, segments[cursor].end < time { cursor += 1 }
        let window = max(0, cursor - 1)..<min(segments.count, cursor + 1)
        return evaluate(time, candidates: segments[window])
    }

    private static func evaluate(_ time: Double, candidates: ArraySlice<ZoomSegment>) -> ZoomState {
        let active = candidates.first { time >= $0.start - 0.001 && time <= $0.end }
        let selected = active ?? candidates.last {
            time > $0.end && time <= $0.end + RecorderMotion.zoomRampOut
        }
        guard let selected else { return ZoomState(progress: 0, amount: 1, focus: nil) }
        return state(of: selected, at: time)
    }

    private static func state(of segment: ZoomSegment, at time: Double) -> ZoomState {
        let rampIn = min(RecorderMotion.zoomRampIn, segment.duration / 2)
        let progress: Double
        if time >= segment.end {
            progress = RecorderMotion.smootherstep(
                1 - (time - segment.end) / RecorderMotion.zoomRampOut)
        } else if rampIn > 0, time <= segment.start + rampIn {
            progress = RecorderMotion.smootherstep((time - segment.start) / rampIn)
        } else {
            progress = 1
        }
        return ZoomState(progress: progress, amount: segment.amount, focus: segment.focus)
    }

    // MARK: - Generating and editing zooms

    /// The first set of zooms a recording gets, straight from its clicks.
    /// Produced ONCE, when a recording is opened and has none; after that they
    /// are the person's, and only an explicit ask rebuilds them.
    static func generatedSegments(clicks: [RecorderMotion.Click],
                                  typingTimes: [Double] = [],
                                  duration: Double,
                                  amount: Double) -> [ZoomSegment] {
        RecorderMotion.zoomSegments(clicks: clicks,
                                    typingTimes: typingTimes,
                                    duration: duration).map {
            ZoomSegment(start: $0.start, end: $0.end, amount: amount)
        }
    }

    /// Where a new zoom should go when the person adds one at the playhead:
    /// a comfortable default length, pushed off anything already there, and
    /// refused rather than squeezed when there is genuinely no room.
    static let addedSegmentLength: Double = 2.0

    static func slotForNewSegment(at time: Double,
                                  existing: [ZoomSegment],
                                  duration: Double) -> (start: Double, end: Double)? {
        guard duration > minimumSegment else { return nil }
        var cursor = max(0, min(time, duration - minimumSegment))
        func fit(before boundary: Double) -> (start: Double, end: Double)? {
            guard boundary - cursor >= minimumSegment else { return nil }
            return (cursor, min(boundary, cursor + addedSegmentLength))
        }

        // Walk through the whole cluster touching the playhead. The first
        // gap is decisive, even if a later one would be more comfortable.
        for zoom in existing.sorted(by: { $0.start < $1.start }) {
            if zoom.end <= cursor { continue }
            guard zoom.start <= cursor else { return fit(before: zoom.start) }
            cursor = zoom.end
        }
        return fit(before: duration)
    }

    /// Moving a whole segment, kept inside the recording and off its
    /// neighbours, so a drag can never produce an overlap to resolve later.
    static func moved(_ segment: ZoomSegment,
                      to start: Double,
                      among others: [ZoomSegment],
                      duration: Double) -> ZoomSegment {
        let room = bounds(of: segment, among: others, duration: duration)
        var result = segment
        result.start = max(room.lower, min(start, room.upper - segment.duration))
        result.end = result.start + segment.duration
        return result
    }

    private static func bounds(of segment: ZoomSegment, among others: [ZoomSegment],
                               duration: Double) -> (lower: Double, upper: Double) {
        others.reduce(into: (lower: 0.0, upper: duration)) { room, peer in
            guard peer.id != segment.id else { return }
            if peer.end <= segment.start { room.lower = max(room.lower, peer.end) }
            if peer.start >= segment.end { room.upper = min(room.upper, peer.start) }
        }
    }

    /// Dragging one edge. The opposite edge stays put and the segment can
    /// never be shortened past the point where it could be grabbed again.
    static func resized(_ segment: ZoomSegment,
                        edge: Edge,
                        to time: Double,
                        among others: [ZoomSegment],
                        duration: Double) -> ZoomSegment {
        var resized = segment
        let (lower, upper) = bounds(of: segment, among: others, duration: duration)
        switch edge {
        case .start:
            resized.start = max(lower, min(time, segment.end - minimumSegment))
        case .end:
            resized.end = min(upper, max(time, segment.start + minimumSegment))
        }
        return resized
    }

    enum Edge {
        case start
        case end
    }
}
