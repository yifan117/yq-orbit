// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Updated 20 December 2026 by YQ Software Solutions. Reworked row visibility and scroll accumulation.

import Foundation

/// The gallery rests on a row boundary at all times: rows step whole, and a
/// highlighted tile pulls its row into view with the least movement.
enum NotchSectionPaging {
    static func rows(count: Int, columns: Int) -> Int {
        guard count > 0 else { return 1 }
        return 1 + (count - 1) / max(1, columns)
    }

    private static func lastStart(rows: Int, visible: Int) -> Int {
        max(0, max(0, rows) - max(1, visible))
    }

    static func positions(rows: Int, visible: Int) -> Int {
        lastStart(rows: rows, visible: visible) + 1
    }

    static func clamped(_ row: Int, rows: Int, visible: Int) -> Int {
        min(lastStart(rows: rows, visible: visible), max(0, row))
    }

    /// Project the old start onto the interval of starts that include the target.
    static func revealing(row: Int, first: Int, rows: Int, visible: Int) -> Int {
        let target = max(0, row)
        let earliest = max(0, target - (max(1, visible) - 1))
        let nearest = max(earliest, min(first, target))
        return min(nearest, lastStart(rows: rows, visible: visible))
    }
}

/// Wheel and trackpad input becomes whole rows. A flick moves one row: the
/// first step needs the same small distance as the island's own gestures,
/// later steps of one continuous drag follow the row pitch, and momentum
/// after the fingers lift is left alone. A wheel notch steps one row.
struct NotchSectionScroll {
    static let firstStep = 24.0
    static let rowStep = Double(NotchLayout.sectionTileHeight + NotchLayout.sectionSpacing)
    /// Continuous sequences without phases (wheel smoothing glides, some
    /// mice) end when their events pause.
    static let sequenceGap = 0.35
    private var lastTimestamp: TimeInterval?
    private var sign: FloatingPointSign?
    private var pending = 0.0
    private var threshold = firstStep

    /// AppKit already accounts for natural scrolling. A negative delta
    /// therefore advances through the gallery in reading order.
    mutating func steps(deltaY: Double, timestamp: TimeInterval, precise: Bool, hasPhase: Bool,
                        began: Bool, ended: Bool, momentum: Bool) -> Int {
        guard deltaY.isFinite && timestamp.isFinite else {
            self = Self()
            return 0
        }
        guard !momentum else { return 0 }
        if ended || !precise {
            self = Self()
            guard !ended && deltaY != 0 else { return 0 }
            return deltaY < 0 ? 1 : -1
        }

        let elapsed = timestamp - (lastTimestamp ?? timestamp)
        if began || elapsed < 0 || (!hasPhase && elapsed > Self.sequenceGap) {
            sign = nil
        }
        lastTimestamp = timestamp
        guard deltaY != 0 else { return 0 }
        if sign != deltaY.sign {
            sign = deltaY.sign
            pending = 0
            threshold = Self.firstStep
        }

        pending += abs(deltaY)
        guard pending >= threshold else { return 0 }
        pending -= threshold
        threshold = Self.rowStep
        // Consume the rest in one division, even for a very long drag.
        let extra = (pending / threshold).rounded(.down)
        pending.formTruncatingRemainder(dividingBy: threshold)
        let rows = Int(exactly: extra).map { $0 + 1 } ?? Int.max
        return deltaY < 0 ? rows : -rows
    }
}
