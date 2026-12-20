// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Exercise shared service boundaries.

import Foundation

enum OrbitToolsRegressionTests {
    static func run(_ suite: TestSuite) {
        // Compare recency and accounting to a tiny ordered list after mixed
        // hits, misses, replacements, pressure trims and explicit removals.
        let cache = ThumbnailCache<Int, NSNumber>(byteBudget: 24, countLimit: 5)
        var order: [Int] = []
        var costs: [Int: Int] = [:]
        for i in 0..<160 {
            let key = (i * 3 + i / 7) % 9
            switch i % 13 {
            case 3, 7:
                if let touched = order.first {
                    _ = cache.value(for: touched)
                    order.append(order.removeFirst())
                }
            case 8:
                cache.removeValue(for: key)
                costs[key] = nil
                order.removeAll { $0 == key }
            case 10:
                cache.handleMemoryPressure(.warning)
                while costs.values.reduce(0, +) > 12 { costs[order.removeFirst()] = nil }
            default:
                let size = i.isMultiple(of: 19) ? 28 : i % 8
                cache.insert(NSNumber(value: i), cost: size, for: key)
                costs[key] = size
                order.removeAll { $0 == key }
                order.append(key)
                while order.count > 1 && (order.count > 5 || costs.values.reduce(0, +) > 24) {
                    costs[order.removeFirst()] = nil
                }
            }
            suite.expect(cache.costs == costs && cache.cost == costs.values.reduce(0, +),
                         "thumbnail recency and cost after operation \(i)")
        }

        // A refused suppression must not strand a new marker. A refused
        // restore still belongs to the service and needs another attempt.
        var journal: [Set<Int32>] = []
        let held = SystemShortcutTakeoverSupport.apply(
            SystemShortcutTransition(suppress: [11], restore: [21]), owned: [21],
            setEnabled: { _, _ in false }, persist: { journal.append($0) })
        suite.expect(held == [21] && journal == [[11, 21], [21]],
                     "refused shortcut writes retain only the original recovery obligation")

        let start = ContinuousClock.now
        var grace = KeepAwakePowerDisconnectGrace()
        for (elapsed, delay, remaining) in [(0, 15, 15), (4, 10, 6), (10, 10, 0), (11, 20, 0)] {
            let now = start + .seconds(elapsed)
            let end = grace.deadline(powerEnabled: true, wasOnPower: elapsed == 0,
                                     onPower: false, delaySeconds: delay, now: now)
            suite.expect(end == (remaining == 0 ? nil : now + .seconds(remaining)),
                         "editing an unplug delay at \(elapsed)s neither moves its origin nor revives expiry")
        }

        var ledger = ScrollWheelHIDStageLedger()
        ledger.isWatching = true
        let units = EventTimestamp.Timebase(numer: 1, denom: 1)
        for stamp: UInt64 in [1, .max] {
            ledger.note(stamp, nowTicks: 0, timebase: units)
        }
        for (time, matches) in [(UInt64(0), false), (1001, true), (1002, false),
                                (.max - 1000, true), (.max - 1001, false)] {
            suite.expect(ledger.passed(time, sourceProcessID: 42, nowTicks: 0, timebase: units) == matches,
                         "HID tolerance at \(time) preserves zero as a sentinel")
        }
    }
}
