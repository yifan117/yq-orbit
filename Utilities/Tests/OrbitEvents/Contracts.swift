// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Observe window publications and shortcut service calls without an app.

import AppKit

// Shadow the AppKit window list in this executable. No NSApplication or real window is created.
struct NSWindow {
    static let didMoveNotification = Notification.Name("test.move")
    static let didResizeNotification = Notification.Name("test.resize")
    static let didMiniaturizeNotification = Notification.Name("test.minimise")
    static let didDeminiaturizeNotification = Notification.Name("test.restore")
    static let didChangeOcclusionStateNotification = Notification.Name("test.occlusion")

    let windowNumber: Int
    var frame = CGRect(x: 2, y: 3, width: 8, height: 9)
    var isVisible = true
    var isMiniaturized = false
    var alphaValue: CGFloat = 0.75
    var ignoresMouseEvents = false
    var level = AppKit.NSWindow.Level.floating
}

struct Application {
    var windows: [NSWindow] = []
    var orderedWindows: [NSWindow] = []
}
var NSApp = Application()

final class ScrollWheelTargetCache {
    struct OwnWindow {
        let id: CGWindowID
        let frame: CGRect
        let visible: Bool
        let alpha: Double
        let ignoresMouseEvents: Bool
        let level: Int
    }
    static var instance: ScrollWheelTargetCache!
    init(ownProcessID: Int32) { Self.instance = self }
    var enabled = false
    var updates = 0
    var records: [OwnWindow] = []
    var order: [CGWindowID] = []
    func setEnabled(_ enabled: Bool) { self.enabled = enabled }
    func update(ownWindows: [OwnWindow], orderedWindowIDs: [CGWindowID]) {
        precondition(enabled)
        updates += 1
        records = ownWindows
        order = orderedWindowIDs
    }
    func contains(_ point: CGPoint) -> Bool { point == CGPoint(x: 1, y: 2) }
    var clickThroughWindowIDs: Set<CGWindowID> { [42] }
}

private var calls: [String] = []
private func record(_ service: String) {
    calls.append(ShortcutCapture.isCapturing ? service : "restore \(service)")
}

struct AppSwitcher {
    static let shared = AppSwitcher()
    func setCapturingShortcut(_ flag: Bool) {
        precondition(flag == ShortcutCapture.isCapturing)
        record("switcher")
    }
}

struct HotkeyManager {
    static let shared = HotkeyManager()
    func setEnabled(_ flag: Bool) { precondition(!flag); record("hotkeys") }
}

struct Holder {
    let name: String
    func suspendShortcut() { record(name) }
}
enum ShelfService { static let shared = Holder(name: "shelf") }
enum ClipboardHistoryService { static let shared = Holder(name: "clipboard") }
enum SoundOutputSwitcher { static let shared = Holder(name: "sound") }
struct WindowLayoutService {
    static let shared = WindowLayoutService()
    func suspendShortcuts() { record("layout") }
}
enum QuickToolHotkey { static func unregisterAll() { record("tools") } }
enum GlobalShortcutRole { static var featuresToSilenceWhileRecording = [1] }
struct FeatureRuntime {
    static let shared = FeatureRuntime()
    func sync(_ features: [Int]) { record("features \(features)") }
}

@main
enum Contracts {
    static func main() {
        shortcutLifecycle()
        windowLifecycle()
        print("Orbit app input contracts passed")
    }

    static func shortcutLifecycle() {
        ShortcutCapture.end()
        precondition(calls.isEmpty)
        for round in 2...3 {
            calls = []
            ShortcutCapture.begin()
            ShortcutCapture.begin()
            let expected = ["switcher", "hotkeys", "shelf", "clipboard", "sound", "layout", "tools"]
            precondition(calls == expected && ShortcutCapture.isCapturing)
            GlobalShortcutRole.featuresToSilenceWhileRecording = [round]
            ShortcutCapture.end()
            ShortcutCapture.end()
            precondition(!ShortcutCapture.isCapturing)
            precondition(calls == expected + ["restore switcher", "restore features [\(round)]"])
        }
    }

    static func windowLifecycle() {
        let target = ScrollWheelTarget.shared
        let cache = ScrollWheelTargetCache.instance!
        let front = NSWindow(windowNumber: 9, ignoresMouseEvents: true)
        let hidden = NSWindow(windowNumber: 4, isVisible: false)
        let mini = NSWindow(windowNumber: 1, isMiniaturized: true)
        let invalid = NSWindow(windowNumber: -1)
        let overflow = NSWindow(windowNumber: Int.max)
        NSApp.windows = [invalid, front, hidden, overflow, mini]
        NSApp.orderedWindows = [front, overflow, mini, invalid]
        let names = [NSApplication.didUpdateNotification, NSWindow.didMoveNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didResizeNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification]
        target.setEnabled(true)
        precondition(cache.updates == 1 && cache.order == [9, 1])
        precondition(cache.records.map(\.id) == [1, 4, 9])
        precondition(cache.records.map(\.visible) == [false, false, true])
        let record = cache.records[2]
        precondition(record.ignoresMouseEvents && record.frame == front.frame
                     && record.alpha == 0.75 && record.level == front.level.rawValue)
        precondition(target.contains(CGPoint(x: 1, y: 2)) && !target.contains(.zero))
        precondition(target.clickThroughWindowIDs == [42])
        NSApp.windows = []
        target.setEnabled(true)
        precondition(cache.updates == 2 && cache.records.isEmpty)
        for name in names {
            let before = cache.updates
            NotificationCenter.default.post(name: name, object: nil)
            precondition(cache.updates == before + 1)
        }
        target.setEnabled(false)
        target.setEnabled(false)
        precondition(!cache.enabled)
        for name in names { NotificationCenter.default.post(name: name, object: nil) }
        let before = cache.updates
        target.setEnabled(true)
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: nil)
        precondition(cache.updates == before + 2)
        target.setEnabled(false)
    }
}
