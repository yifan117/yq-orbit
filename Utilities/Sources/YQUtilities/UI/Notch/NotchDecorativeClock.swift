// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import QuartzCore

/// Steps small looping decorations, the music bars and an agent's pulse, a
/// limited number of times a second. A repeating Core Animation animation is
/// drawn again by the window server on every refresh of the display, up to
/// 120 times a second on a ProMotion screen, and each of those frames
/// composites the display again however small the change. The motion is slow
/// and a few points tall, and looks the same at a quarter of that rate.
final class NotchDecorativeClock {
    /// The most steps a second. A display that cannot divide its refresh rate
    /// down to it steps a little less often.
    static let rate: Float = 30

    private let step: (CFTimeInterval) -> Void
    private(set) var displayLink: CADisplayLink? {
        willSet { displayLink?.invalidate() }
    }

    /// `step` receives the time the frame being prepared will show at.
    init(step: @escaping (CFTimeInterval) -> Void) {
        self.step = step
    }

    var isRunning: Bool { displayLink != nil }

    func start(in view: NSView) {
        guard !isRunning else { return }
        // The display link retains its target. The target must not keep
        // either this clock or the step callback alive.
        let receiver = Target { [weak self] time in self?.step(time) }
        let next = view.displayLink(target: receiver, selector: #selector(Target.fire(_:)))
        next.preferredFrameRateRange = CAFrameRateRange(minimum: Self.rate / 2, maximum: Self.rate,
                                                        preferred: Self.rate)
        next.add(to: .main, forMode: .common)
        displayLink = next
    }

    func stop() { displayLink = nil }

    deinit { displayLink?.invalidate() }

    private final class Target: NSObject {
        let tick: (CFTimeInterval) -> Void
        init(_ tick: @escaping (CFTimeInterval) -> Void) { self.tick = tick }
        @objc func fire(_ link: CADisplayLink) { tick(link.targetTimestamp) }
    }

    /// Where a swing to and fro stands at `phase`, counted in half cycles: 0
    /// at its start, 1 at its far end and 0 again two halves later, easing in
    /// and out at both ends like the animation it replaces.
    static func swing(_ phase: Double) -> Double {
        // IEEE remainder folds each cycle around its nearest even phase.
        let fraction = abs(phase.remainder(dividingBy: 2))
        return (1 - cos(.pi * fraction)) / 2
    }

    /// How far a pulse that starts over every `period` seconds has eased out
    /// by `elapsed`, from 0 to 1.
    static func pulse(_ elapsed: Double, period: Double) -> Double {
        guard period > 0 else { return 0 }
        let cycle = elapsed.truncatingRemainder(dividingBy: period)
        let progress = (cycle < 0 ? cycle + period : cycle) / period
        return sin(.pi / 2 * progress)
    }
}
