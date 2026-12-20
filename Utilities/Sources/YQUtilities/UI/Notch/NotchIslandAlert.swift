// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share modal level observation and key restoration for island dialogs.

import AppKit

/// Opens a question above the island without attaching a sheet that moves and
/// reskins its borderless surface. The island gets the keyboard back afterwards.
enum NotchIslandAlert {
    static func run(_ alert: NSAlert, above island: NSWindow?) -> NSApplication.ModalResponse {
        let level = island.flatMap { $0.isVisible ? NSWindow.Level(rawValue: $0.level.rawValue + 1) : nil }
        return present(above: island, level: level, raise: { alert.window.level = $0 }) {
            alert.window.titlebarAppearsTransparent = true
            NSApp.activate(ignoringOtherApps: true)
            return alert.runModal()
        }
    }

    // Activation and key changes can each undo the initial window level.
    // Every observer belongs to a single modal session.
    static func present(above presenter: NSWindow?, level: NSWindow.Level?,
                        raise: @escaping (NSWindow.Level) -> Void,
                        run: () -> NSApplication.ModalResponse) -> NSApplication.ModalResponse {
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        defer {
            for token in tokens { center.removeObserver(token) }
            if let presenter, presenter.isVisible { presenter.makeKey() }
        }
        if let level {
            for name in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification] {
                tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in raise(level) })
            }
            DispatchQueue.main.async { raise(level) }
        }
        return run()
    }
}
