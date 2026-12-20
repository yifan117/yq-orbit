// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Share status window filtering and host matching.

import AppKit
import ApplicationServices

/// Geometry only: never reads menu titles, opens menus or requests permission.
/// Run off-main. Missing geometry fails closed rather than covering a menu.
enum NotchMenuBarSpace {
    static func measure(pid: pid_t, geometry: NotchGeometry, primaryTop: CGFloat,
                        ownWindow: Int, hasAccessibility: () -> Bool = AXIsProcessTrusted) -> CGFloat? {
        guard hasAccessibility() else { return nil }
        let reader = NotchMenuBarAXReader(primaryTop: primaryTop)
        let app = AXUIElementCreateApplication(pid)
        guard let menu = reader.element(app, kAXMenuBarAttribute),
              let items = reader.children(menu), !items.isEmpty,
              let menuItems = NotchMenuBarLayout.completeFrames(items, limit: 64, read: reader.frame)
        else { return nil }
        guard let windows = statusWindows(ownWindow: ownWindow, primaryTop: primaryTop, includeOverlay: true)
        else { return nil }
        let statusItems = windows.compactMap { item -> CGRect? in
            let rect = item.frame
            guard NotchMenuBarLayout.isClickableStatusItem(width: rect.size.width, height: rect.size.height,
                                                            alpha: item.alpha, screen: geometry.screen,
                                                            barHeight: geometry.menuBarHeight) else { return nil }
            return rect
        }
        let requiresExtras: Bool
        if #available(macOS 27, *) { requiresExtras = true } else { requiresExtras = false }
        guard let measured = NotchMenuBarLayout.statusFrames(
            screen: geometry.screen, barHeight: geometry.menuBarHeight, windows: statusItems,
            requiresExtras: requiresExtras, extras: { bar in
                NotchStatusItemOwners.shared.frames(reader: reader, modernBar: requiresExtras ? bar : nil)
            }),
              reader.timeRemaining > 0 else { return nil }
        return NotchMenuBarLayout.measuredSideRoom(screen: geometry.screen, cameraWidth: geometry.cameraWidth,
                                                   barHeight: geometry.menuBarHeight, menuItems: menuItems,
                                                   statusItems: measured, physicalCamera: geometry.physicalCamera)
    }

