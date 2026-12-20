// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

import AppKit

/// The deadline survives preference changes and suspension, so a completed
/// alarm cannot be restarted by a redraw, device change or return from sleep.
final class NotchTimerAlert {
    static let maximumDuration: Duration = .seconds(5 * 60)
    private var task: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private let interval: Duration
    private let now: () -> ContinuousClock.Instant
    private let sound: () -> Void
    private let stopSound: () -> Void

    convenience init() {
        let tone = NSSound(contentsOfFile: "/System/Library/Sounds/Glass.aiff", byReference: false)
        self.init(sound: {
            if let tone { tone.stop(); tone.play() }
            else { NSSound.beep() }
        }, stopSound: { tone?.stop() })
    }

    init(interval: Duration = .seconds(2), now: @escaping () -> ContinuousClock.Instant = { .now },
         sound: @escaping () -> Void, stopSound: @escaping () -> Void) {
        self.interval = interval
        self.now = now
        self.sound = sound
        self.stopSound = stopSound
    }

    func start(enabled: Bool) {
        let instant = now()
        let limit = deadline ?? instant.advanced(by: Self.maximumDuration)
        deadline = limit
        guard enabled && instant < limit else {
            suspend()
            return
        }
        guard task == nil else { return }

        // Install the cancellation handle before playback. A sound callback
        // can synchronously acknowledge the alarm or change its preferences.
        let cadence = interval > .zero ? interval : .seconds(2)
        task = Task { @MainActor [weak self, now] in
            repeat {
                let remaining = now().duration(to: limit)
                if remaining <= .zero { break }
                do {
                    try await Task.sleep(for: min(remaining, cadence), clock: .continuous)
                } catch {
                    return
                }
                guard !Task.isCancelled, self != nil else { return }
                if now() >= limit { break }
                self?.sound()
            } while !Task.isCancelled
            if !Task.isCancelled { self?.suspend() }
        }
        sound()
    }

    func suspend() {
        let playback = task
        task = nil
        playback?.cancel()
        stopSound()
    }

    func stop() {
        deadline = nil
        suspend()
    }

    deinit {
        task?.cancel()
        stopSound()
    }
}
