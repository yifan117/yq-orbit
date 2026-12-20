// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Revise icon resolution and window state copies.
// Modified by YQ Software Solutions, 20 December 2026. Share title comparison across window detail and accessibility labels.

import AppKit
import CoreGraphics

enum SwitcherAppIconCache {
    private static let lock = NSLock()
    private static var icons: [pid_t: NSImage]?

    static func beginSession() {
        lock.withLock { icons = [:] }
    }

    static func endSession() {
        lock.withLock { icons = nil }
    }

    static func icon(for pid: pid_t) -> NSImage? {
        if let cached = lock.withLock({ icons?[pid] }) { return cached }
        guard let resolved = stableBundleIcon(pid: pid,
                                              appearance: NSApplication.shared.effectiveAppearance)
        else { return nil }
        // Outside a switcher session, Dock previews must resolve the current icon.
        lock.withLock { icons?[pid] = resolved }
        return resolved
    }

    static func declaredDockIconURL(bundleURL: URL,
                                    resourceName: String?,
                                    darkMode: Bool) -> URL? {
        guard let name = resourceName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, !name.hasPrefix("/") else { return nil }
        let root = bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let resources = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        guard resources.path.hasPrefix(root.path + "/") else { return nil }

        func resource(_ relative: String) -> URL? {
            let file = resources.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
            guard file.path.hasPrefix(resources.path + "/") else { return nil }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &directory),
                  !directory.boolValue else { return nil }
            return file
        }

        // Each appearance variant is derived from the declared name, never
        // from a previous substitution. Retain the original as a fallback.
        for suffix in ["-dark-color.", "-dark."] {
            let from = darkMode ? "-light." : suffix
            let to = darkMode ? suffix : "-light."
            if name.contains(from), let url = resource(name.replacingOccurrences(of: from, with: to)) {
                return url
            }
        }
        return resource(name)
    }

    private static func stableBundleIcon(pid: pid_t, appearance: NSAppearance) -> NSImage? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let darkMode = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        func bundleImage(_ url: URL) -> NSImage {
            if let identifier = app.bundleIdentifier,
               let preference = CFPreferencesCopyAppValue("DockIconResourceName" as CFString,
                                                          identifier as CFString) as? String,
               let file = declaredDockIconURL(bundleURL: url, resourceName: preference, darkMode: darkMode),
               let image = NSImage(contentsOf: file) {
                return image
            }
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        guard let source = app.bundleURL.map(bundleImage) ?? app.icon else { return nil }
        return NSImage(size: source.size, flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance { source.draw(in: rect) }
            return true
        }
    }
}

enum WindowSwitchMinimizedPlacement: String, CaseIterable {
    case normal
    case end
    case hidden
}

/// One selectable entry in the switcher. Most entries are real user-facing
/// windows; Finder can also appear as an app entry when it has no windows, so
/// the user can still switch to the desktop/menu bar like the system switcher.
struct SwitcherItem: Identifiable, Equatable {
    let id: String
    var title: String
    let appName: String
    /// The regular app represented by this entry. App grouping, icons, MRU,
    /// activation and quit actions use this process.
    let pid: pid_t
    /// The process that actually owns `windowID`. Multi-process apps can render
    /// their user-facing windows in an embedded accessory helper.
    let windowOwnerPID: pid_t
    /// The backing CGWindow: thumbnails and AX raising go through it.
    let windowID: CGWindowID?
    let isOnScreen: Bool
    let isAppHidden: Bool
    let isMinimized: Bool
    let isFullscreen: Bool
    /// The window belongs only to Spaces that are not currently visible.
    let isOnHiddenSpace: Bool
    /// Window-server coordinates, top-left origin: `kCGWindowBounds`, or the
    /// Accessibility position and size when the window server has no usable
    /// bounds. Never an AppKit (bottom-left) frame, so it can be compared with
    /// `CGDisplayBounds` directly. `.zero` for an entry without a window.
    let frame: CGRect

    /// The window whose thumbnail represents this entry.
    var previewWindowID: CGWindowID? { windowID }

    /// Label shown under the thumbnail; untitled windows fall back to the app name.
    var displayTitle: String {
        title.isEmpty ? appName : title
    }

    func windowLabel(noOpenWindow: String) -> String {
        isAppEntry ? noOpenWindow : displayTitle
    }

