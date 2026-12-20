// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitScreensRegressionTests {
    static func run(_ suite: TestSuite) {
        var memory = BrightnessSupport.BacklightMemory()
        let identity = "8:3:42"
        _ = memory.discover([4: identity])
        memory.record(0.8, for: 4, fingerprint: identity)
        _ = memory.discover([5: identity])
        suite.expect(memory.level(for: 4, fingerprint: identity) == nil &&
                     memory.level(for: 5, fingerprint: identity) == 0.8, "only a live connection can recall a level")
        _ = memory.discover([5: identity, 6: identity])
        memory.record(0, for: 5, fingerprint: identity)
        suite.expect(memory.level(for: 5, fingerprint: identity) == 0 &&
                     memory.level(for: 6, fingerprint: identity) == nil, "identical screens keep separate local levels")
        _ = memory.discover([5: identity])
        suite.expect(memory.level(for: 5, fingerprint: identity) == nil, "a split group cannot reuse its local level")

        func shortcuts(_ a: Any, _ b: Any) -> Bool {
            BrightnessSupport.functionKeysAdjustBrightness(symbolicHotKeys:
                ["53": ["enabled": a], "54": ["enabled": b], "55": ["enabled": false]])
        }
        suite.expect(shortcuts("false", NSNumber(value: 2)), "ignore strings and unrelated disabled shortcuts")
        suite.expect(!shortcuts(false, true) && !shortcuts(true, NSNumber(value: 0)),
                     "either disabled shortcut leaves both keys with the system")

        var layout = WindowEdgeSnapLayout()
        layout.setPartCount(3, for: .top)
        layout.setAction(.topHalf, for: .top, part: 1)
        let edited = layout
        layout.setAction(.fullScreen, for: .top, part: 0)
        layout.setAction(.maximize, for: .top, part: 3)
        layout.setAction(.leftHalf, for: .top, part: -1)
        suite.expect(layout == edited && layout.actions(for: .top) == [.leftThird, .topHalf, .rightThird],
                     "a rejected placement cannot damage an earlier split edit")
        layout.setAction(.bottomHalf, for: .topLeft, part: 0)
        layout.setAction(.topLeft, for: .topLeft, part: 0)
        suite.expect(WindowEdgeSnapLayout(storageValue: layout.storageValue) == edited,
                     "restoring a corner default preserves the neighbouring edge")

        recovery(suite)
    }

    private static func recovery(_ suite: TestSuite) {
        typealias D = DisplayRestorationTests
        typealias H = D.Hardware
        let saved = (D.UserDefaults.standard, D.DispatchQueue.main, H.lidRead, H.online, H.fingerprints)
        let io = (H.succeeds, H.transactions, H.configurations, H.registrations, H.callback,
                  H.released, H.destroyedPorts, H.onSubscribe)
        defer {
            (D.UserDefaults.standard, D.DispatchQueue.main, H.lidRead, H.online, H.fingerprints) = saved
            (H.succeeds, H.transactions, H.configurations, H.registrations, H.callback,
             H.released, H.destroyedPorts, H.onSubscribe) = io
        }
        let store = D.UserDefaults()
        D.UserDefaults.standard = store
        D.DispatchQueue.main = D.Queue()
        H.lidRead = { false }
        H.callback = nil
        H.onSubscribe = nil
        H.online = [2, 3]
        H.fingerprints = [2: "1:2:9", 3: "1:2:8"]
        H.configurations = []
        H.succeeds = false
        store.stored = [2, 3, 2]
        store.fingerprints = ["2": "1:2:9", "3": "1:2:8", "4": "old"]
        let service = D.BrightnessService()
        service.managedDisabledIDs = [2, 3]
        service.managedDisabledDisplays[2] = .init(id: 2)
        for id: UInt32 in [2, 3] {
            service.deferredRestoration.keep(id, externalFingerprint: id == 3 ? "1:2:8" : nil)
            service.deferredRestoration.record(id, result: .failed)
        }
        service.displayPowerIsSuspended = true
        service.restoreDeferredDisplays(retryFailures: true)
        suite.expect(H.configurations.isEmpty, "sleep preserves the pending lid transition")
        service.displayPowerIsSuspended = false
        service.restoreDeferredDisplays()
        H.succeeds = true
        service.restoreDeferredDisplays()
        suite.expect(H.configurations.count == 2 && service.refreshes == 0 && store.stored == [2, 3, 2],
                     "a failed open is not retried by a second open sample")
        service.restoreDeferredDisplays(retryFailures: true)
        suite.expect(service.refreshes == 2 && service.managedDisabledIDs == [3] &&
                     service.managedDisabledDisplays.isEmpty && store.stored == [3] &&
                     store.fingerprints == ["3": "1:2:8", "4": "old"],
                     "retry retires duplicate managed IDs and leaves the external owner alone")
        D.BrightnessService.forgetDisplaySwitchedOff(3)
        suite.expect(store.stored.isEmpty && store.fingerprints.isEmpty, "last removal also clears orphaned identities")
    }
}
