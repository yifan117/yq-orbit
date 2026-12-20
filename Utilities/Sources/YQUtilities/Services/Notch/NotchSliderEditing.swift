// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Updated 20 December 2026 by YQ Software Solutions. Separated fader direction decisions from level updates.

/// Keyboard and accessibility actions have no mouse-tracking callbacks. They
/// form a complete edit around the value write; dragging keeps its one shared
/// edit open until the native cell finishes tracking.
struct NotchSliderEditing {
    private var tracking = false

    mutating func trackingChanged(_ value: Bool, onEditingChanged: ((Bool) -> Void)?) {
        guard tracking != value else { return }
        tracking = value
        onEditingChanged?(value)
    }

    func valueChanged(_ update: () -> Void, onEditingChanged: ((Bool) -> Void)?) {
        let callback = tracking ? nil : onEditingChanged
        callback?(true)
        update()
        callback?(false)
    }
}

/// A level that moves outside the slider, from a key or another surface,
/// eases to its new place instead of jumping there, starting from wherever
/// the bar is drawn.
struct NotchSliderEasing {
    static let duration: Double = 0.22
    let from: Double
    let to: Double
    let start: Double

    /// A change eases only on a slider that asks for it, is on screen and
    /// is not being dragged, and never with reduced motion. A slider just
    /// made, or in a window that is not visible, starts at its level.
    static func eases(enabled: Bool, onScreen: Bool, reduceMotion: Bool, tracking: Bool) -> Bool {
        enabled && onScreen && !reduceMotion && !tracking
    }

    /// The value drawn at `time`, ending on `to` exactly.
    func value(at time: Double) -> (value: Double, done: Bool) {
        let progress = min(1, max(0, (time - start) / Self.duration))
        guard progress < 1 else { return (to, true) }
        let eased = 1 - (1 - progress) * (1 - progress) * (1 - progress)
        return (from + (to - from) * eased, false)
    }
}

/// A scroll over a level bar moves it, so it can be set without dragging.
/// Up and right raise it whichever way content scrolls. A wheel notch is one
/// step, like a volume key; a trackpad moves it with the fingers. A trackpad
/// gesture belongs to the bar only when it starts there: a list scrolling
/// under a still pointer keeps scrolling, and the momentum of a flick that
/// moved the bar is swallowed rather than moving the bar or the list.
/// A vertical fader answers only to vertical movement. A trackpad gesture on
/// one picks its axis once, after a little travel: a swipe that is not clearly
/// vertical belongs to the strip around the fader for the rest of the gesture,
/// so scrolling past a level can never change it.
struct SliderScroll {
    enum Phase { case none, began, changed, ended, momentum }
    enum Outcome: Equatable { case pass, hold, move(Double) }

    static let wheelStep = 0.05
    /// Two hundred points of finger travel cross the whole range.
    static let pointStep = 0.005
    /// Trackpads may send one phaseless event between the lift and momentum.
    static let liftGap = 0.35
    /// Finger travel a fader waits for before it picks the gesture's axis.
    static let axisTravel = 6.0
    /// How much steeper than sideways a swipe must be to move a fader. Doubt
    /// goes to the strip, which only scrolls, rather than to the level.
    static let verticalBias = 1.5
    /// Reversals under the threshold can last indefinitely. Give those to the
    /// strip before the control has to keep more native movement events.
    static let maxPendingSamples = 64

    var verticalOnly = false

    private struct Probe {
        var x = 0.0
        var y = 0.0
        var samples = 0

        enum Decision { case waitForAxis, release, accept(Double) }

        mutating func inspect(dx: Double, dy: Double) -> Decision {
            x += dx
            y += dy
            if dx != 0 || dy != 0 { samples += 1 }
            if max(abs(x), abs(y)) >= axisTravel {
                return isSideways(dx: x, dy: y) ? .release : .accept(y)
            }
            return samples < maxPendingSamples ? .waitForAxis : .release
        }
    }

    private enum Session {
        case idle
        // Keep the requested level while the underlying device catches up.
        case dragging(level: Double, probe: Probe?)
        case tail(Outcome, since: Double)
    }
    private var session = Session.idle
    var isChoosingAxis: Bool {
        if case .dragging(_, .some) = session { return true }
        return false
    }

    static func step(dx: Double, dy: Double, precise: Bool, inverted: Bool) -> Double {
        let up = dy * (inverted ? -1 : 1)
        let right = dx * (inverted ? 1 : -1)
        let amount = abs(dx) > abs(dy) ? right : up
        guard amount.isFinite, amount != 0 else { return 0 }
        return precise ? amount * pointStep : (amount > 0 ? wheelStep : -wheelStep)
    }

    private static func isSideways(dx: Double, dy: Double) -> Bool {
        abs(dy) < abs(dx) * verticalBias
    }

    mutating func handle(_ phase: Phase, dx: Double, dy: Double, precise: Bool, inverted: Bool,
                         timestamp: Double, current: Double, range: ClosedRange<Double>) -> Outcome {
        switch phase {
        case .began:
            session = .dragging(level: current, probe: verticalOnly ? Probe() : nil)
        case .changed:
            guard case .dragging = session else {
                session = verticalOnly ? .tail(.pass, since: timestamp) : .idle
                return .pass
            }
        case .ended, .momentum:
            return finish(phase, at: timestamp)
        case .none:
            if case .tail(let outcome, let lift) = session {
                if precise, timestamp >= lift, timestamp - lift <= Self.liftGap {
                    return outcome
                }
                session = .idle
            }
        }

        guard case .dragging(let level, let probe) = session else {
            if verticalOnly && Self.isSideways(dx: dx, dy: dy) { return .pass }
            return movement(from: current, range: range, dx: dx, dy: dy, precise: precise, inverted: inverted)
        }

        var pending = probe
        var rise = dy
        if verticalOnly, var travel = probe {
            switch travel.inspect(dx: dx, dy: dy) {
            case .waitForAxis:
                session = .dragging(level: level, probe: travel)
                return .hold
            case .release:
                session = .tail(.pass, since: timestamp)
                return .pass
            case .accept(let total):
                pending = nil
                rise = total
            }
        }
        let result = movement(from: level, range: range, dx: dx, dy: rise, precise: precise, inverted: inverted)
        if case .move(let next) = result {
            session = .dragging(level: next, probe: pending)
        } else {
            session = .dragging(level: level, probe: pending)
        }
        return result
    }

    private mutating func finish(_ phase: Phase, at time: Double) -> Outcome {
        switch session {
        case .dragging(_, let probe):
            // A lift before axis selection gives the buffered events back to the strip.
            let disposition: Outcome = probe == nil ? .hold : .pass
            session = .tail(disposition, since: time)
            return disposition
        case .tail(.hold, _) where phase == .momentum:
            return .hold
        default:
            if verticalOnly { session = .tail(.pass, since: time) }
            return .pass
        }
    }

    private func movement(from level: Double, range: ClosedRange<Double>, dx: Double, dy: Double,
                          precise: Bool, inverted: Bool) -> Outcome {
        let fraction = Self.step(dx: verticalOnly ? 0 : dx, dy: dy, precise: precise, inverted: inverted)
        let length = range.upperBound - range.lowerBound
        guard fraction != 0 && length > 0 && length.isFinite else { return .hold }
        let origin = level.isFinite ? level : range.lowerBound
        return .move(min(range.upperBound, max(range.lowerBound, origin + fraction * length)))
    }
}