    /// On modern systems Window Server may expose a single window for the bar.
    /// Its AX host has a direct child for each slot. Read each bar once, keeping
    /// individual positive results even if a different slot cannot be measured.
    static func hostedStatusItems(bars: [CGDirectDisplayID: CGRect], primaryTop: CGFloat) -> [CGDirectDisplayID: [CGRect]] {
        let reader = NotchMenuBarAXReader(primaryTop: primaryTop)
        var result: [CGDirectDisplayID: [CGRect]] = [:]
        for host in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent") {
            let app = AXUIElementCreateApplication(host.processIdentifier)
            guard let windows = reader.children(app, attribute: kAXWindowsAttribute), windows.count <= 32 else { continue }
            for window in windows {
                guard let bounds = reader.frame(window),
                      let (id, bar) = bars.first(where: { matchesHost(bounds, bar: $0.value) }),
                      let slots = reader.children(window), slots.count <= 128 else { continue }
                for slot in slots {
                    guard let frame = reader.frame(slot),
                          NotchMenuBarLayout.isClickableStatusItem(width: frame.width, height: frame.height, alpha: 1,
                                                                  screen: bar, barHeight: bar.height),
                          bar.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
                    result[id, default: []].append(frame.intersection(bar))
                }
            }
        }
        return result
    }

    /// The visible status items that cover `frame`, or nil when the windows
    /// cannot be listed. CG-only, so an idle island can react before the AX
    /// menu measurement runs again.
    /// `physicalCamera` hides a whole window; `cutout` is what the island
    /// keeps over the bar at rest.
    static func coveringStatusItems(_ frame: CGRect, screen: CGRect, barHeight: CGFloat,
                                    primaryTop: CGFloat, ownWindow: Int, physicalCamera: CGRect? = nil,
                                    cutout: CGRect? = nil) -> [CGRect]? {
        guard let items = clickableStatusItems(screen: screen, barHeight: barHeight, primaryTop: primaryTop,
                                               ownWindow: ownWindow, physicalCamera: physicalCamera) else { return nil }
        return NotchMenuBarLayout.coveringStatusItems(frame, statusItems: items.map { $0.frame }, cutout: cutout)
    }

    /// The window number of the clickable status item under `point`, or nil.
    /// CG-only, like `coveringStatusItems`.
    static func statusItem(at point: CGPoint, screen: CGRect, barHeight: CGFloat,
                           primaryTop: CGFloat, ownWindow: Int, physicalCamera: CGRect? = nil) -> Int? {
        guard physicalCamera?.contains(point) != true else { return nil }
        return clickableStatusItems(screen: screen, barHeight: barHeight, primaryTop: primaryTop,
                             ownWindow: ownWindow, physicalCamera: physicalCamera)?.first { $0.frame.contains(point) }?.window
    }

    /// On-screen status windows that can take a click, in screen coordinates.
    /// The same filters serve both the footprint check and the click check.
    private static func clickableStatusItems(screen: CGRect, barHeight: CGFloat,
                                             primaryTop: CGFloat, ownWindow: Int, physicalCamera: CGRect?) -> [(window: Int, frame: CGRect)]? {
        guard let candidates = statusWindows(ownWindow: ownWindow, primaryTop: primaryTop, includeOverlay: false)
        else { return nil }
        return candidates.compactMap { item in
            guard NotchMenuBarLayout.isClickableStatusItem(
                width: item.frame.size.width, height: item.frame.size.height, alpha: item.alpha,
                screen: screen, barHeight: barHeight) else { return nil }
            return NotchMenuBarLayout.visibleStatusItem(item.frame, screen: screen, barHeight: barHeight,
                                                        physicalCamera: physicalCamera).map { (item.id, $0) }
        }
    }

    fileprivate static func matchesHost(_ bounds: CGRect, bar: CGRect) -> Bool {
        abs(bounds.minX - bar.minX) <= 1 && abs(bounds.maxX - bar.maxX) <= 1
            && abs(bounds.maxY - bar.maxY) <= 1 && bounds.minY <= bar.midY && bounds.height <= bar.height + 2
    }

    private static func statusWindows(ownWindow: Int, primaryTop: CGFloat, includeOverlay: Bool)
        -> [(id: Int, frame: CGRect, alpha: Double)]? {
        guard let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let level = Int(CGWindowLevelForKey(.statusWindow))
        return rows.compactMap { row in
            guard let id = row[kCGWindowNumber as String] as? Int, id != ownWindow,
                  let layer = row[kCGWindowLayer as String] as? Int,
                  layer == level || (includeOverlay && layer == level + 1),
                  let box = row[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = box["X"], let top = box["Y"], let w = box["Width"], let h = box["Height"] else { return nil }
            let rect = CGRect(x: x, y: primaryTop - top - h, width: w, height: h)
            return (id, rect, row[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }
}

/// Geometry-only reads, all sharing one deadline across every app, child and attribute.
struct NotchMenuBarAXReader {
    typealias CopyAttribute = (AXUIElement, CFString, UnsafeMutablePointer<CFTypeRef?>) -> AXError

    let primaryTop: CGFloat
    let deadline: TimeInterval
    private let copyAttribute: CopyAttribute

    init(primaryTop: CGFloat, deadline: TimeInterval = ProcessInfo.processInfo.systemUptime + 0.30,
         copyAttribute: @escaping CopyAttribute = AXUIElementCopyAttributeValue) {
        self.primaryTop = primaryTop
        self.deadline = deadline
        self.copyAttribute = copyAttribute
    }
    var timeRemaining: TimeInterval { deadline - ProcessInfo.processInfo.systemUptime }

    private func read(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
        let remaining = timeRemaining
        guard remaining > 0.001 else { return (.cannotComplete, nil) }
        AXUIElementSetMessagingTimeout(element, Float(min(0.05, remaining)))
        var result: CFTypeRef?
        let status = copyAttribute(element, attribute as CFString, &result)
        return timeRemaining > 0 ? (status, result) : (.cannotComplete, nil)
    }

    func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        let (status, value) = read(element, attribute)
        return status == .success ? value : nil
    }

    func extras(_ app: AXUIElement) -> [AXUIElement]? {
        let (status, value) = read(app, kAXExtrasMenuBarAttribute)
        if status == .attributeUnsupported || status == .noValue { return [] }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return children(unsafeBitCast(value, to: AXUIElement.self))
    }

    func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = value(parent, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    func children(_ parent: AXUIElement, attribute: String = kAXChildrenAttribute) -> [AXUIElement]? {
        guard let raw = value(parent, attribute), CFGetTypeID(raw) == CFArrayGetTypeID() else { return nil }
        return raw as? [AXUIElement]
    }

    func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &p),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &s),
              p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite, s.width > 0, s.height > 0
        else { return nil }
        return CGRect(x: p.x, y: primaryTop - p.y - s.height, width: s.width, height: s.height)
    }
}

/// Which running apps own status items, and where those items are now.
/// Finding the owners asks every running app over AX and takes seconds when
/// some answer slowly, so that search runs on its own queue now and then;
/// each measurement asks only the owners already found. Until the first
/// search finishes there are no frames, and the measurement fails closed.
final class NotchStatusItemOwners: @unchecked Sendable {
    static let shared = NotchStatusItemOwners()

    /// Rare enough to keep the full search cheap, frequent enough that an
    /// item added by an app that was already running is found soon.
    private static let refreshInterval: TimeInterval = 15
    /// Apps that come and go in bursts do not restart the search every tick.
    private static let minimumSearchInterval: TimeInterval = 3
    private static let messagingTimeout: Float = 0.05

