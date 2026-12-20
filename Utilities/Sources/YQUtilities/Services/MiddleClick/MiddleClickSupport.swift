// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Model contact sequences independently of the event tap.
// YQ Software Solutions, 2026-12-20. Evaluate tap eligibility separately from duration, motion and typing limits.

import Foundation

/// What to do with an incoming physical trackpad press.
enum MiddleClickClickAction: Equatable {
    case transform
    case passThrough
    /// A second synthesized click right on the heels of a transformed one
    /// (tap-to-click fires an extra click as the fingers release): passing it
    /// through would open in the same tab, transforming it would open a
    /// second tab, so it is dropped.
    case swallow
}

enum MiddleClickSupport {
    /// How recent the last contact frame must be for its finger count to
    /// describe "now". Frames stream continuously while fingers touch the
    /// trackpad, so anything older means the fingers already lifted.
    static let fingerFreshness: TimeInterval = 0.25

    /// The fingers must have been resting this long before the press: a
    /// click that arrives together with the last finger's touchdown is a
    /// synthesized tap-to-click, not a press (a real press needs the fingers
    /// on the pad before the force builds up).
    static let minimumSettle: TimeInterval = 0.04

    /// Window after a transformed click in which another qualifying click is
    /// treated as a synthesizer bounce and dropped.
    static let repeatGuard: TimeInterval = 0.30

    /// Decides what an incoming press becomes. Only real presses count
    /// (owner decision: taps, swipes and resting fingers must never click),
    /// and while the system's own three-finger drag gesture is enabled it
    /// owns three-finger touches: it synthesizes clicks from unpressed
    /// contact that are indistinguishable from real presses here, so the
    /// press moves to four fingers, as the tap does (issue #2061).
    static func actionForClick(fingerCount: Int,
                               frameAge: TimeInterval,
                               settledFor: TimeInterval,
                               sinceLastTransformEnd: TimeInterval?,
                               systemDragGestureEnabled: Bool) -> MiddleClickClickAction {
        let pressFingers = systemDragGestureEnabled ? 4 : 3
        guard fingerCount == pressFingers, frameAge >= 0, frameAge <= fingerFreshness else {
            return .passThrough
        }
        if let sinceLastTransformEnd, sinceLastTransformEnd >= 0,
           sinceLastTransformEnd < repeatGuard {
            return .swallow
        }
        guard settledFor >= minimumSettle else { return .passThrough }
        return .transform
    }

    // MARK: - Tap to middle click (issue #161, opt-in)

    /// A touch that lasts longer than this is a rest or a press, not a tap.
    static let tapMaxDuration: TimeInterval = 0.35

    /// How far the fingers' average position may travel (normalized trackpad
    /// units, 0...1 across the pad) before the touch counts as a swipe. Space
    /// switching and Mission Control travel far past this.
    static let tapMovementLimit: Float = 0.03

    /// How much the fingers' spread (mean distance from their centroid) may
    /// change before the touch counts as a pinch. A pinch or spread keeps the
    /// centroid still, so the movement limit alone would let Launchpad and
    /// show-desktop gestures fire a phantom middle click.
    static let tapSpreadChangeLimit: Float = 0.04

    /// Briefly ignore tap candidates after ordinary typing so incidental
    /// trackpad contact cannot move focus while the user is entering text.
    static let tapKeyboardIdle: TimeInterval = 0.5

    /// Decides whether a finished touch was a deliberate tap. `tapFingers` is
    /// the user's chosen count (3 or 4); with the system three-finger drag
    /// gesture enabled a three-finger tap belongs to macOS, so only the
    /// four-finger option stays available.
    static func tapShouldFire(duration: TimeInterval,
                              maxMovement: Float,
                              maxSpreadChange: Float,
                              exceededFingerCount: Bool,
                              buttonPressedDuring: Bool,
                              positionUnavailable: Bool,
                              systemDragGestureEnabled: Bool,
                              tapFingers: Int,
                              secondsSinceLastKeyDown: TimeInterval = .infinity) -> Bool {
        let available = systemDragGestureEnabled ? 4...4 : 3...4
        guard available.contains(tapFingers),
              !exceededFingerCount && !buttonPressedDuring && !positionUnavailable else { return false }
        let withinTime = duration > 0 && duration <= tapMaxDuration
        let stationary = maxMovement <= tapMovementLimit && maxSpreadChange <= tapSpreadChangeLimit
        return withinTime && stationary && secondsSinceLastKeyDown >= tapKeyboardIdle
    }

    struct TapSequence {
        typealias Geometry = (center: (x: Float, y: Float), spread: Float)

        private struct Candidate {
            let fingers: Int
            let began: TimeInterval
            let origin: Geometry?
            var movement: Float = 0
            var spreadChange: Float = 0
            var clicked = false
            var missingFrame = false

            mutating func measure(_ sample: Geometry?) {
                guard let origin, let sample else {
                    missingFrame = true
                    return
                }
                let dx = abs(sample.center.x - origin.center.x)
                let dy = abs(sample.center.y - origin.center.y)
                movement = max(movement, max(dx, dy))
                spreadChange = max(spreadChange, abs(sample.spread - origin.spread))
            }
        }

        private var candidate: Candidate?
        // Extra fingers veto even a later landing at a configured count.
        private var overLimit = false

        mutating func buttonDown() {
            candidate?.clicked = true
        }

        mutating func update(count: Int, geometry: Geometry?, now: TimeInterval,
                             middle: Int, radial: Int, systemDrag: Bool,
                             keyboardIdle: @autoclosure () -> TimeInterval) -> Int? {
            if count == 0 {
                defer { self = Self() }
                guard let tap = candidate else { return nil }
                let accepted = MiddleClickSupport.tapShouldFire(
                    duration: now - tap.began, maxMovement: tap.movement,
                    maxSpreadChange: tap.spreadChange, exceededFingerCount: overLimit,
                    buttonPressedDuring: tap.clicked, positionUnavailable: tap.origin == nil || tap.missingFrame,
                    systemDragGestureEnabled: systemDrag, tapFingers: tap.fingers,
                    secondsSinceLastKeyDown: keyboardIdle())
                return accepted ? tap.fingers : nil
            }

            if count > max(middle, radial) { overLimit = true }
            guard !overLimit, count == middle || count == radial else { return nil }
            // Promotion starts a fresh measurement. A partial lift cannot
            // demote the candidate or contribute to its travel.
            if let current = candidate, current.fingers >= count {
                if current.fingers == count { candidate?.measure(geometry) }
            } else {
                candidate = Candidate(fingers: count, began: now, origin: geometry)
            }
            return nil
        }
    }

    /// The finger count whose tap opens the radial menu, or 0 for none. Only
    /// four fingers: macOS keeps no gesture of its own there, while three
    /// belong to Look Up and three-finger drag. A middle click already set to
    /// four fingers keeps them, so turning this on never changes it.
    static func radialMenuTapFingers(radialMenuWantsTap: Bool, middleClickTapFingers: Int) -> Int {
        radialMenuWantsTap && middleClickTapFingers != 4 ? 4 : 0
    }
}
