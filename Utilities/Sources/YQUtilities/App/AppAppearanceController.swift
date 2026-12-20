// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Centralise preference writes and resolve the selected window style.

import AppKit
import Combine

/// Applies the user's light/dark choice to every window the app owns.
///
/// One assignment covers the whole app: panels, Settings, overlays and any
/// window opened later inherit it, so there is nothing to observe and nothing
/// to keep running. The menu bar item is deliberately left out: measured on
/// macOS 27, status bar windows keep the appearance the system gives them
/// (vibrant, tied to the menu bar) and ignore the app override, so the icon and
/// the readings keep following the menu bar over any wallpaper.
final class AppAppearanceController: ObservableObject {
    static let shared = AppAppearanceController()

    @Published var appearance: AppAppearance {
        didSet {
            persist(appearance.rawValue, replacing: oldValue.rawValue, key: DefaultsKey.appearance) {
                apply()
            }
        }
    }

    @Published var liquidGlassEnabled: Bool {
        didSet {
            persist(liquidGlassEnabled, replacing: oldValue, key: DefaultsKey.liquidGlassEnabled)
        }
    }

    @Published var notchLiquidGlassEnabled: Bool {
        didSet {
            persist(notchLiquidGlassEnabled, replacing: oldValue, key: DefaultsKey.notchLiquidGlassEnabled)
        }
    }

    private init() {
        let preferences = UserDefaults.standard
        appearance = .sanitized(preferences.string(forKey: DefaultsKey.appearance))
        liquidGlassEnabled = preferences.bool(forKey: DefaultsKey.liquidGlassEnabled)
        notchLiquidGlassEnabled = preferences.bool(forKey: DefaultsKey.notchLiquidGlassEnabled)
    }

    // Compare against the published value so assigning an unchanged setting
    // never writes back a fallback read from an unrecognised preference.
    private func persist<Value: Equatable>(_ value: Value, replacing previous: Value,
                                           key: String, onChange: () -> Void = {}) {
        guard value != previous else { return }
        UserDefaults.standard.set(value, forKey: key)
        onChange()
    }

    /// The panel is a popover anchored to the menu bar item, so it takes its
    /// appearance from that status bar window instead of from the app and has
    /// to be told separately. Measured on macOS 27.
    private weak var panel: NSPopover?

    /// Called once at launch, before any window exists, and again on every
    /// change from Settings.
    func apply() {
        NSApp.appearance = nsAppearance
        panel?.appearance = nsAppearance
    }

    /// Registers the menu bar panel so it follows the choice too.
    func follow(panel popover: NSPopover) {
        panel = popover
        popover.appearance = nsAppearance
    }

    private var nsAppearance: NSAppearance? {
        let name: NSAppearance.Name? = appearance.select(system: nil, light: .aqua, dark: .darkAqua)
        return name.flatMap { NSAppearance(named: $0) }
    }
}