    /// The line under an app's name, when there is one worth reading. A window
    /// titled after its own app would only repeat the line above it, which is
    /// the same rule `displaySubtitle` already applies the other way round.
    func windowDetail(noOpenWindow: String) -> String? {
        guard !isAppEntry else { return noOpenWindow }
        return distinctLabels?.title
    }

    /// Secondary label used when the window title does not already identify the
    /// app. This keeps crowded switcher grids readable without repeating text.
    var displaySubtitle: String? {
        distinctLabels?.app
    }

    // Compare cleaned names, but keep the window's original text for presentation.
    private var distinctLabels: (title: String, app: String)? {
        let app = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let window = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !window.isEmpty && !app.isEmpty else { return nil }
        return window.caseInsensitiveCompare(app) == .orderedSame ? nil : (title, app)
    }

    var accessibilityTitle: String {
        guard let labels = distinctLabels else { return displayTitle }
        return "\(labels.title), \(labels.app)"
    }

    /// Whether this entry stands for the app itself because it has no window
    /// to switch to. Those entries have no thumbnail to draw and no window to
    /// name, so several places have to present them differently.
    var isAppEntry: Bool { windowID == nil }

    /// A hidden app follows the minimized-windows placement only when the
    /// user explicitly opts in; an actually minimized window always does.
    func isMinimizedForPlacement(treatHiddenAppsLikeMinimized: Bool) -> Bool {
        isMinimized || (treatHiddenAppsLikeMinimized && isAppHidden)
    }

    /// What the screen reader hears. An app entry replaces the window title
    /// with its state on screen, so the label has to carry that state too or
    /// the entry sounds identical to a window of the same app.
    ///
    /// Lives on the model rather than beside one view: the Dock preview card
    /// draws the same badges and owes its reader the same sentence.
    func spokenLabel(noOpenWindow: String,
                     hiddenApp: String,
                     otherDesktop: String) -> String {
        let subject = isAppEntry ? [appName, noOpenWindow] : [accessibilityTitle]
        let states = [isAppHidden ? hiddenApp : nil, isOnHiddenSpace ? otherDesktop : nil]
        return (subject + states.compactMap { $0 }).joined(separator: ", ")
    }

    /// Prefer an explicitly declared alternate icon, otherwise use the system
    /// bundle icon. Reuse the image only while a switcher session is open.
    var appIcon: NSImage? {
        SwitcherAppIconCache.icon(for: pid)
    }

    func withMinimized(_ minimized: Bool) -> SwitcherItem {
        updating(onScreen: !minimized, minimized: minimized, hiddenSpace: isOnHiddenSpace)
    }

    func withHiddenSpaceState(_ hidden: Bool) -> SwitcherItem {
        updating(onScreen: isOnScreen, minimized: isMinimized, hiddenSpace: hidden)
    }

    private func updating(onScreen: Bool, minimized: Bool, hiddenSpace: Bool) -> SwitcherItem {
        SwitcherItem(id: id, title: title, appName: appName, pid: pid, windowOwnerPID: windowOwnerPID,
                     windowID: windowID, isOnScreen: onScreen, isAppHidden: isAppHidden,
                     isMinimized: minimized, isFullscreen: isFullscreen, isOnHiddenSpace: hiddenSpace,
                     frame: frame)
    }

    static func window(id: CGWindowID, title: String, appName: String, pid: pid_t,
                       windowOwnerPID: pid_t? = nil,
                       isOnScreen: Bool, isAppHidden: Bool = false,
                       isMinimized: Bool = false,
                       isFullscreen: Bool = false, frame: CGRect) -> SwitcherItem {
        SwitcherItem(id: "w:\(id)", title: title, appName: appName,
                     pid: pid, windowOwnerPID: windowOwnerPID ?? pid,
                     windowID: id, isOnScreen: isOnScreen,
                     isAppHidden: isAppHidden,
                     isMinimized: isMinimized, isFullscreen: isFullscreen,
                     isOnHiddenSpace: false,
                     frame: frame)
    }

    static func appOnly(appName: String, pid: pid_t,
                        isAppHidden: Bool = false) -> SwitcherItem {
        SwitcherItem(id: "a:\(pid)", title: appName, appName: appName,
                     pid: pid, windowOwnerPID: pid, windowID: nil, isOnScreen: false,
                     isAppHidden: isAppHidden,
                     isMinimized: false, isFullscreen: false,
                     isOnHiddenSpace: false, frame: .zero)
    }
}
