// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Coordinate both recording transitions through one state change.

import Foundation

/// Keeps the app's own global shortcuts quiet while the user is recording a
/// new one. Without this, typing a combination the app already answers to
/// fires that feature instead of landing in the field, so the one shortcut a
/// user most wants to change is the one they cannot type.
///
/// The state is a plain flag rather than a counter on purpose. Two fields can
/// never listen at once (only one view holds the keyboard), and if the two
/// ever disagreed, the safe outcome is shortcuts coming back on early, never
/// shortcuts left dead. `end` is therefore idempotent and every exit from
/// recording calls it: a capture, Escape, losing focus, the window closing,
/// the view going away and the app losing front.
enum ShortcutCapture {
    private(set) static var isCapturing = false

    /// Releases every global key the app holds. Main thread only, like the
    /// services it drives.
    static func begin() {
        setRecording(true)
    }

    /// Re-read preferences on exit so features disabled during capture stay off.
    static func end() {
        setRecording(false)
    }

    private static func setRecording(_ recording: Bool) {
        guard recording != isCapturing else { return }
        // Publish first. A service can consult this flag during suspension or sync.
        isCapturing = recording
        // Keep the switcher tap installed throughout recording (issue #275).
        AppSwitcher.shared.setCapturingShortcut(recording)
        guard recording else {
            FeatureRuntime.shared.sync(GlobalShortcutRole.featuresToSilenceWhileRecording)
            return
        }

        HotkeyManager.shared.setEnabled(false)
        ShelfService.shared.suspendShortcut()
        ClipboardHistoryService.shared.suspendShortcut()
        SoundOutputSwitcher.shared.suspendShortcut()
        WindowLayoutService.shared.suspendShortcuts()
        QuickToolHotkey.unregisterAll()
    }
}
