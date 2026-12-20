// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Updated 20 December 2026 by YQ Software Solutions. Modelled gesture intent, ownership and lift explicitly.

import AppKit

/// One decision per physical scroll sequence. No timer is needed for wheel
/// devices without phases: the next event itself expires an old sequence.
struct NotchGestureSupport {
    enum Action: Equatable { case open, close, nextTrack, previousTrack, nextPanel, previousPanel }

    private enum Travel {
        case undecided(x: Double, y: Double)
        case sideways(Double)
        case vertical(Double)
        case consumed

        func adding(x: Double, y: Double, precise: Bool, over surface: Surface) -> Travel {
            switch self {
            case .consumed: return self
            case .vertical(let total): return .vertical(total + y)
            case .sideways(let total): return .sideways(total + x)
            case .undecided(let dx, let dy):
                let horizontal = dx + x
                let vertical = dy + y
                if precise && surface.horizontal && abs(horizontal) >= max(4, 1.5 * abs(vertical)) {
                    return .sideways(horizontal)
                }
                if surface.vertical && abs(vertical) >= max(4, 1.5 * abs(horizontal)) {
                    return .vertical(vertical)
                }
                return .undecided(x: horizontal, y: vertical)
            }
        }
    }

    private struct Surface {
        let vertical: Bool
        let horizontal: Bool
        let panels: Bool
        let expanded: Bool
    }

    private var travel = Travel.undecided(x: 0, y: 0)
    private var anchor: Surface?
    private var lifted = false
    private var lastTimestamp: TimeInterval?
    private static let gap = 0.35

    static func nativeInteraction(at view: NSView?) -> (control: Bool, scroll: Bool) {
        var control = false
        var scroll = false
        var view = view
        while let current = view {
            // The transparent opening button is the gesture surface itself.
            if (current is NSControl && !(current is NotchActivationButton)) || current is NSTextView {
                control = true
            }
            if current is NSScrollView { scroll = true }
            view = current.superview
        }
        return (control, scroll)
    }

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.notchGestures.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchGesturesEnabled)
    }

    static func movement(_ delta: Double, precise: Bool, inverted: Bool) -> Double {
        guard delta.isFinite else { return 0 }
        return delta * (inverted ? 1 : -1) * (precise ? 1 : 24)
    }

    static func allowsVertical(expanded: Bool, inHeader: Bool, musicSurface: Bool,
                               control: Bool, scroll: Bool) -> Bool {
        !control && (!expanded || inHeader || (musicSurface && !scroll))
    }

    mutating func handle(x: Double, y: Double, timestamp: TimeInterval,
                         began: Bool, ended: Bool, momentum: Bool, precise: Bool, hasPhase: Bool,
                         allowVertical: Bool, allowHorizontal: Bool, panels: Bool = false,
                         expanded: Bool) -> Action? {
        guard x.isFinite && y.isFinite && timestamp.isFinite else {
            self = Self()
            return nil
        }
        let interval = timestamp - (lastTimestamp ?? timestamp)
        let continuous = (0...Self.gap).contains(interval)

        // A precise unphased sample can bridge lift and momentum. Only
        // the original vertical gesture can finish during this interval.
        if momentum || (lifted && precise && !hasPhase && continuous) {
            guard lifted, continuous, let anchor, case .vertical(let total) = travel,
                  abs(y) >= 1.5 * abs(x) else {
                self = Self()
                return nil
            }
            lastTimestamp = timestamp
            travel = .vertical(total + y)
            return resolve(over: anchor)
        }
        if ended {
            if anchor != nil, case .vertical = travel {
                lifted = true
                lastTimestamp = timestamp
            } else {
                self = Self()
            }
            return nil
        }

        let surface = Surface(vertical: allowVertical, horizontal: allowHorizontal,
                              panels: panels, expanded: expanded)
        // An AppKit sequence owns its initial target. Wheel input instead
        // checks the target anew on every sample, even after axis lock.
        if began || lifted || (!hasPhase && (anchor != nil || !continuous)) {
            self = Self()
        }
        if hasPhase {
            if began { anchor = surface }
            guard anchor != nil else { return nil }
            if !began && interval < 0 {
                self = Self()
                return nil
            }
        }
        lastTimestamp = timestamp
        let owner = anchor ?? surface
        travel = travel.adding(x: x, y: y, precise: precise, over: owner)
        return resolve(over: owner)
    }

    private mutating func resolve(over surface: Surface) -> Action? {
        switch travel {
        case .sideways(let dx) where surface.horizontal && abs(dx) >= 40:
            travel = .consumed
            if dx < 0 { return surface.panels ? .nextPanel : .nextTrack }
            return surface.panels ? .previousPanel : .previousTrack
        case .vertical(let dy) where surface.vertical && abs(dy) >= 16:
            // Even a swipe towards the current state spends the gesture.
            travel = .consumed
            guard (dy > 0) != surface.expanded else { return nil }
            return surface.expanded ? .close : .open
        default:
            return nil
        }
    }
}
