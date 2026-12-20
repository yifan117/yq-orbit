// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 to share power classification and map symbol thresholds.

import Foundation

/// How the power connection is read for display. Kept apart from the views and
/// the menu bar renderer so the states they have to tell apart can be checked
/// without AppKit.
enum BatteryPowerSupport {
    /// What the Mac is running on, as the panel reports it.
    enum State: Equatable {
        /// On the adapter, with the battery taking a charge.
        case charging
        /// On the adapter with the charge stopped: full, or held at a limit.
        case externalPower
        case onBattery
        /// No battery and no adapter reading to describe.
        case unavailable
    }

    // A charging report can arrive before the adapter and battery flags.
    static func state(isCharging: Bool, externalConnected: Bool, hasBattery: Bool) -> State {
        switch (isCharging, externalConnected, hasBattery) {
        case (true, _, _): return .charging
        case (false, true, _): return .externalPower
        case (false, false, true): return .onBattery
        case (false, false, false): return .unavailable
        }
    }

    private static let levels: [(minimum: Int, symbol: String)] = [
        (10, "battery.25"), (35, "battery.50"), (60, "battery.75"), (85, "battery.100")
    ]

    static func menuBarSymbol(percent: Int, isCharging: Bool, externalConnected: Bool) -> String {
        let source = state(isCharging: isCharging, externalConnected: externalConnected, hasBattery: true)
        // The bolt stays visible when charging stops at a limit or at full capacity.
        guard source == .onBattery else { return "battery.100.bolt" }
        return levels.last { percent >= $0.minimum }?.symbol ?? "battery.0"
    }
}
