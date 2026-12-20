// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import CoreGraphics

/// Shared by the green button and Window Layout. Window-server bounds are in
/// points and need no screen capture; no window titles or images are read.
enum WindowStageManagerSupport {
    private static let windowManagerDefaults = UserDefaults(suiteName: "com.apple.WindowManager")
    private static let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
    private static var sampledAt: TimeInterval = -.infinity
    private static var sampledFrames: [CGRect] = []

    static func visibleFrame(for screen: NSScreen) -> CGRect {
        adjustedFrame(
            visibleFrame: screen.visibleFrame,
            screenFrame: screen.frame,
            enabled: UserDefaults.standard.bool(forKey: DefaultsKey.windowReserveStageManagerSpace),
            stageManagerEnabled: windowManagerDefaults?.bool(forKey: "GloballyEnabled") == true,
            autoHide: windowManagerDefaults?.object(forKey: "AutoHide") as? Bool,
            dockPosition: dockDefaults?.string(forKey: "orientation"),
            rightToLeft: Locale.current.language.characterDirection == .rightToLeft,
            stripFrames: currentStripFrames())
    }

    /// `stripFrames` is lazy: the default/off paths never query the window server.
    /// Keep the existing menu-bar and Dock exclusions and remove only the strip's
    /// side. A hidden/temporarily unavailable strip gets a 75pt fallback, allowing
    /// a window which already covers it to move out of the way on the first use.
    static func adjustedFrame(visibleFrame: CGRect,
                              screenFrame: CGRect,
                              enabled: Bool,
                              stageManagerEnabled: Bool,
                              autoHide: Bool?,
                              dockPosition: String?,
                              rightToLeft: Bool = false,
                              stripFrames: @autoclosure () -> [CGRect]) -> CGRect {
        guard enabled, stageManagerEnabled, autoHide == false,
              visibleFrame.width > 80, visibleFrame.height > 0 else { return visibleFrame }
        let onRight = dockPosition == "left" || (dockPosition != "right" && rightToLeft)
        // Take the innermost extent of the artwork in a single pass.
        // Compute in screen coordinates so an existing Dock inset counts.
        var extent: CGFloat?
        for item in stripFrames() {
            guard !item.isNull, !item.isInfinite, item.height >= 32,
                  item.minY >= screenFrame.minY, item.maxY <= screenFrame.maxY,
                  item.width >= 16, item.width <= screenFrame.width / 4 else { continue }
            let gap = onRight ? screenFrame.maxX - item.maxX : item.minX - screenFrame.minX
            guard (-1...24).contains(gap) else { continue }
            if onRight {
                extent = min(extent ?? item.minX, item.minX)
            } else {
                extent = max(extent ?? item.maxX, item.maxX)
            }
        }
        let boundary = onRight
            ? (extent.map { $0 - 8 } ?? screenFrame.maxX - 75)
            : (extent.map { $0 + 8 } ?? screenFrame.minX + 75)
        let inset = min(max(0, onRight ? visibleFrame.maxX - boundary : boundary - visibleFrame.minX),
                        visibleFrame.width - 80)
        return CGRect(x: visibleFrame.minX + (onRight ? 0 : inset), y: visibleFrame.minY,
                      width: visibleFrame.width - inset, height: visibleFrame.height)
    }

    static func stripFrames(from windows: [[String: Any]], screenTop: CGFloat) -> [CGRect] {
        windows.compactMap { window in
            guard window[kCGWindowOwnerName as String] as? String == "WindowManager",
                  (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return nil }
            return CGRect(x: frame.minX, y: screenTop - frame.maxY,
                          width: frame.width, height: frame.height)
        }
    }

    private static func currentStripFrames() -> [CGRect] {
        // Edge-snap previews may ask on each pointer sample. Share a short-lived
        // snapshot across displays instead of querying on every mouse event.
        let now = ProcessInfo.processInfo.systemUptime
        if now - sampledAt >= 0.25 {
            sampledAt = now
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] ?? []
            sampledFrames = stripFrames(from: windows, screenTop: NSScreen.screens.first?.frame.maxY ?? 0)
        }
        return sampledFrames
    }
}

extension NSScreen {
    var windowLayoutVisibleFrame: CGRect { WindowStageManagerSupport.visibleFrame(for: self) }
}
