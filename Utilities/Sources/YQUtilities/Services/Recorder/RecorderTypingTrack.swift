// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Collect active monitor tokens together and swap out recorded times on stop.

import AppKit
import QuartzCore

/// Moments when typing happened during one recording. No key or text is kept.
struct RecorderTypingTrack: Codable, Equatable {
    var times: [Double] = []

    var isEmpty: Bool { times.isEmpty }

    func encoded() -> Data? { try? JSONEncoder().encode(self) }

    static func decoded(_ data: Data?) -> RecorderTypingTrack {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data)
        else { return Self() }
        return value
    }
}

/// The monitor exists only while recording and remembers timing, never keys.
final class RecorderTypingSampler {
    private let pauseClock: RecorderPauseClock
    private var monitors: [Any] = []
    private let lock = NSLock()
    private var times: [Double] = []

    init(pauseClock: RecorderPauseClock) {
        self.pauseClock = pauseClock
    }

    func start() {
        guard monitors.isEmpty else { return }
        let observe: (NSEvent) -> Void = { [weak self] in self?.record($0) }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: observe)
        let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            observe(event)
            return event
        }
        monitors = [global, local].compactMap { $0 }
    }

    func stop() -> RecorderTypingTrack {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
        var completed = RecorderTypingTrack()
        lock.withLock { swap(&completed.times, &times) }
        return completed
    }

    private func record(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        let now = CACurrentMediaTime()
        lock.withLock {
            guard let time = pauseClock.eventTime(now) else { return }
            times.append(time)
        }
    }

    deinit {
        _ = stop()
    }
}
