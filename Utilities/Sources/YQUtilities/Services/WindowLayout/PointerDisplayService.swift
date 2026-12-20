// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit

/// Sends the pointer to the centre of the next display on a shortcut, in the
/// same order Next display cycles through. Warping the pointer needs no
/// permission.
final class PointerDisplayService: ObservableObject {
    static let shared = PointerDisplayService()

    @Published private(set) var shortcutRegistrationFailed = false

    private let hotkey = QuickToolHotkey(id: 80)

    private init() {
        hotkey.onPress = { [weak self] in self?.moveToNextDisplay() }
    }

    func syncWithPreferences() {
        let enabled = AppFeature.windowLayout.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.pointerDisplayEnabled)
        // Like Window Layout's other keys, this one steps aside while an app
        // from Ignore apps is in front, so the key reaches that app.
        let front = NSWorkspace.shared.frontmostApplication
        let paused = WindowLayoutIgnoredApps.shared.contains(bundleID: front?.bundleIdentifier,
                                                             executablePath: front?.executableURL?.path)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled && !paused,
                                                  shortcut: GlobalShortcutRole.pointerNextDisplay.savedShortcut,
                                                  storageKey: DefaultsKey.pointerDisplayShortcut)
    }

    func suspend() {
        hotkey.unregister()
    }

    func moveToNextDisplay() {
        let displays = NSScreen.screens
        let frames = displays.map(\.frame)
        guard let index = Self.destination(in: frames, pointer: NSEvent.mouseLocation) else { return }
        let displayID = displays[index].displayID
        guard displayID != 0 else { return }
        let bounds = CGDisplayBounds(displayID)
        CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
        // Without this the next physical movement can snap the pointer back
        // to where it was before the warp.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // Use the same frame snapshot for hit testing and ordering. AppKit
    // includes the top row and excludes the bottom row at a display seam.
    private static func destination(in frames: [CGRect], pointer: @autoclosure () -> CGPoint) -> Int? {
        guard let start = frames.firstIndex(where: { NSMouseInRect(pointer(), $0, false) }) else { return nil }
        return WindowLayoutGeometry.adjacentDisplayIndex(currentIndex: start, frames: frames, movingForward: true)
    }
}
