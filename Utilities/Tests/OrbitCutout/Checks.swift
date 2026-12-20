// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

let suite = TestSuite()
// Include Support struct NotchGlassFade:
enum NotchModule: String {
    // Include Support case controls, mixer,
}
enum NotchControlItem: String {
    // Include Support case volume, brightness, keyboardLight, music,
    // Include Support var isLevel:
}
enum NotchLayout {
    // Include Support static let shortcutWidth:
    // Include Support static let shortcutSpacing:
    // Include Support static let cardHeight:
    // Include Support static let musicContentWidth:
    // Include Support static let timerContentWidth:
    // Include Support static func railCapacity(
    // Include Support static func musicCardMinimumWidth(
    // Include Support static func naturalContentWidth(
}
enum NotchSupport {
    static func modules(in defaults: UserDefaults) -> [NotchModule] { [.notifications] }
    static func isEnabled(in defaults: UserDefaults) -> Bool { true }
}

final class UserDefaults {
    static let standard = UserDefaults()
    func bool(forKey key: String) -> Bool { false }
}
enum DefaultsKey {
    static let notchDismissNativeNotifications = "dismiss", notchNotificationsEnabled = "alerts"
}
enum AppFeature {
    case notchNotifications
    func isAvailable(in defaults: UserDefaults) -> Bool { true }
}
// Include NotificationSupport struct NotchNotificationContent:
// Include NotificationSupport struct NotchSystemNotification:
// Include NotificationSupport struct NotchNotificationInbox {
// Include NotificationSupport enum NotchNotificationSupport {

// No AppKit window or WindowServer connection is created.
final class Probe {
    final class Layer {
        var bounds = CGRect(x: 0, y: 0, width: 40, height: 40)
        var presented: Layer?
        func presentation() -> Layer? { presented }
    }
    final class Content {
        var layer: Layer? = Layer()
        func layoutSubtreeIfNeeded() { events.append("layout") }
    }
    struct Window {
        var contentView: Content? = Content()
        var isVisible = false
        var windowNumber = 12
        let frame = CGRect(x: 0, y: 0, width: 40, height: 40)
    }
    enum CATransaction {
        static func flush() { events.append("flush") }
    }
    static var events: [String] = []
    var window = Window()
    var grown = false
    var report: [String: CGFloat]? = ["Width": 40, "Height": 39.5]
    func attach(level: NSWindow.Level, screen: CGRect) {
        Self.events.append(grown ? "large" : "small")
        window.isVisible = true
    }
    func CGWindowListCopyWindowInfo(_ options: CGWindowListOption, _ id: CGWindowID) -> CFArray? {
        Self.events.append("query \(id)")
        return report.map { [[kCGWindowBounds as String: $0]] as CFArray }
    }
    // Include WindowHost func serverAnimatesFrames(
    // Include WindowHost private func serverSize()
    func sample() -> Bool {
        Self.events = []
        return serverAnimatesFrames(level: .normal, screen: .zero)
    }
}

let probe = Probe()
let view = Probe.Layer()
view.bounds.size.width = 40.5
probe.window.contentView?.layer?.presented = view
suite.expect(!probe.sample() && Probe.events == ["small", "layout", "flush", "large", "layout", "flush", "query 12"],
             "a hidden probe primes before resizing and both half-point differences are tolerated")
probe.report?["Height"] = 39.49
suite.expect(probe.sample() && Probe.events == ["small", "layout", "flush", "query 12"],
             "a committed visible probe samples one resize and detects server lag")
view.bounds.size.width = 40.51
suite.expect(!probe.sample() && Probe.events == ["large", "layout", "flush"],
             "a pending transaction cannot be mistaken for server animation")
view.bounds.size.width = 40
probe.report?["Width"] = nil
suite.expect(!probe.sample(), "incomplete server geometry cannot establish an animation")
probe.window.windowNumber = 0
suite.expect(!probe.sample() && Probe.events.count == 3, "an invalid window ID skips the server entirely")

OrbitCutoutRegressionTests.run(suite)
NotchNotificationReaderTests.run(suite)
suite.finish()
