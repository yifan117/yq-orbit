// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitDimmingRegressionTests {
    static func run(_ suite: TestSuite) {
        checkConnectionChange(suite)
        checkTransaction(suite)
        checkSettleWindow(suite)
    }

    private static func checkConnectionChange(_ suite: TestSuite) {
        typealias Fixture = SoftwareDimmingRouteContract
        let saved = (Fixture.UserDefaults.standard, Fixture.DispatchQueue.main.jobs, Fixture.Service.log.lines)
        defer { (Fixture.UserDefaults.standard, Fixture.DispatchQueue.main.jobs, Fixture.Service.log.lines) = saved }
        Fixture.reset()
        let service = Fixture.Service()
        let key = DefaultsKey.brightnessExtendedDimmingPaths
        Fixture.UserDefaults.standard.set(["dock", "other"], forKey: key)
        service.routes[7] = Fixture.Route(ddcPathKey: nil)
        service.pendingLevels = [7: 0.1, 8: 0.2]
        service.ddcPendingSteps[7] = (UUID(), UUID(), -0.1)
        service.lastApplied = [7: 0.3, 8: 0.4]
        service.levelKnownAt[7] = Date()
        service.setExtendedDimmingPreferred(false, for: 7)
        suite.expect(service.pendingLevels[7] == 0.1 && service.ddcPendingSteps[7] != nil
                     && service.lastApplied[7] == 0.3 && service.levelKnownAt[7] != nil
                     && service.workQueue.jobs.isEmpty && service.refreshes == 0,
                     "a pathless route cannot invalidate the current scale or schedule a reset")

        service.routes[7]?.ddcPathKey = "dock"
        service.setExtendedDimmingPreferred(true, for: 7)
        suite.expect(service.refreshes == 1 && service.workQueue.jobs.isEmpty
                     && service.ddcPendingSteps.isEmpty && service.pendingLevels == [8: 0.2]
                     && service.lastApplied[7] == 0.3 && service.levelKnownAt[7] != nil
                     && Fixture.UserDefaults.standard.stringArray(forKey: key) == ["other", "dock"],
                     "enabling promotes only this path and drops its queued writes but retains the reading")

        service.workQueue.async { service.dimmedDisplays.insert(7) }
        service.softwareSucceeds = false
        service.setExtendedDimmingPreferred(false, for: 7)
        suite.expect(service.lastApplied == [8: 0.4] && service.levelKnownAt.isEmpty
                     && Fixture.UserDefaults.standard.stringArray(forKey: key) == ["other"]
                     && service.refreshes == 1 && service.softwareDims.isEmpty,
                     "disabling forgets this scale before the previous gamma write finishes")
        service.workQueue.drain()
        suite.expect(service.softwareDims.map(\.id) == [7] && service.softwareDims.first?.value == 1
                     && service.refreshes == 1, "the queue sees the late dim before releasing the rebuild")
        Fixture.DispatchQueue.main.drain()
        suite.expect(service.refreshes == 2, "a failed gamma reset still allows one main queue rebuild")
    }

    private static func checkTransaction(_ suite: TestSuite) {
        typealias Fixture = DisplayRestorationTests
        typealias Hardware = Fixture.Hardware
        typealias Bridge = Fixture.DisplayConfigurationBridge
        let saved = (Hardware.lidRead, Hardware.transactions, Hardware.callback, Bridge.configureEnabled)
        defer { (Hardware.lidRead, Hardware.transactions, Hardware.callback, Bridge.configureEnabled) = saved }
        var events: [String] = []
        Hardware.lidRead = { events.append("lid"); return false }
        Hardware.callback = { events.append("complete") }
        Bridge.configureEnabled = { _, _, _ in events.append("refuse"); return 1 }
        let veto = Fixture.BrightnessService.configureDisplay(1, enabled: true) {
            events.append("validate")
            return .changedDisplay
        }
        suite.expect(veto == .changedDisplay && events == ["lid", "validate"]
                     && Hardware.transactions == saved.1, "identity is checked after the lid and before beginning")
        events = []
        let refusal = Fixture.BrightnessService.configureDisplay(1, enabled: false)
        suite.expect(refusal == .failed && events == ["refuse"] && Hardware.transactions == saved.1 + 1,
                     "a refused disable skips the lid read and never completes the transaction")
    }

    private static func checkSettleWindow(_ suite: TestSuite) {
        typealias Fixture = DisplayRestorationTests
        typealias Hardware = Fixture.Hardware
        let saved = (Fixture.DispatchQueue.main, Hardware.online, Hardware.active, Hardware.fingerprints,
                     Hardware.mirrorSources, Hardware.lidRead)
        defer {
            (Fixture.DispatchQueue.main, Hardware.online, Hardware.active, Hardware.fingerprints,
             Hardware.mirrorSources, Hardware.lidRead) = saved
        }
        Fixture.DispatchQueue.main = Fixture.Queue()
        let service = Fixture.BrightnessService()
        service.running = true
        Hardware.lidRead = { true }
        Hardware.online = [1, 2]
        Hardware.active = Hardware.online
        Hardware.mirrorSources = [:]
        Hardware.fingerprints = [2: "2:2:2"]
        service.knownTopology = Hardware.online
        service.knownActiveTopology = Hardware.active
        _ = service.backlights.discover(Hardware.fingerprints)
        service.screensChanged()
        let first = service.rebuildDebounce
        for _ in 0..<100 { service.screensChanged() }
        suite.expect(Fixture.DispatchQueue.main.jobs.count == 1 && first === service.rebuildDebounce,
                     "a notification storm keeps the first deadline")
        Fixture.DispatchQueue.main.drain()
        suite.expect(service.refreshes == 0 && service.rebuildDebounce == nil, "a stable scan releases the window")
        service.screensChanged()
        Hardware.fingerprints[2] = "3:3:3"
        service.displayPowerIsSuspended = true
        Fixture.DispatchQueue.main.drain()
        suite.expect(service.refreshes == 0 && service.rebuildDebounce == nil, "sleep retires a pending window")
        service.displayPowerIsSuspended = false
        service.screensChanged()
        Fixture.DispatchQueue.main.drain()
        suite.expect(service.refreshes == 1, "a replacement on the same display number triggers discovery")
        Hardware.fingerprints[2] = "2:2:2"
        Hardware.mirrorSources = [2: 1]
        service.screensChanged()
        Fixture.DispatchQueue.main.drain()
        suite.expect(service.refreshes == 2, "a mirror-only change also invalidates the cached display state")
    }
}
