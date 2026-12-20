// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import CoreGraphics
import Darwin
import Foundation

enum TrafficLightButton {
    case close
    case zoom
}

struct TrafficLightCandidate {
    let pid: pid_t
    let windowID: CGWindowID
    let frame: CGRect
}

struct WindowServerWindowCandidate: Equatable {
    let pid: pid_t
    let windowID: CGWindowID
    let frame: CGRect
}

/// The window server's on-screen list and the scans run over it. Asking for
/// the list and reading a rectangle out of an entry were written out again at
/// every caller, so a mistake in one copy was invisible from the others.
///
/// The two scans stay separate because they are not the same scan: they
/// disagree on the far edge of a window and on what a window that matches
/// geometrically but fails a later check means. Each says why below.
enum WindowServerSupport {
    /// The on-screen windows, front to back, without the desktop and its
    /// icons: scrolling the empty desktop must fall through to the app in
    /// front rather than answer with the file manager behind everything.
    static func onScreenWindowInfo() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                   kCGNullWindowID) as? [[String: Any]] ?? []
    }

    /// The same list, reduced to what a pointer lookup needs.
    static func onScreenWindows() -> [MouseAppExceptionSupport.Window] {
        MouseAppExceptionSupport.windows(from: onScreenWindowInfo())
    }

    /// The window a click at `point` would reach, found the way AppKit routes
    /// clicks: the window server's own hit test, which skips input-transparent
    /// overlays and the parts of a window that let events through, such as
    /// the Dock's screen-wide window away from the Dock. `point` is in
    /// CoreGraphics coordinates, origin top-left. Main thread only.
    static func receivingWindow(at point: CGPoint) -> CGWindowID? {
        guard let primary = NSScreen.screens.first else { return nil }
        let cocoaPoint = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        let number = NSWindow.windowNumber(at: cocoaPoint, belowWindowWithWindowNumber: 0)
        guard number > 0 else { return nil }
        return CGWindowID(exactly: number)
    }

    static func bounds(from window: [String: Any]) -> CGRect? {
        guard let raw = window[kCGWindowBounds as String] as? [String: Any],
              let x = (raw["X"] as? NSNumber)?.doubleValue,
              let y = (raw["Y"] as? NSNumber)?.doubleValue,
              let width = (raw["Width"] as? NSNumber)?.doubleValue,
              let height = (raw["Height"] as? NSNumber)?.doubleValue else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    // Keep decoding lazy. An invalid first match must not make a later
    // duplicate ID supply its owner or bounds.
    private struct Row {
        let fields: [String: Any]
        var number: CGWindowID? { (fields[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        var owner: pid_t? { (fields[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value }
        var normal: Bool {
            (fields[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
                && ((fields[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0
        }
        var frame: CGRect? { WindowServerSupport.bounds(from: fields) }

        func hit(at point: CGPoint, includingFarEdges: Bool, excluding own: pid_t) -> (CGRect, pid_t)? {
            guard let frame, frame.width >= 80, frame.height >= 80 else { return nil }
            if includingFarEdges {
                guard point.x >= frame.minX, point.x <= frame.maxX,
                      point.y >= frame.minY, point.y <= frame.maxY else { return nil }
            } else if !frame.contains(point) { return nil }
            guard normal, let owner, owner != own else { return nil }
            return (frame, owner)
        }
    }

    /// One window's rectangle, straight from the window server.
    ///
    /// The window server composites this window every frame, so it already
    /// holds the answer. Asking the owning application the same question over
    /// Accessibility means waiting on that application's main thread, which is
    /// exactly the thread that is busy while the user drags something inside
    /// it. Nothing on an input path should wait on another process.
    static func frame(ofWindowID windowID: CGWindowID) -> CGRect? {
        guard let infos = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID)
                as? [[String: Any]] else { return nil }
        return frame(ofWindowID: windowID, in: infos)
    }

    /// The scan itself, over a list the caller supplies. The window server can
    /// answer for a window that has gone, so the identifier is matched rather
    /// than trusting the first entry back.
    static func frame(ofWindowID windowID: CGWindowID, in windows: [[String: Any]]) -> CGRect? {
        windows.lazy.map(Row.init).first { $0.number == windowID }?.frame
    }

    /// The process that owns one window, straight from the window server.
    static func ownerProcessID(ofWindowID windowID: CGWindowID) -> pid_t? {
        guard let infos = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID)
                as? [[String: Any]] else { return nil }
        return ownerProcessID(ofWindowID: windowID, in: infos)
    }

    /// The scan itself, matching the identifier like the rectangle scan.
    static func ownerProcessID(ofWindowID windowID: CGWindowID, in windows: [[String: Any]]) -> pid_t? {
        windows.lazy.map(Row.init).first { $0.number == windowID }?.owner
    }

    /// The app that owns the normal window in front of all the others, the
    /// one the person is looking at. Being the active app does not settle
    /// it: a click on the desktop makes the file manager active while its
    /// windows stay under another app's. A fully transparent window is in
    /// front of nothing, so the scan looks past it.
    static func frontWindowOwner(in windows: [[String: Any]]) -> pid_t? {
        windows.lazy.map(Row.init).first { $0.normal }?.owner
    }

    /// The frontmost window that answers for a click, with the edges compared
    /// by hand so that a point sitting exactly on the right or bottom edge is
    /// still inside, which `CGRect.contains` would drop. Every condition is
    /// one guard: a window failing any of them is not the window being asked
    /// about, so the scan keeps going to the one behind it.
    static func windowCandidate(in windows: [[String: Any]],
                                at point: CGPoint,
                                ownProcessID: pid_t,
                                pidIsEligible: (pid_t) -> Bool) -> WindowServerWindowCandidate? {
        for row in windows.lazy.map(Row.init) {
            guard let (frame, pid) = row.hit(at: point, includingFarEdges: true, excluding: ownProcessID),
                  pidIsEligible(pid), let id = row.number else { continue }
            return WindowServerWindowCandidate(pid: pid, windowID: id, frame: frame)
        }
        return nil
    }

    /// The traffic light a click landed on, if any. `CGRect.contains` decides
    /// what the point is over, so the far edge belongs to the window next to
    /// this one rather than to both. Once a window does contain the point the
    /// scan is over either way: a click that landed on the window in front
    /// must not be handed to a window behind it just because this one turned
    /// out to be an app the feature leaves alone, or because the point missed
    /// the buttons.
    static func trafficLightCandidate(in windows: [[String: Any]],
                                      at point: CGPoint,
                                      button: TrafficLightButton,
                                      ownProcessID: pid_t,
                                      pidIsEligible: (pid_t) -> Bool) -> TrafficLightCandidate? {
        for row in windows.lazy.map(Row.init) {
            guard let (frame, pid) = row.hit(at: point, includingFarEdges: false, excluding: ownProcessID),
                  let id = row.number else { continue }
            guard pidIsEligible(pid), contains(point, inTrafficLightAreaOf: frame, button: button)
            else { return nil }
            return TrafficLightCandidate(pid: pid, windowID: id, frame: frame)
        }
        return nil
    }

    static func contains(_ point: CGPoint,
                         inTrafficLightAreaOf bounds: CGRect,
                         button: TrafficLightButton) -> Bool {
        let dx = point.x - bounds.minX
        let dy = point.y - bounds.minY
        guard dy >= -6, dy <= 46 else { return false }

        switch button {
        case .close:
            return dx >= -6 && dx <= 52
        case .zoom:
            return dx >= 42 && dx <= 104
        }
    }

    /// Whether a click is on the close button by its place alone, for when
    /// Accessibility cannot point at the button. The close area above also
    /// takes the minimize button, which only Accessibility tells apart, and a
    /// minimize taken for a close quits the app (issue #3249). Every title
    /// bar style insets the close button as far from the window's left edge
    /// as from its top, its center 16 to 26 pt in, and puts the minimize
    /// button 20 to 23 pt to its right on the same row (measured on macOS 27
    /// with the current and the macOS 15 SDK, title bar and every toolbar
    /// style). So a click counts only within 9 pt of that diagonal along its
    /// row: 91 to 97 percent of the close button's dot, and never the 7 pt
    /// dot of another button, the nearest of which starts 10.2 pt away.
    static func contains(_ point: CGPoint, inCloseButtonOf bounds: CGRect) -> Bool {
        let dx = point.x - bounds.minX
        let dy = point.y - bounds.minY
        return dx >= 0 && dy >= 0 && max(dx, dy) <= 35 && abs(dx - dy) <= 9
    }
}
