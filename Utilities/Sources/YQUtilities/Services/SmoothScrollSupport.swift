// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Track glide budgets per axis and share frame timing.

import Foundation
import CoreGraphics

/// Pure math for smooth mouse-wheel scrolling, kept free of AppKit so the
/// unit harness can pin it.
///
/// Each wheel event adds a distance to a per-axis budget. Animation frames
/// consume that budget according to elapsed time, so the same gesture has the
/// same shape on displays with different refresh rates.
enum SmoothScrollSupport {
    struct Axes: Equatable {
        let vertical: Double
        let horizontal: Double
    }

    struct Target: Equatable {
        let point: CGPoint
        let processID: Int32
        let windowNumber: Int
    }

    /// Only accepted wheel input updates the target. Moving the pointer while
    /// the tail runs leaves it alone; a fresh tick elsewhere starts a new glide.
    /// A hand on the mouse drifts between ticks, and a pointer still moving
    /// while the wheel turns covers about 8 pt per tick at 160 pt/s; resetting
    /// there threw half of every glide away. A tick within the tolerance in
    /// the same window extends the glide from its own point, so one that has
    /// already crossed into the next scroll area takes the glide with it.
    struct TargetLatch {
        static let driftTolerance: CGFloat = 24

        private(set) var target: Target?

        mutating func update(_ input: Target) -> Bool {
            defer { target = input }
            guard let target else { return true }
            return target.processID != input.processID
                || target.windowNumber != input.windowNumber
                || hypot(input.point.x - target.point.x, input.point.y - target.point.y) > Self.driftTolerance
        }

        mutating func reset() {
            target = nil
        }
    }

    struct Frame {
        let vertical: Double
        let horizontal: Double
        let finished: Bool
    }

    // Each axis can reverse, coast or finish independently.
    private struct Glide {
        var remaining = 0.0
        var budget = 0.0

        mutating func push(_ pixels: Double) {
            guard pixels.isFinite, pixels != 0 else { return }
            remaining = SmoothScrollSupport.carry(remaining, continuing: pixels) + pixels
            budget = abs(remaining)
        }

        mutating func advance(_ timing: Timing) -> Double {
            let emitted = timing.step(remaining, budget: budget)
            remaining -= emitted
            return emitted
        }
    }

    struct Engine {
        private var y = Glide()
        private var x = Glide()

        var remainingVertical: Double { y.remaining }
        var remainingHorizontal: Double { x.remaining }
        var glideVertical: Double { y.budget }
        var glideHorizontal: Double { x.budget }
        var isActive: Bool { y.remaining != 0 || x.remaining != 0 }

        mutating func add(vertical: Double, horizontal: Double) {
            y.push(vertical)
            x.push(horizontal)
        }

        mutating func advance(elapsed: TimeInterval, response: Int, coast: Int = 0) -> Frame {
            let timing = Timing(elapsed: elapsed, response: response, coast: coast)
            let up = y.advance(timing)
            let across = x.advance(timing)
            return Frame(vertical: up, horizontal: across, finished: !isActive)
        }

        mutating func reset() { self = Engine() }
    }

    /// Continuous devices already carry pixel distances. Discrete wheels use
    /// the user step per tick and follow the system Shift convention.
    static func distances(for event: CGEvent, continuous: Bool, shift: Bool,
                          lines: Int?, step: Double) -> Axes {
        func read(_ axis: ScrollWheelAxis) -> Double {
            let delta = ScrollWheelAxisDelta(event, axis: axis)
            if let lines {
                let amount = delta.cappedLines(continuous: continuous, linesPerNotch: lines)
                return continuous
                    ? continuousDistance(fixedPointDelta: amount, pointDelta: 0, step: step)
                    : amount
            }
            if continuous {
                return continuousDistance(fixedPointDelta: delta.fixedPoint,
                                          pointDelta: Double(delta.point), step: step)
            }
            return ticks(line: Double(delta.line), fixedPoint: delta.fixedPoint)
        }
        let input = axes(vertical: read(.vertical), horizontal: read(.horizontal),
                         shiftPressed: shift && !continuous)
        if continuous { return input }
        return Axes(vertical: input.vertical * step, horizontal: input.horizontal * step)
    }

