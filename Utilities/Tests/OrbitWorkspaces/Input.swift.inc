// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

import AppKit

enum DockPreviewSupport {
    static let prefetchLead = 0.1
    static let panelStayMargin: CGFloat = 6
    // DockSupport
}
final class Dock {
    final class App: NSObject { var bundleIdentifier = "allowed" }
    final class Target {
        let app = App(), pid: pid_t = 10
        var isCurrent = true
    }
    struct DockHit { let app: App }
    struct Hover {
        let token = UUID(), target = Target()
        var windows: [SwitcherItem]?
        var prefetchWorkItem: DispatchWorkItem?
    }
    final class DispatchQueue {
        static let main = DispatchQueue()
        var jobs = [DispatchWorkItem]()
        func asyncAfter(deadline: DispatchTime, execute: DispatchWorkItem) { jobs.append(execute) }
    }
    var isVisible = true, hasEnteredPanel = false, near = false
    var windows = [SwitcherItem(windowID: nil), .init(windowID: 2), .init(windowID: 3)]
    var selectedWindowID: CGWindowID? = 2
    var previews = [CGWindowID]()
    func preview(_ item: SwitcherItem) { previews.append(item.windowID!) }
    var activePanelFrame: CGRect? = CGRect(x: 10, y: 10, width: 20, height: 20)
    var activeCorridor: CGRect? = CGRect(x: 0, y: 0, width: 100, height: 100)
    let currentSession: Target? = Target()
    var appFilter: Dock { self }
    func allows(_ id: String) -> Bool { id == "allowed" }
    var hits = [CGPoint]()
    var hit: DockHit?
    func isNearDock(_ point: CGPoint) -> Bool { near }
    func dockHit(at point: CGPoint) -> DockHit? { hits.append(point); return hit }
    var pendingHover: Hover?
    static var read: () -> Void = {}
    static func previewableWindows(for pid: pid_t) -> [SwitcherItem] { read(); return [.init(windowID: 3)] }
    // Zone
    // Dock
    func check(_ suite: TestSuite) {
        selectAdjacentWindow(offset: -1)
        isVisible = false
        selectAdjacentWindow(offset: 1)
        suite.expect(previews == [3], "wrap over missing IDs and skip hidden panels")
        let raw = CGPoint(x: 1, y: 99)
        func zone(_ x: CGFloat) -> Zone { currentZone(point: CGPoint(x: x, y: 10), axPoint: raw) }
        guard case .panel = zone(5), case .openingPath = zone(42) else { return suite.expect(false, "panel margin and corridor") }
        suite.expect(hits.isEmpty, "stay off AX away from the Dock")
        near = true
        hit = DockHit(app: currentSession!.app)
        guard case .ownIcon = zone(42) else { return suite.expect(false, "own icon beats corridor") }
        suite.expect(hits == [raw], "hit testing uses AX coordinates")
        hit = DockHit(app: App())
        guard case .otherIcon = zone(42) else { return suite.expect(false, "neighbor wins") }
        hit?.app.bundleIdentifier = "blocked"
        guard case .outside = zone(42) else { return suite.expect(false, "filtered icon blocks path") }
        hit = nil
        hasEnteredPanel = true
        guard case .outside = zone(42) else { return suite.expect(false, "no return through corridor") }

        pendingHover = Hover()
        isVisible = true
        schedulePrefetch(token: pendingHover!.token, delay: 0.2)
        suite.expect(DispatchQueue.main.jobs.isEmpty, "no inventory prefetch while switching an open panel")
        isVisible = false
        func readHover(_ during: @escaping () -> Void) {
            pendingHover = Hover()
            Self.read = during
            schedulePrefetch(token: pendingHover!.token, delay: 0.3)
            DispatchQueue.main.jobs.removeFirst().perform()
            Self.read = {}
        }
        readHover { self.pendingHover = Hover() }
        suite.expect(pendingHover?.windows == nil, "a replacement hover cannot inherit another app's read")
        readHover { self.pendingHover?.target.isCurrent = false }
        suite.expect(pendingHover?.windows == nil, "a stale process cannot publish")
        readHover {}
        suite.expect(pendingHover?.windows?.first?.windowID == 3, "the current hover receives its inventory")
    }
}

