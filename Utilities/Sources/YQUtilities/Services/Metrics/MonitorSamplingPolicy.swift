// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Share the three-miss allowance between CPU, GPU and fan sampling.
// Modified by YQ Software Solutions on 2026-12-20: pair foreground and background cadences and calculate strides in whole ticks.

import Foundation

enum MonitorSamplingKind: String {
    case cpu
    case memory
    case network
    case disk
    case power
    /// The system draw pinned to the menu bar. Unlike battery charge and
    /// time, the watts swing from one second to the next, so the reading
    /// keeps the chosen interval.
    case powerDraw
    case peripheralBattery
    case gpuUsage
    /// GPU usage pinned to the menu bar: it moves as fast as CPU usage, so
    /// the pinned value keeps the chosen interval like `.powerDraw`.
    case gpuUsageMenuBar
    case temperature
    /// A chip (CPU or GPU) temperature pinned to the menu bar. Chip
    /// temperatures climb several degrees within a second under load, so the
    /// pinned value keeps the chosen interval. Battery temperature alone and
    /// the temperature alerts stay on the slow stride.
    case temperatureMenuBar
    case fanSpeed
    /// Fan speed pinned to the menu bar keeps the chosen interval.
    case fanSpeedMenuBar
    case connectedDevices
}

enum MonitorSamplingPolicy {
    /// Called once per attempted read. A held sample survives three misses.
    static func expiresAfterMiss(_ misses: inout Int) -> Bool {
        guard misses < 3 else { return true }
        misses += 1
        return false
    }

    /// `forced` kinds sample on any tick: an event that changed them (a power
    /// source change) should not wait out a slow background stride.
    static func shouldSample(_ kind: MonitorSamplingKind,
                             tick: Int,
                             intervalSeconds: Int,
                             foreground: Bool,
                             forced: Set<MonitorSamplingKind> = []) -> Bool {
        if forced.contains(kind) { return true }
        let stride = sampleStride(for: kind,
                                  intervalSeconds: intervalSeconds,
                                  foreground: foreground)
        return tick % stride == 0
    }

    static func sampleStride(for kind: MonitorSamplingKind,
                             intervalSeconds: Int,
                             foreground: Bool) -> Int {
        let period = periods(for: kind)
        let seconds = foreground ? period.visible : period.background
        return 1 + (seconds - 1) / max(1, intervalSeconds)
    }

    /// The timer cadence, in base ticks, that still lands every needed kind
    /// exactly on its stride: the GCD of the strides. With only slow metrics
    /// on (say, temperature in the menu bar and nothing else) the timer can
    /// wake once per several ticks instead of waking just to skip everything;
    /// with any every-tick metric this stays 1 and nothing changes.
    static func wakeTicks(for kinds: [MonitorSamplingKind],
                          intervalSeconds: Int,
                          foreground: Bool) -> Int {
        var cadence = 0
        for kind in kinds {
            let stride = sampleStride(for: kind, intervalSeconds: intervalSeconds, foreground: foreground)
            cadence = gcd(cadence, stride)
            if cadence == 1 { return 1 }
        }
        return max(1, cadence)
    }

    /// Rounds a tick up onto the wake grid after a cadence change. Ticks then
    /// advance in `wakeTicks` steps, and `tick % stride == 0` only stays
    /// reachable for grid-aligned ticks (an off-grid tick would never hit a
    /// stride multiple again and the metric would silently stop sampling).
    static func alignedTick(_ tick: Int, wakeTicks: Int) -> Int {
        guard wakeTicks > 1 else { return tick }
        let remainder = tick % wakeTicks
        return remainder == 0 ? tick : tick + (wakeTicks - remainder)
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var a = a
        var b = b
        while b != 0 {
            (a, b) = (b, a % b)
        }
        return a
    }

    private static func periods(for kind: MonitorSamplingKind) -> (visible: Int, background: Int) {
        switch kind {
        case .cpu, .memory, .network, .powerDraw, .gpuUsageMenuBar, .temperatureMenuBar, .fanSpeedMenuBar:
            return (1, 1)
        case .fanSpeed: return (1, 5)
        // Keep disk reads inside the 15 second counter window with room for timer tolerance.
        case .disk, .gpuUsage: return (1, 10)
        case .power, .temperature: return (1, 15)
        case .connectedDevices: return (2, 10)
        case .peripheralBattery: return (15, 60)
        }
    }
}
