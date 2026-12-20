// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Exercise mixer handoffs and listener ownership.

import CoreAudio
import Foundation

enum OrbitOutputsRegressionTests {
    static func run(_ suite: TestSuite) {
        routeDuringSwitch(suite)
        pendingControls(suite)
        if #available(macOS 14.4, *) {
            earlyStop(suite)
            partialRegistration(suite)
        }
    }

    private static func routeDuringSwitch(_ suite: TestSuite) {
        let mixer = MixerUniversalRoutingContract.Mixer()
        var original = MixerUniversalRoutingContract.row(persistenceID: nil, selectedUID: "airpods")
        original.defaultChange = .init(previousUID: "airpods", targetUID: "speakers")
        original.volume = 1.5
        original.pendingVolume = .init(safeVolume: 0.4, keepingUnityTap: false)
        mixer.apps = [original]
        let stale = mixer.refresh.begin()!
        let token = mixer.beginBuild(original.id)!
        mixer.setOutputDeviceUID(" airpods ", for: original)
        let row = mixer.apps[0]
        suite.expect(row.defaultChange == nil && row.pendingVolume == nil && row.volume == 0.4
                     && row.awaitingOutput && row.volumeControlID != nil,
                     "reselecting a pinned output during a default change revokes its unconfirmed boost")
        suite.expect(!mixer.refresh.finish(stale) && !mixer.builds.isCurrent(row.id, token: token)
                     && mixer.applied == [row] && !mixer.keepsUnityTap,
                     "manual re-selection rejects both stale work items before applying the new route")
        mixer.setOutputDeviceUID(nil, for: original)
        suite.expect(mixer.sessionRoutes == [row.id: "airpods"] && mixer.savedRoutes.isEmpty
                     && mixer.refreshCount == 1, "an obsolete control cannot undo a session-only selection")
    }

    private static func pendingControls(_ suite: TestSuite) {
        typealias Contract = MixerOutputAdjustmentContract
        typealias Hardware = Contract.Hardware
        let previousQueue = Contract.DispatchQueue.main
        let main = Contract.Queue()
        Contract.DispatchQueue.main = main
        Hardware.reset()
        defer {
            Contract.DispatchQueue.main = previousQueue
            Hardware.reset()
        }
        let mixer = Contract.Mixer()
        mixer.selectOutput(1, volume: 0.2, muted: false)
        var callbacks: [String] = []
        mixer.requestOutputAdjustment(volume: 0.5) { _ in callbacks.append("first") }
        mixer.requestOutputAdjustment(volume: 1.5) { _ in callbacks.append("level") }
        mixer.requestOutputAdjustment(muted: true) { _ in callbacks.append("mute") }
        suite.expect(mixer.systemOutputVolume == 1 && mixer.systemOutputMuted == true && callbacks == ["level"],
                     "a mute arriving behind a clamped slider retains the level and settles the displaced callback")
        // Both writes are accepted immediately, so each needs one HAL and one main job.
        func runNext(_ queue: Contract.Queue) {
            guard !queue.jobs.isEmpty else {
                suite.expect(false, "missing queued mixer operation")
                return
            }
            queue.runOne()
        }
        for _ in 0..<2 {
            runNext(mixer.halQueue)
            runNext(main)
        }
        suite.expect(Hardware.writes.compactMap(\.volume) == [0.5, 1] && Hardware.muted == true
                     && callbacks == ["level", "first", "mute"], "the merged adjustment drains once in order")

        var results: [Contract.Mixer.OutputKeyResult] = []
        mixer.requestOutputMuteToggle { results.append($0) }
        runNext(mixer.halQueue)
        runNext(main)
        runNext(mixer.halQueue)
        mixer.selectOutput(2, volume: 0.25, muted: true)
        Hardware.device = 2
        runNext(main)
        suite.expect(results == [.superseded] && mixer.systemOutputMuted == true && mixer.systemOutputVolume == 0.25
                     && mixer.listenerRefreshes == 1, "a key confirmed just before a switch cannot publish into the new output")
    }

    @available(macOS 14.4, *)
    private static func earlyStop(_ suite: TestSuite) {
        typealias Level = MixerLevelCompensationContract
        let previousStatus = Level.HAL.removalStatus
        let previousAttempts = Level.HAL.removalAttempts
        Level.HAL.removalStatus = noErr
        defer {
            Level.HAL.removalStatus = previousStatus
            Level.HAL.removalAttempts = previousAttempts
        }
        var stores = 0
        let watch = Level.LevelCompensationWatch.started(objects: [61, 62]) { _ in stores += 1 }
        let token = watch.client
        suite.expect(watch.listenedObjects == [61, 62] && watch.runningListeners.isEmpty
                     && AudioListenerClients.owner(of: token) === watch,
                     "gain-only observation subscribes to device changes without running listeners")
        watch.stop()
        Level.TapGainEngine.teardownQueue.run()
        watch.queue.run()
        suite.expect(stores == 0 && AudioListenerClients.owner(of: token) == nil
                     && Level.HAL.registrations.isEmpty && watch.firstRead.wait(timeout: .now()) == .success,
                     "stopping before the initial read releases its waiter and token without delivering gain")
    }

    @available(macOS 14.4, *)
    private static func partialRegistration(_ suite: TestSuite) {
        typealias Tap = MixerTapConfigurationTests
        Tap.HAL.reset()
        defer { Tap.HAL.reset() }
        guard let description = Tap.HAL.values[.init(object: Tap.tap, selector: kAudioTapPropertyFormat)]
                as? AudioStreamBasicDescription, let format = MixerTapFormat(description) else {
            suite.expect(false, "missing simulated tap format")
            return
        }
        Tap.HAL.failedAddition = .init(object: 61, selector: kAudioProcessPropertyDevices)
        let watch = Tap.MixerTapConfiguration(
            tap: Tap.tap, aggregate: Tap.aggregate, objects: [61, 62],
            source: .init(device: Tap.device, stream: Tap.stream, format: format),
            format: format, sampleRate: 48_000, outputChannels: [8], outputFormats: [Tap.outputStream: format]) {
                suite.expect(false, "failed registration should never schedule a rebuild")
            }
        suite.expect(!watch.start() && !watch.canRender && Tap.HAL.registrations.contains {
            $0.object == 62 && $0.address.mScope == kAudioObjectPropertyScopeOutput
        }, "one refused route listener disables rendering while the remaining registrations are tracked")
        let count = Tap.HAL.registrations.count
        Tap.TapGainEngine.teardownQueue.run()
        suite.expect(Tap.HAL.registrations.isEmpty && Tap.HAL.removalCount == count && Tap.HAL.readCount == 0,
                     "partial registration unwinds all installed listeners before any validation read")
    }
}
