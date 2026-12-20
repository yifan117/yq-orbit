// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: separate per-display ownership from full-screen window confirmation.

import AppKit
import CoreGraphics

/// Full screen an app draws on its own, without a macOS full-screen Space.
/// Games built on GLFW or SDL raise one borderless window over the menu bar
/// on the current desktop, so Space queries never report them. Apps like VLC
/// fill the display with a normal-level window and hide the menu bar themselves.
enum NotchAppFullscreen {
    /// macOS raises a display-spanning overlay at this layer for active drags;
    /// it belongs to the drag session rather than an exclusive full-screen app.
    static let draggingLayer = Int(CGWindowLevelForKey(.draggingWindow))

    struct WindowInfo: Equatable {
        let number: CGWindowID
        let ownerPID: pid_t
        let layer: Int
        let alpha: Double
        let bounds: CGRect
    }

    /// Displays an app covers with its own full screen, judged per display.
    /// `windows` run front to back. The app in front on a display owns its
    /// topmost visible level 0 window, so a window of another app, or one
    /// the Dock raises over the display, never counts. That app covers the
    /// display with a window raised above normal windows (the frontmost app
    /// counts even with no level 0 window at all, as games), or with a level 0
    /// window it hid the menu bar for. A zoomed window under a menu bar the
    /// user auto-hides keeps the island. Only the frontmost app sets the
    /// presentation options, so a level 0 window is confirmed while its app
    /// is frontmost and stays so, by window number, while it still fills
    /// the display, even behind another window. The frontmost app's leading
    /// normal window rechecks the menu bar; its other windows keep their
    /// confirmation when focus moves to another display. Returns the covered
    /// displays and confirmed set.
    static func coveredDisplays(windows: [WindowInfo], frontmostPID: pid_t?, ownPID: pid_t,
                                displays: [CGDirectDisplayID: CGRect], menuBarHidden: Bool,
                                confirmed: Set<CGWindowID>)
        -> (displays: Set<CGDirectDisplayID>, confirmed: Set<CGWindowID>) {
        let normal = windows.filter { $0.layer == 0 && $0.alpha > 0 }
        let leading = normal.first { $0.ownerPID == frontmostPID }?.number
        var owners: [CGDirectDisplayID: pid_t] = [:]
        for window in normal where window.ownerPID != ownPID {
            for (id, frame) in displays where owners[id] == nil && !frame.intersection(window.bounds).isEmpty {
                owners[id] = window.ownerPID
            }
            if owners.count == displays.count { break }
        }

        // Confirmation belongs to a normal window even if it is behind
        // another app. Coverage belongs to the current owner of the display.
        var kept = Set<CGWindowID>()
        var covered = Set<CGDirectDisplayID>()
        for window in windows where window.ownerPID != ownPID && window.alpha > 0 {
            let active = window.ownerPID == frontmostPID
            let ordinary = window.layer == 0
            if ordinary {
                let remembered = window.number != leading && confirmed.contains(window.number)
                guard remembered || (active && menuBarHidden) else { continue }
            } else if window.layer < 0 || window.layer == draggingLayer {
                continue
            }
            for (id, frame) in displays where covers(window.bounds, frame) {
                if ordinary { kept.insert(window.number) }
                if owners[id] == window.ownerPID || (!ordinary && active) { covered.insert(id) }
            }
        }
        return (covered, kept)
    }

    /// Allows a point of rounding on each edge.
    static func covers(_ window: CGRect, _ display: CGRect) -> Bool {
        guard !display.isEmpty else { return false }
        return window.insetBy(dx: -1, dy: -1).contains(display)
    }

    /// Level 0 windows confirmed as full screen by an earlier read. Read and
    /// written on the main thread only.
    private static var confirmed = Set<CGWindowID>()

    /// Reads the windows on screen, front to back. The presentation options
    /// are the frontmost app's, as it sets them itself.
    static func coveredDisplays() -> Set<CGDirectDisplayID> {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let windows = onScreenWindows() else { return [] }
        let menuBarHidden = !NSApp.currentSystemPresentationOptions
            .intersection([.autoHideMenuBar, .hideMenuBar]).isEmpty
        let result = coveredDisplays(windows: windows,
                                     frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                     ownPID: ownPID, displays: activeDisplays(), menuBarHidden: menuBarHidden,
                                     confirmed: confirmed)
        confirmed = result.confirmed
        return result.displays
    }

    /// The windows on screen, front to back, or nil when the window server
    /// did not answer. Shared with the window switcher's exclusive full
    /// screen check.
    static func onScreenWindows(ownerPID: pid_t? = nil) -> [WindowInfo]? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        return rows?.compactMap { window(from: $0, ownerPID: ownerPID) }
    }

    static func window(from row: [String: Any], ownerPID: pid_t?) -> WindowInfo? {
        func number(_ key: CFString) -> NSNumber? { row[key as String] as? NSNumber }
        guard let owner = number(kCGWindowOwnerPID)?.int32Value else { return nil }
        if let ownerPID, owner != ownerPID { return nil }

        guard let id = number(kCGWindowNumber), let layer = number(kCGWindowLayer),
              let fields = row[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: fields) else { return nil }
        return WindowInfo(number: id.uint32Value, ownerPID: owner, layer: layer.intValue,
                          alpha: number(kCGWindowAlpha)?.doubleValue ?? 1, bounds: bounds)
    }

    static func activeDisplays() -> [CGDirectDisplayID: CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [:] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [:] }
        var frames: [CGDirectDisplayID: CGRect] = [:]
        for id in ids.prefix(Int(count)) { frames[id] = CGDisplayBounds(id) }
        return frames
    }
}
