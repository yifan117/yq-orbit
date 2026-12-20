// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 20 December 2026. Shared panel accessibility and appearance policy.

import Foundation

/// Capture the settings for both surfaces against one OS capability check.
/// This lets a panel keep its own preference when the other surface changes.
struct LiquidGlassSupport {
    static let isSupported: Bool = {
        if #available(macOS 26, *) { return true }
        return false
    }()

    let windows: Bool
    let island: Bool

    init(windows: Bool, island: Bool, supported: Bool = isSupported) {
        self.windows = supported && windows
        self.island = supported && island
    }

    static func isEnabled(inNotch: Bool, windows: Bool, island: Bool) -> Bool {
        let settings = Self(windows: windows, island: island)
        return inNotch ? settings.island : settings.windows
    }
}
