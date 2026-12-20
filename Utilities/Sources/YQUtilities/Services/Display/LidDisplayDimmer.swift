// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 to scope display discovery and bridge calls.

import CoreGraphics

/// Reads and writes the built-in display's brightness for closed-lid
/// dimming, over the same DisplayServices route `BrightnessBridge` already
/// resolves for `BrightnessService`. Only the built-in panel: an attached
/// external display is not under the lid and is left exactly as it was.
enum LidDisplayDimmer {
    // An inactive panel may still be online with the lid closed. Refresh the list
    // on every operation because docking can change the display ID before restore.
    static func builtInDisplayID() -> CGDirectDisplayID? {
        withUnsafeTemporaryAllocation(of: CGDirectDisplayID.self, capacity: 16) { ids in
            var count: UInt32 = 0
            let result = CGGetOnlineDisplayList(UInt32(ids.count), ids.baseAddress, &count)
            guard result == .success else { return nil }
            for id in ids.prefix(Int(count)) where CGDisplayIsBuiltin(id) != 0 {
                return id
            }
            return nil
        }
    }

    static func currentBrightness() -> Double? {
        builtInDisplayID().flatMap { panel in
            var reading: Float = 0
            let status = BrightnessBridge.getBrightness?(panel, &reading)
            return status == 0 ? Double(reading) : nil
        }
    }

    @discardableResult
    static func setBrightness(_ value: Double) -> Bool {
        guard let panel = builtInDisplayID() else { return false }
        return BrightnessBridge.setBrightness?(panel, Float(value)) == 0
    }
}
