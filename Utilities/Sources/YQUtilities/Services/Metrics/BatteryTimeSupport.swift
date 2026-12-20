// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 to validate estimates and split whole minutes.

import Foundation

enum BatteryTimeSupport {
    private static let minutesPerWeek = 7 * 24 * 60

    static func remainingSeconds(timeToEmptyMinutes: Int?,
                                 externalConnected: Bool,
                                 isCharging: Bool) -> TimeInterval? {
        guard let minutes = timeToEmptyMinutes, minutes > 0, minutes < minutesPerWeek else { return nil }
        let source = BatteryPowerSupport.state(isCharging: isCharging,
                                               externalConnected: externalConnected,
                                               hasBattery: true)
        return source == .onBattery ? TimeInterval(minutes) * 60 : nil
    }

    static func formatted(seconds: TimeInterval) -> String? {
        // The failable conversion also rejects infinity and values outside Int.
        guard seconds > 0, let minutes = Int(exactly: (seconds / 60).rounded(.down)) else { return nil }
        let (hours, remainder) = max(minutes, 1).quotientAndRemainder(dividingBy: 60)
        return "\(hours)h \(remainder)m"
    }
}
