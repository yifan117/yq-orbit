// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Regression tests for scrolling and shortcuts.

import Foundation
import CoreGraphics

enum OrbitScrollingRegressionTests {
    static func run(_ suite: TestSuite) {
        var motion = SmoothScrollSupport.Engine()
        motion.add(vertical: 60, horizontal: -25)
        let first = motion.advance(elapsed: 1 / 120, response: 40, coast: 100)
        motion.add(vertical: -2, horizontal: .nan)
        suite.expect(motion.remainingVertical == -2 && motion.glideVertical == 2,
                     "a reversal replaces just that axis's glide")
        suite.expect(motion.remainingHorizontal == -25 - first.horizontal && motion.glideHorizontal == 25,
                     "an invalid tick leaves the other coast intact")
        var sum = 0.0
        for _ in 0..<600 where motion.isActive {
            sum += motion.advance(elapsed: 1 / 120, response: 40, coast: 100).horizontal
        }
        suite.expect(!motion.isActive && abs(sum + first.horizontal + 25) < 1e-9,
                     "coasting conserves the full horizontal distance")

        let small = ScrollWheelAxisDelta(line: 0, point: 0, fixedPoint: 0.125)
        let slow = ScrollWheelSupport.linearDelta(small, isContinuous: false, linesPerNotch: 2, carry: 0)
        let fast = ScrollWheelSupport.linearDelta(small, isContinuous: false, linesPerNotch: 2,
                                                   speedMultiplier: 3, carry: slow.carry)
        suite.expect(slow.carry == 0.25 && fast.delta.line == 1 && fast.carry == 0,
                     "changing speed preserves previously accumulated fractions at their original scale")
        let pixel = ScrollWheelSupport.linearDelta(small, isContinuous: true, linesPerNotch: 2, carry: -0.09)
        suite.expect(pixel.delta == .init(line: 0, point: 2, fixedPoint: 0.2) && pixel.carry == 0.05,
                     "continuous reversal drops old carry and saves the residual in lines")

        let conversion = EventTimestamp.Timebase(numer: 125, denom: 3)
        let ticks = UInt64.max / 100
        suite.expect(EventTimestamp.nanoseconds(ticks: ticks, timebase: conversion)
                     == (ticks / 3) * 125 + ((ticks % 3) * 125) / 3,
                     "an overflowing product can still yield a representable uptime")
        suite.expect(EventTimestamp.nanoseconds(ticks: .max, timebase: conversion) == .max,
                     "time conversion saturates when the quotient cannot fit")

        var ledger = ScrollWheelHIDStageLedger()
        ledger.isWatching = true
        let unit = EventTimestamp.Timebase(numer: 1, denom: 1)
        ledger.note(.max - 1, nowTicks: 0, timebase: unit)
        suite.expect(ledger.passed(.max - 1001, sourceProcessID: 1, nowTicks: 0, timebase: unit)
                     && !ledger.passed(.max - 1002, sourceProcessID: 1, nowTicks: 0, timebase: unit),
                     "HID timestamp tolerance is inclusive even near the clock limit")

        var cache: ScrollWheelTargetCache!
        var reads = 0
        let own: [String: Any] = [kCGWindowOwnerPID as String: 7, kCGWindowNumber as String: 9,
            kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 10, "Height": 10]]
        cache = ScrollWheelTargetCache(ownProcessID: 7, now: { 1 }) {
            reads += 1
            if reads == 1 {
                cache.update(ownWindows: [.init(id: 9, frame: .zero, visible: true, alpha: 1,
                                                ignoresMouseEvents: true, level: 1)], orderedWindowIDs: [9])
            }
            return [own]
        }
        cache.setEnabled(true)
        suite.expect(!cache.contains(.zero) && reads == 2, "an invalidated lookup retries with current click-through IDs")
        suite.expect(!cache.contains(.zero) && reads == 2, "a stable miss at the same location is cached")
        cache = nil

        var key = SuperKeySupport.State()
        let down = SuperKeySupport.Event.triggerDown(isRepeat: false, hasPrimaryModifiers: false, timestamp: 10)
        suite.expect(!key.shouldCapture(down, enabled: false), "disabled F18 goes to the foreground app")
        key.reset()
        suite.expect(!key.shouldCapture(.triggerUp(timestamp: 11), enabled: true),
                     "a tap restart preserves a forwarded release")
        _ = key.decide(down)
        _ = key.decide(.triggerDown(isRepeat: true, hasPrimaryModifiers: false, timestamp: 20))
        suite.expect(key.decide(.triggerUp(timestamp: 500_000_010)) == .soloHold(repeated: true),
                     "a repeated press keeps its first timestamp at the hold boundary")
        _ = key.decide(down)
        suite.expect(key.decide(.triggerUp(timestamp: 9)) == .soloTap(repeated: false),
                     "a clock regression never creates a long hold")

        let pair = SuperKeyMapping(source: SuperKeySource.rightOption.usage, destination: SuperKeySupport.triggerUsage)
        let foreign = SuperKeyMapping(source: 13, destination: 14)
        var table = [pair, foreign]
        var checkpoints = [Set<UInt64>]()
        let access = SuperKeyMappingGuard.KeyboardAccess<Int>(
            keyboards: { [(1, 101), (2, 102)] },
            table: { $0 == 1 ? .value(table) : nil },
            write: { _, mappings in table = mappings; return false },
            departed: { $0 == 103 })
        let pending = SuperKeyMappingGuard.clearPerKeyboard(source: .rightOption, ownedIDs: [101, 102, 103],
            using: access, save: { checkpoints.append($0); return true })
        suite.expect(table == [foreign] && pending == [102] && checkpoints == [[102, 103], [102]],
                     "confirmed readback retires just the owned mapping before departing IDs are saved")
        var lookups = 0
        var saves = 0
        let stale = SuperKeyMappingGuard.KeyboardAccess<Int>(
            keyboards: { [(1, 101)] }, table: { _ in .absent },
            write: { _, _ in suite.expect(false, "the stale client cannot clear a mapping"); return false },
            departed: { _ in false })
        let refreshed = SuperKeyMappingGuard.clearPerKeyboard(source: .rightOption, ownedIDs: [101],
            using: stale, refresh: { id in
                lookups += 1
                return .init(keyboards: { [(2, id)] }, table: { _ in .value([foreign]) },
                             write: { _, _ in suite.expect(false, "a foreign rule must survive"); return false },
                             departed: { _ in false }, isKeyboard: { $0 == 2 })
            }, save: { _ in saves += 1; return false })
        suite.expect(refreshed == [101] && lookups == 1 && saves == 1,
                     "failed persistence keeps the claim after an independent absence check")
        suite.expect(SuperKeySupport.planPerKeyboardMappings(tables: [[foreign, pair]], source: .rightOption,
                     rechecking: true) == .apply([.init(existing: [foreign, pair], wanted: [foreign, pair])]),
                     "rechecking an existing trigger leaves the foreign table order untouched")
    }
}