    /// The timer is only a wakeup cadence; elapsed time controls the motion.
    static let frameInterval: TimeInterval = 1.0 / 60.0

    /// A long main-thread stall must not dump an entire old tail in one jump.
    /// Normal display cadences from 30 Hz upward remain unmodified.
    static let maximumFrameInterval: TimeInterval = 1.0 / 20.0

    /// Leftovers smaller than this are flushed in one final frame.
    static let finishThreshold: Double = 1.0

    /// Adjustable distance of one wheel tick, in pixels. Keeping the existing
    /// key and default preserves every current user's scrolling speed.
    static let stepRange = 20...100
    static let defaultStep = 40

    /// Higher response values make the glide follow the wheel sooner. The
    /// default keeps the former 60 Hz curve's initial movement while making
    /// the rest independent from the timer cadence.
    static let responseRange = 0...100
    static let defaultResponse = 65
    /// Extra glide length on top of the response curve. Zero reproduces the
    /// shipped curve exactly. Higher values leave the start of each tick as
    /// it is and slow only the landing, so the same distance coasts out
    /// longer without the wheel feeling any less direct.
    static let coastRange = 0...100
    static let defaultCoast = 0
    private static let slowResponseTime: TimeInterval = 0.16
    private static let fastResponseTime: TimeInterval = 0.04
    /// How much slower the very end of the glide runs at full coast, as a
    /// multiple of the response time. The landing slows gradually toward it,
    /// and even the slowest response settles a single tick in under a second.
    private static let fullCoastStretch = 3.0
    /// Time-based equivalent of the former one-point minimum at 60 Hz.
    private static let minimumGlideSpeed = 60.0

    /// The tick count of a discrete wheel event. High-resolution wheels
    /// report fractions of a line in the fixed-point field while the integer
    /// field truncates to zero, so the fixed-point value wins when present.
    static func ticks(line: Double, fixedPoint: Double) -> Double {
        fixedPoint != 0 ? fixedPoint : line
    }

    /// The pixel distance a continuous wheel event asks for. The whole-point
    /// field is already in points and is what apps themselves read, so it is
    /// the one to trust; the fixed-point field counts lines and only comes in
    /// when the driver left the point field empty, which is the case for a
    /// movement smaller than one point. Reading points first also means the
    /// distance never depends on how many points a line happens to be worth,
    /// a scale any process can change underneath us. The step then scales the
    /// result, which is what makes the speed setting work on mice whose driver
    /// reports the wheel this way, and the default step travels exactly what
    /// the system would have.
    static func continuousDistance(fixedPointDelta: Double,
                                   pointDelta: Double,
                                   step: Double) -> Double {
        guard fixedPointDelta.isFinite, pointDelta.isFinite, step.isFinite else { return 0 }
        let pixels = pointDelta != 0
            ? pointDelta
            : fixedPointDelta * ScrollWheelSupport.pointsPerLine
        return pixels * (step / Double(defaultStep))
    }

    /// The same distance once linear scrolling has settled what the event is
    /// worth: its notch count in lines, capped and multiplied out, converted
    /// the way a fixed-point delta is.
    static func linearContinuousDistance(fixedPointDelta: Double,
                                         pointDelta: Double,
                                         step: Double,
                                         linesPerNotch: Int) -> Double {
        let lines = ScrollWheelSupport.linearLines(
            ticks: ScrollWheelSupport.continuousTicks(fixedPointDelta: fixedPointDelta,
                                                      pointDelta: pointDelta),
            linesPerNotch: linesPerNotch)
        return continuousDistance(fixedPointDelta: lines, pointDelta: 0, step: step)
    }

    /// Splits a frame's distance into whole pixels to post and the fraction
    /// to carry into the next one. Rounding each frame on its own would drop
    /// up to half a pixel every time, which a fine-grained wheel feels as
    /// distance that never arrives.
    static func wholePixels(_ distance: Double, carry: Double) -> (pixels: Double, carry: Double) {
        let total = distance + carry
        guard total.isFinite else { return (0, 0) }
        let whole = total.rounded(.towardZero)
        return (whole, total - whole)
    }

