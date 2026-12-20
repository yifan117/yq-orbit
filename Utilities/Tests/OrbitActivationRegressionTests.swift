// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026. Exercise discovery and activation boundaries.

import AppKit
import ApplicationServices

enum OrbitActivationRegressionTests {
    static func run(_ suite: TestSuite) {
        helperOwnership(suite)
        groupedSelection(suite)
        titleReplacement(suite)
    }

    private static func helperOwnership(_ suite: TestSuite) {
        typealias Reader = SwitcherFullscreenScopeTests.Enumerator
        func app(_ pid: pid_t, _ path: String, _ policy: NSApplication.ActivationPolicy) -> Reader.AppSnapshot {
            Reader.AppSnapshot(pid: pid, bundleIdentifier: "fixture.\(pid)", localizedName: "Editor",
                               activationPolicy: policy, isHidden: false, bundlePath: path, executablePath: nil)
        }
        let host = app(41, "/A.app", .regular)
        let helper = app(42, "/A.app/Contents/Renderer.app", .prohibited)
        let single = Reader.walkApps(runningApps: [helper, host], ownPID: 99, filterPID: 41)
        suite.expect(single.embeddedHostPIDs[42] == 41 && single.prohibitedHelperPIDs == [42]
                     && !single.accessibilityPIDs.contains(42),
                     "a prohibited renderer still maps to its host without receiving an AX request")
        let duplicate = Reader.walkApps(runningApps: [helper, host, helper], ownPID: 99, filterPID: 41)
        suite.expect(duplicate.prohibitedHelperPIDs.isEmpty && duplicate.accessibilityPIDs.contains(42),
                     "a recycled renderer PID cannot establish a unique prohibited process")
    }

    private static func groupedSelection(_ suite: TestSuite) {
        typealias Fixture = SwitcherFullscreenScopeTests
        let tracker = Fixture.Tracker.shared
        let saved = tracker.history
        defer { tracker.history = saved }
        tracker.history = [2, 3, 4, 1]
        let screens = [CGRect(x: 0, y: 0, width: 800, height: 600),
                       CGRect(x: 800, y: 0, width: 800, height: 600)]
        func row(_ id: CGWindowID, _ pid: pid_t, screen: Int = 0, minimized: Bool = false) -> SwitcherItem {
            .window(id: id, title: "Fixture", appName: "Editor", pid: pid, isOnScreen: !minimized,
                    isMinimized: minimized, isFullscreen: false, frame: screens[screen])
        }
        let items = [row(1, 10), row(2, 20, screen: 1), row(3, 10, minimized: true), row(4, 10)]
        let selected = Fixture.Enumerator.selectWindows(
            items, maximumCount: 1, windowlessApps: .off, groupByApp: true, minimizedPlacement: .end,
            treatHiddenAppsLikeMinimized: false, showFullscreenWindows: true, preservingGroupedWindows: true,
            currentSpaceOnly: false, windowsOnly: true, scopedToFrontmostPID: nil,
            displayScope: .init(bounds: screens, targetIndex: 0), frontToBack: .init(windows: [], apps: []),
            isOnHiddenSpace: { _ in false }, resolveSource: { $0.first })
        suite.expect(selected.sourceItems.compactMap(\.windowID) == [2, 3, 4, 1],
                     "the activation source keeps global recency even when its display is excluded")
        suite.expect(selected.items.compactMap(\.windowID) == [4, 1, 3],
                     "a capped representative expands on the requested display with minimized siblings last")
    }

    private static func titleReplacement(_ suite: TestSuite) {
        typealias Fixture = SwitcherWindowTitleTests
        let attempts = Fixture.createAttempts
        let reply = Fixture.createReply
        Fixture.createReply = { _ in .success }
        let watcher = Fixture.SwitcherWindowTitles()
        defer {
            watcher.stop()
            Fixture.deliver()
            Fixture.createAttempts = attempts
            Fixture.createReply = reply
        }
        var changes: [CGWindowID?] = []
        watcher.onChange = { _, id in changes.append(id) }
        let obsolete = Fixture.AXUIElement(24)
        watcher.update([24: obsolete])
        Fixture.DispatchQueue.worker.drain()
        watcher.stop()
        let current = Fixture.AXUIElement(24) { _ in .notificationAlreadyRegistered }
        watcher.update([24: current])
        Fixture.deliver()
        obsolete.notify?()
        current.notify?()
        suite.expect(changes == [nil, 24], "a queued attachment from the previous session cannot publish a title")
        watcher.update([:])
        current.notify?()
        suite.expect(changes == [nil, 24], "removal detaches the replacement even when AX reported a duplicate")
    }
}
