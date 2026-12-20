// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Index pre-hold window bounds by owner and window number.
// Modified by YQ Software Solutions on 2026-12-20. Separated retryable work area changes from stale activation requests.

import AppKit

/// Captured before the temporary Dock preference can change any window bounds.
/// Keep all visible windows so moving between Dock icons retains the same baseline.
struct DockPreviewFrameRestoration {
    private struct WindowKey: Hashable {
        let owner: pid_t
        let number: CGWindowID
    }

    // Keep only the geometry needed after the hold. Preserve the first
    // record even if its bounds are missing or unreadable.
    private let frames: [WindowKey: CGRect]

    private let screens: [Screen]

    private struct Screen {
        let id: CGDirectDisplayID
        let frame: CGRect
        let visibleFrame: CGRect
    }

    init() {
        let records = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] ?? []
        var snapshot = [WindowKey: CGRect]()
        snapshot.reserveCapacity(records.count)
        for record in records {
            guard let pid = record[kCGWindowOwnerPID as String] as? NSNumber,
                  let number = record[kCGWindowNumber as String] as? NSNumber else { continue }
            let key = WindowKey(owner: pid.int32Value, number: number.uint32Value)
            guard snapshot[key] == nil else { continue }
            let bounds = record[kCGWindowBounds as String] as? [String: Any]
            snapshot[key] = bounds.flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .null
        }
        frames = snapshot
        screens = NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            return Screen(id: id.uint32Value, frame: Self.axFrame(screen.frame),
                          visibleFrame: Self.axFrame(screen.visibleFrame))
        }
    }

    func restoration(for item: SwitcherItem, isCurrent: @escaping () -> Bool) -> (() -> Void)? {
        guard let windowID = item.windowID, !item.isFullscreen, !item.isMinimized,
              !item.isOnHiddenSpace,
              let original = frames[WindowKey(owner: item.windowOwnerPID, number: windowID)],
              !original.isNull,
              let screen = screens.first(where: { $0.visibleFrame.contains(original) }),
              let currentScreen = Self.screen(screen.id)
        else { return nil }
        let heldVisibleFrame = Self.axFrame(currentScreen.visibleFrame)
        guard heldVisibleFrame != screen.visibleFrame,
              !heldVisibleFrame.contains(original) else { return nil }

        // Activation is immediate. Repair only after the work area has recovered,
        // and only if this exact window still owns focus and was Dock-constrained.
        return {
            Self.restore(item, original: original, screen: screen,
                         heldVisibleFrame: heldVisibleFrame, isCurrent: isCurrent, attempt: 0)
        }
    }

    private static func restore(_ item: SwitcherItem, original: CGRect, screen: Screen,
                                heldVisibleFrame: CGRect, isCurrent: @escaping () -> Bool, attempt: Int) {
        let delay: TimeInterval = attempt == 0 ? 0.15 : 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard isCurrent(), let display = Self.screen(screen.id), axFrame(display.frame) == screen.frame else {
                return
            }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            guard front == item.pid, WindowActivator.focusedWindowID(for: item.windowOwnerPID) == item.windowID
            else { return }

            // Only a work area that has yet to expand can become eligible
            // later. Identity or screen changes above consume the request.
            if axFrame(display.visibleFrame) == screen.visibleFrame {
                WindowActivator.restoreFrameAfterDockHold(item, original: original, heldVisibleFrame: heldVisibleFrame)
            } else if attempt < 15 {
                restore(item, original: original, screen: screen, heldVisibleFrame: heldVisibleFrame,
                        isCurrent: isCurrent, attempt: attempt + 1)
            }
        }
    }

    private static func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    private static func axFrame(_ rect: CGRect) -> CGRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
}
