// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Share the choice mapping between labels and window styles.

import Foundation

/// How the app paints its own windows. `system` follows the Mac's Appearance
/// setting, the other two keep the app light or dark whatever the Mac does.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    static let fallback: AppAppearance = .system

    /// A stored value from an older or hand-edited preference never breaks the
    /// picker; anything unknown falls back to following the system.
    static func sanitized(_ raw: String?) -> AppAppearance {
        raw.flatMap(Self.init(rawValue:)) ?? fallback
    }

    func title(_ strings: AppearanceStrings) -> String {
        select(system: strings.system, light: strings.light, dark: strings.dark)
    }

    /// The picker and the window override share one exhaustive mapping.
    func select<Value>(system: Value, light: Value, dark: Value) -> Value {
        switch self {
        case .system: return system
        case .light: return light
        case .dark: return dark
        }
    }
}
