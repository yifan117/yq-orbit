// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

enum OrbitExternalRegressionTests {
    static func run(_ suite: TestSuite) {
        checkObserverLifetime(suite)
        checkBatch(suite)
    }

    private static func checkObserverLifetime(_ suite: TestSuite) {
        typealias Fixture = DisplayRestorationTests
        typealias Hardware = Fixture.Hardware
        let queue = Fixture.DispatchQueue.main
        let previous = (Hardware.callback, Hardware.onSubscribe, registrations: Hardware.registrations,
                        destroyed: Hardware.destroyedPorts, Hardware.released)
        defer {
            Fixture.DispatchQueue.main = queue
            (Hardware.callback, Hardware.onSubscribe, Hardware.registrations,
             Hardware.destroyedPorts, Hardware.released) = previous
        }
        Fixture.DispatchQueue.main = Fixture.Queue()
        Hardware.onSubscribe = nil
        Hardware.released = []
        let service = Fixture.BrightnessService()
        service.deferredRestoration.keep(2)
        service.deferredRestoration.record(2, result: .failed)
        service.deferredRestoration.record(1, result: .closedLid)
        service.syncLidObserver()
        service.deferredRestoration.record(1, result: .success)
        service.syncLidObserver()
        suite.expect(service.wakeObserversInstalled && Hardware.registrations == previous.registrations + 1
                     && Hardware.released == [2] && Fixture.DispatchQueue.main.jobs.count == 1,
                     "a failed recovery shares the lid observer even after another display recovers")
        Hardware.callback?()
        suite.expect(Fixture.DispatchQueue.main.jobs.count == 2,
                     "the initial recheck and the lid event both wait for main queue service")
        service.running = true
        service.deferredRestoration.record(2, result: .changedDisplay)
        service.syncLidObserver()
        suite.expect(service.wakeObserversInstalled && service.lidNotificationPort == nil
                     && service.lidNotification == 0 && Hardware.callback == nil,
                     "retiring the last recovery keeps only the running service's wake observations")
        service.running = false
        service.syncLidObserver()
        suite.expect(!service.wakeObserversInstalled && Hardware.destroyedPorts == previous.destroyed + 1
                     && Hardware.released == [2, 4], "stopping after recovery releases each resource once")
    }

    private static func checkBatch(_ suite: TestSuite) {
        typealias Fixture = DisplayRestorationTests
        typealias Hardware = Fixture.Hardware
        let topology = (Hardware.online, Hardware.active, Hardware.virtual, Hardware.fingerprints)
        let transaction = (Hardware.transactions, Hardware.configurations, Hardware.callback, Hardware.succeeds)
        defer {
            (Hardware.online, Hardware.active, Hardware.virtual, Hardware.fingerprints) = topology
            (Hardware.transactions, Hardware.configurations, Hardware.callback, Hardware.succeeds) = transaction
        }
        let service = Fixture.BrightnessService()
        service.running = true
        Hardware.online = [1, 2, 3, 4, 5]
        Hardware.active = Hardware.online
        Hardware.virtual = []
        Hardware.configurations = []
        Hardware.succeeds = true
        Hardware.fingerprints = [:]
        service.knownActiveTopology = Hardware.active
        for id: UInt32 in [5, 4, 3, 2] {
            let key = "9:8:\(id)"
            Hardware.fingerprints[id] = key
            service.managedDisabledDisplays[id] = Fixture.BrightnessDisplay(id: id, restorationFingerprint: key)
            service.pendingLevels[id] = 0.5
        }
        service.pendingDisplayIDs = [3]
        service.deferredRestoration.record(4, result: .closedLid)
        Hardware.callback = { Hardware.succeeds = Hardware.configurations.count == 1 }
        suite.expect(service.reapplyManagedDisplayDisables() && Hardware.configurations.map(\.id) == [2, 5]
                     && Hardware.configurations.allSatisfy { !$0.enabled },
                     "a successful disable does not skip later eligible monitors or consume pending requests")
        suite.expect(service.knownActiveTopology == [1, 3, 4, 5] && Set(service.pendingLevels.keys) == [3, 4, 5],
                     "only a completed disable removes its display and queued brightness level")
        Hardware.callback = nil
        Hardware.configurations = []
        Hardware.fingerprints[2] = "9:8:22"
        suite.expect(!service.reapplyManagedDisplayDisables() && Hardware.configurations.map(\.id) == [5]
                     && service.pendingLevels[5] == 0.5,
                     "a replaced monitor is skipped and an unsuccessful retry leaves the level intact")
    }
}