enum SessionActivitySupport {
    // Session
}
final class Keys {
    enum DefaultsKey { case switcherEnabled, switcherTakeOverSystemShortcuts, switcherShortcut,
                            switcherWindowShortcut, switcherIgnoreHoverSelection }
    final class UserDefaults {
        static let standard = UserDefaults()
        var enabled: Set<DefaultsKey> = [.switcherEnabled]
        func bool(forKey key: DefaultsKey) -> Bool { enabled.contains(key) }
    }
    enum AppFeature { case switcher; var isAvailable: Bool { true } }
    final class SessionActivity { static let shared = SessionActivity(); var isActive = true }
    static var trusted = true, secure = false
    static func AXIsProcessTrusted() -> Bool { trusted }
    static func IsSecureEventInputEnabled() -> Bool { secure }
    enum GlobalShortcut {
        case switcherDefault, switcherWindowDefault
        static func saved(for key: DefaultsKey, fallback: Self) -> Self { fallback }
    }
    static let allWindowsShortcut: GlobalShortcut? = nil
    enum SwitcherNativeSymbolicHotKey { static let ids: Set<Int32> = [7] }
    enum SymbolicHotKeys {
        static var reads = 0
        static func entries(for ids: Set<Int32>) -> [Int32]? { reads += 1; return Array(ids) }
    }
    enum SwitcherSupport {
        // Navigation
        static func nativeHotkeyIDs(takeOverSystemShortcuts: Bool, secureInputEnabled: Bool,
                                    appsShortcut: GlobalShortcut, windowShortcut: GlobalShortcut,
                                    allWindowsShortcut: GlobalShortcut?, liveEntries: [Int32]) -> Set<Int32> {
            secureInputEnabled || !takeOverSystemShortcuts ? [] : Set(liveEntries)
        }
    }
    enum NSEvent { static var mouseLocation = CGPoint(x: 4, y: 0) }
    var sessionActive = true, usesIconRowLayout = false, isWrapped = false, userNavigated = false
    var windows = [1, 2, 3], selectedIndex = 1, columns = 2
    var iconRowLayout: Keys { self }
    var grid: Keys { self }
    var hoveredWindowIndex: Int?
    var hoverAnchor: CGPoint? = .zero
    var trace = [String]()
    var yieldsToExclusiveFullscreen = false, routeYieldsToExclusiveFullscreen = false
    let routeLock = NSLock()
    var routePendingStarts = [1]
    var secureInputReplays: Keys { self }
    func invalidate() { trace.append("invalidate") }
    func cancelSession() { trace.append("cancel") }
    func restoreNativeHotkeys() { trace.append("restore") }
    func applyNativeHotkeySuppressionIfTapLive() { trace.append("resume") }
    func moveIconRowSelection(movingDown: Bool) { trace.append("row \(movingDown)") }
    func advanceWindowInSelectedApp(by delta: Int) { trace.append("step \(delta)") }
    // Keys
    func check(_ suite: TestSuite) {
        suite.expect(Self.launchTakeoverIDs().isEmpty, "takeover disabled")
        UserDefaults.standard.enabled.insert(.switcherTakeOverSystemShortcuts)
        Self.trusted = false
        suite.expect(Self.launchTakeoverIDs().isEmpty && SymbolicHotKeys.reads == 0, "skip shortcut reads without AX")
        Self.trusted = true
        Self.secure = true
        suite.expect(Self.launchTakeoverIDs().isEmpty, "secure input reaches the takeover policy")
        Self.secure = false
        suite.expect(Self.launchTakeoverIDs() == [7], "eligible launch takes live keys")
        hoverSelect(index: 2)
        suite.expect(selectedIndex == 1 && hoveredWindowIndex == 2 && hoverAnchor != nil, "four points keep the anchor")
        NSEvent.mouseLocation.y = 1
        UserDefaults.standard.enabled.insert(.switcherIgnoreHoverSelection)
        hoverSelect(index: 2)
        suite.expect(hoverAnchor == nil && !userNavigated, "release the anchor even with selection disabled")
        UserDefaults.standard.enabled.remove(.switcherIgnoreHoverSelection)
        hoverSelect(index: 2)
        suite.expect(selectedIndex == 2 && userNavigated, "selection reads the live preference after release")
        selectedIndex = 1
        userNavigated = false
        moveSelection(by: 0)
        suite.expect(!userNavigated && selectedIndex == 1, "zero movement leaves the grid alone")
        moveSelection(by: -1)
        suite.expect(!userNavigated, "grid edge does not commit navigation")
        moveSelection(by: 1)
        suite.expect(userNavigated && selectedIndex == 2, "clamp to the short row")
        usesIconRowLayout = true
        moveSelection(by: -2)
        isWrapped = true
        moveSelection(by: 1)
        suite.expect(trace == ["step -1", "row true"], "icon layout selects the correct navigation unit")
        trace = []
        setYieldsToExclusiveFullscreen(true)
        setYieldsToExclusiveFullscreen(true)
        suite.expect(routePendingStarts.isEmpty && routeYieldsToExclusiveFullscreen, "retire pending starts while yielding")
        setYieldsToExclusiveFullscreen(false)
        suite.expect(trace == ["invalidate", "cancel", "restore", "resume"], "yield exactly once and resume after release")
    }
}
