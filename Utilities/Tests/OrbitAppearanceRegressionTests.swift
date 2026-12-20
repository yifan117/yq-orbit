// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Check appearance choices and preference notification delivery.

import Foundation

enum OrbitAppearanceRegressionTests {
    static func run(_ suite: TestSuite) {
        let labels = AppearanceStrings(label: "title", system: "auto", light: "day",
                                       dark: "night", liquidGlass: "glass")
        suite.expect(AppAppearance.allCases.map { $0.title(labels) } == ["auto", "day", "night"],
                     "Each picker row uses the supplied translation for its choice")
        for option in AppAppearance.allCases {
            suite.expect(option.id == option.rawValue && AppAppearance.sanitized(option.id) == option,
                         "The picker identifier round trips through stored preferences for \(option)")
        }
        for value in ["", "Light", "dark ", "night", " dark"] {
            suite.expect(AppAppearance.sanitized(value) == .system,
                         "Only exact stored names override system appearance, got \(value)")
        }

        let center = NotificationCenter()
        let name = UserDefaults.didChangeNotification
        let delivered = DispatchSemaphore(value: 0)
        let token = DefaultsChangeObserver.observe(center: center) {
            suite.expect(Thread.isMainThread, "Every notification reaches the main thread")
            delivered.signal()
        }
        center.post(name: Notification.Name("unrelated"), object: nil)
        suite.expect(delivered.wait(timeout: .now()) == .timedOut, "Ignore unrelated notifications")
        center.post(name: name, object: NSObject())
        suite.expect(delivered.wait(timeout: .now()) == .success, "Forward changes from any sender inline")

        // Hold the main thread until both posts return. Removing the observer
        // stops new posts but must not cancel either accepted delivery.
        let posted = DispatchSemaphore(value: 0)
        Thread {
            center.post(name: name, object: nil)
            center.post(name: name, object: nil)
            posted.signal()
        }.start()
        suite.expect(posted.wait(timeout: .now() + 5) == .success, "Posting never waits for main")
        suite.expect(delivered.wait(timeout: .now()) == .timedOut, "Worker posts wait for a main turn")
        center.removeObserver(token)
        center.post(name: name, object: nil)
        suite.expect(delivered.wait(timeout: .now()) == .timedOut, "Removing the token stops inline delivery")
        for _ in 0..<2 {
            suite.expect(RealMainThread.spin(until: delivered, timeout: 5), "Deliver each queued change")
        }
        suite.expect(delivered.wait(timeout: .now()) == .timedOut, "No extra deliveries")
    }
}