    private static let windowHostBundleID = "com.apple.MenuBarAgent"
    private let lock = NSLock()
    private var discovery: Discovery?
    private var searchedRunning: Set<pid_t> = []
    private var searchedAt = Date.distantPast
    private var searching = false
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.notch.status-item-owners", qos: .utility)

    /// Status item frames in the same flipped coordinates as the menus, or
    /// nil while the owners are unknown or a read runs out of time.
    fileprivate func frames(reader: NotchMenuBarAXReader, modernBar: CGRect?) -> [CGRect]? {
        guard let discovery = currentOwners() else { return nil }
        var hostWindows: [AXUIElement] = []
        for pid in discovery.hosts {
            let app = AXUIElementCreateApplication(pid)
            guard let windows = reader.children(app, attribute: kAXWindowsAttribute), windows.count <= 32 else { return nil }
            hostWindows += windows
        }
        return discovery.frames(windows: hostWindows, modernBar: modernBar,
            extras: { reader.extras(AXUIElementCreateApplication($0)) },
            children: { reader.children($0) }, frame: reader.frame,
            role: { reader.value($0, kAXRoleAttribute) as? String })
    }

    struct Discovery {
        private(set) var owners: [pid_t] = []
        private(set) var hosts: Set<pid_t> = []
        private var hasUnresolvedApps = false

        mutating func record(pid: pid_t, isHost: Bool, result: AXError, hasBar: Bool, previous: Set<pid_t>) {
            // A host exposes slots through windows even without an extras bar.
            if isHost {
                hosts.insert(pid)
            } else {
                switch result {
                case .noValue, .attributeUnsupported: return
                case .success where hasBar: break
                default:
                    // An inconclusive read cannot retire a known owner.
                    guard previous.contains(pid) else {
                        hasUnresolvedApps = true
                        return
                    }
                }
            }
            owners.append(pid)
        }

        func frames<Item>(windows: [Item], modernBar: CGRect?, extras: (pid_t) -> [Item]?,
                          children: (Item) -> [Item]?, frame: (Item) -> CGRect?, role: (Item) -> String?) -> [CGRect]? {
            var required = hasUnresolvedApps ? modernBar : nil
            var result = [CGRect]()
            for pid in owners {
                if let items = extras(pid) {
                    guard let rects = NotchMenuBarLayout.completeFrames(items, limit: 128, read: frame) else { return nil }
                    result.append(contentsOf: rects)
                } else {
                    guard let modernBar else { return nil }
                    required = modernBar
                }
            }

            // A missing owner needs a complete host window with a slot on
            // this display. Other windows contribute only actual menu items.
            var covered = required == nil
            for window in windows {
                let bounds = required.flatMap { _ in frame(window) }
                if let bounds, let required, !bounds.intersects(required) { continue }
                guard let items = children(window), items.count <= 128 else { return nil }
                if items.isEmpty { continue }
                if let bar = required {
                    guard let bounds else { return nil }
                    if NotchMenuBarSpace.matchesHost(bounds, bar: bar) {
                        guard let slots = NotchMenuBarLayout.completeFrames(items, limit: 128, read: frame)
                        else { return nil }
                        covered = covered || slots.contains { bar.contains(CGPoint(x: $0.midX, y: $0.midY)) }
                        result.append(contentsOf: slots)
                        continue
                    }
                }
                for item in items {
                    guard let kind = role(item) else { return nil }
                    guard kind == kAXMenuBarItemRole as String else { continue }
                    guard let rect = frame(item) else { return nil }
                    result.append(rect)
                }
            }
            return covered ? result : nil
        }
    }

    private func currentOwners() -> Discovery? {
        let running = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        return lock.withLock {
            let unchanged = running == searchedRunning
            let age = Date().timeIntervalSince(searchedAt)
            let lifetime = unchanged ? Self.refreshInterval : Self.minimumSearchInterval
            if !searching && age > lifetime {
                searching = true
                queue.async { [self] in search() }
            }
            // A periodic refresh can serve the last snapshot. A changed
            // process set must wait even during the search cooldown.
            return unchanged ? discovery : nil
        }
    }

    private func search() {
        let apps = NSWorkspace.shared.runningApplications
        let previous = lock.withLock { Set(discovery?.owners ?? []) }
        var found = Discovery()
        for app in apps where !app.isTerminated {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
            var bar: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, kAXExtrasMenuBarAttribute as CFString, &bar)
            found.record(pid: app.processIdentifier, isHost: app.bundleIdentifier == Self.windowHostBundleID,
                         result: result, hasBar: bar != nil, previous: previous)
        }
        lock.lock()
        discovery = found
        searchedRunning = Set(apps.map(\.processIdentifier))
        searchedAt = Date()
        searching = false
        lock.unlock()
    }
}