    /// The last frame of a glide rounds its leftover out instead of carrying
    /// it forward, because there is no next frame to spend it in. Without
    /// this the glide lands up to a pixel short of what the wheel asked for,
    /// every single time.
    static func finalPixels(_ distance: Double, carry: Double) -> Double {
        let total = distance + carry
        guard total.isFinite else { return 0 }
        return total.rounded(.toNearestOrAwayFromZero)
    }

    /// Leftover fractions only help while the glide keeps its direction; a
    /// reversal drops them so the first pixel of the new direction is not
    /// eaten by what the old one left behind.
    static func carry(_ current: Double, continuing distance: Double) -> Double {
        directionsOppose(current, distance) ? 0 : current
    }

    private static func directionsOppose(_ lhs: Double, _ rhs: Double) -> Bool {
        lhs != 0 && rhs != 0 && (lhs < 0) != (rhs < 0)
    }

    /// A vertical wheel tick with Shift held scrolls sideways instead. That
    /// redirect normally happens at the receiver, so a continuous glide has
    /// to perform it before replacing the original tick. Measured against a scroll view:
    /// a tick of one line with Shift moves the content the same way a
    /// horizontal delta of the same sign does, so the tick keeps its sign. A
    /// wheel that already reports a horizontal axis is left alone so its
    /// native direction is preserved.
    static func axes(vertical: Double, horizontal: Double, shiftPressed: Bool) -> Axes {
        guard shiftPressed, vertical != 0, horizontal == 0 else {
            return Axes(vertical: vertical, horizontal: horizontal)
        }
        return Axes(vertical: 0, horizontal: vertical)
    }

    /// Exponential decay has the composition property needed here: two short
    /// elapsed intervals produce the same remaining distance as one interval
    /// with their combined duration.
    static func frameDelta(remaining: Double,
                           elapsed: TimeInterval,
                           response: Int,
                           coast: Int = 0,
                           glide: Double = 0) -> Double {
        Timing(elapsed: elapsed, response: response, coast: coast).step(remaining, budget: glide)
    }

    // Both glides use one time sample and one response curve per frame.
    private struct Timing {
        let seconds: Double
        let decayTime: Double
        let coast: Int

        init(elapsed: TimeInterval, response: Int, coast: Int) {
            seconds = elapsed.isFinite ? min(maximumFrameInterval, elapsed) : 0
            self.coast = coast
            let fraction = Double(sanitizedResponse(response) - responseRange.lowerBound)
                / Double(responseRange.upperBound - responseRange.lowerBound)
            decayTime = slowResponseTime - fraction * (slowResponseTime - fastResponseTime)
        }

        func step(_ remaining: Double, budget: Double) -> Double {
            guard seconds > 0, remaining.isFinite, remaining != 0 else { return 0 }
            let distance = abs(remaining)
            let stretch = coastStretch(coast: coast, remaining: distance, glide: budget)
            guard distance > finishThreshold / stretch else { return remaining }
            let floor = minimumGlideSpeed / stretch * seconds
            let decay = 1 - exp(-seconds / (decayTime * stretch))
            let movement = max(floor, distance * decay)
            if movement >= distance { return remaining }
            return remaining < 0 ? -movement : movement
        }
    }

    /// Clamps the persisted step to its allowed range (0 or garbage falls
    /// back to the default).
    static func sanitizedStep(_ value: Int) -> Int {
        guard value != 0 else { return defaultStep }
        return min(max(value, stepRange.lowerBound), stepRange.upperBound)
    }

    static func sanitizedResponse(_ value: Int) -> Int {
        min(max(value, responseRange.lowerBound), responseRange.upperBound)
    }

    /// One at the start of a tick, growing toward the full stretch as the
    /// glide nears its end. Without a known glide the shipped curve applies.
    static func coastStretch(coast: Int, remaining: Double, glide: Double) -> Double {
        guard glide.isFinite, glide > remaining, remaining >= 0 else { return 1 }
        let normalizedCoast = Double(sanitizedCoast(coast) - coastRange.lowerBound)
            / Double(coastRange.upperBound - coastRange.lowerBound)
        let travelled = 1 - remaining / glide
        return 1 + normalizedCoast * (fullCoastStretch - 1) * travelled * travelled
    }

    static func sanitizedCoast(_ value: Int) -> Int {
        min(max(value, coastRange.lowerBound), coastRange.upperBound)
    }
}
