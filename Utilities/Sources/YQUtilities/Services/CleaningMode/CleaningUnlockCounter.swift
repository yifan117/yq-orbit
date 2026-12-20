// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Modelled Escape streaks and decoded system key fields.

import Foundation

/// Pure state machine for the cleaning-mode unlock gesture: it counts deliberate
/// presses of one required key. Other keys reset the count, auto-repeat is ignored,
/// and a long pause restarts it. Extracted from the event tap so the logic can be
/// tested deterministically.
struct CleaningUnlockCounter {
    let requiredKeyCode: Int64
    let threshold: Int
    /// A required-key press only counts if it lands within this window of the previous
    /// one; a longer gap restarts the count.
    let pressWindow: TimeInterval

    private struct Streak {
        let count: Int
        let lastPress: TimeInterval
    }
    private var streak: Streak?
    var progress: Int { streak?.count ?? 0 }

    init(requiredKeyCode: Int64, threshold: Int, pressWindow: TimeInterval) {
        self.requiredKeyCode = requiredKeyCode
        self.threshold = threshold
        self.pressWindow = pressWindow
    }

    /// Registers a key-down at `time` (a monotonic clock). `isRepeat` is true for
    /// auto-repeat events, which never count. Returns true once `progress` reaches
    /// the threshold, signalling the caller to unlock.
    mutating func registerKeyDown(code: Int64, time: TimeInterval, isRepeat: Bool) -> Bool {
        if isRepeat { return false }
        guard code == requiredKeyCode else {
            reset()
            return false
        }
        let previous = streak.flatMap { time - $0.lastPress <= pressWindow ? $0.count : nil }
        let count = (previous ?? 0) + 1
        streak = Streak(count: count, lastPress: time)
        return count >= threshold
    }

    mutating func reset() { streak = nil }
}

struct CleaningSystemKeyEvent: Equatable {
    static let systemDefinedEventTypeRawValue: UInt32 = 14
    static let powerKeySubtype = 1
    static let auxiliaryControlButtonsSubtype = 8
    static let keyDownState = 10
    static let keyUpState = 11

    private static let syntheticKeyCodeBase: Int64 = 10_000

    let code: Int64
    let isKeyDown: Bool
    let isRepeat: Bool

    static func decode(subtype: Int, data1: Int) -> CleaningSystemKeyEvent? {
        if subtype == powerKeySubtype {
            return Self(code: syntheticKeyCodeBase + Int64(powerKeySubtype), isKeyDown: true, isRepeat: false)
        }
        guard subtype == auxiliaryControlButtonsSubtype else { return nil }

        // Bits 16...31 carry an unsigned key number. The next byte is a
        // transition code and the low bit marks repeat, even on release.
        let key = UInt16(truncatingIfNeeded: data1 >> 16)
        let state = Int(UInt8(truncatingIfNeeded: data1 >> 8))
        let down: Bool
        switch state {
        case keyDownState: down = true
        case keyUpState: down = false
        default: return nil
        }
        return Self(code: syntheticKeyCodeBase + Int64(key), isKeyDown: down, isRepeat: data1 & 1 == 1)
    }
}
