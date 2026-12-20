// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Exercise overlapping output changes and level reads.

import CoreAudio
import Foundation

enum OrbitLevelsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Routing = MixerUniversalRoutingContract
        var builds = MixerEngineBuilds()
        let pinned = Routing.row("pinned", selectedUID: "airpods")
        var moving = Routing.row("moving")
        moving.defaultChange = .init(previousUID: "airpods", targetUID: "dock",
                                     supersededUIDs: ["usb"], deadline: 4)
        moving.volume = 1.5
        moving.pendingVolume = .init(safeVolume: 0.5, keepingUnityTap: false)
        let next = Routing.MixerApp.switchingDefault([moving], from: "dock", to: "desk",
                                                     keepingSelections: true, engines: [:], builds: &builds)[0]
        suite.expect(next.volume == 0.5 && next.pendingVolume == nil && next.defaultChange?.deadline == nil
                     && next.defaultChange?.previousUID == "airpods"
                     && next.defaultChange?.supersededUIDs == ["usb", "dock"],
                     "a second switch keeps the safe gain and all intermediate destinations but starts a new grace period")
        let path = MixerEngineRecovery.Configuration(objects: [100], outputDeviceUID: "airpods")
        let kept = builds.begin(pinned.id, configuration: path, volume: 1)
        let lost = builds.begin("gone", configuration: path, volume: 1)
        let rows = Routing.MixerApp.switchingDefault([pinned, next], from: "desk", to: "airpods",
                                                    keepingSelections: false, engines: [:], builds: &builds)
        suite.expect(rows[0] == pinned && rows[1].defaultChange == nil && rows[1].volume == 0.5
                     && kept?.gainBox.value == 1 && lost?.gainBox.value == 0 && builds.pending.count == 1,
                     "returning to the live output cancels the transition and silences only stale builds")

        let recovery = MixerTapConfigurationTests.Recovery()
        let live = MixerTapConfigurationTests.Recovery.Engine(requiresRebuild: false)
        recovery.engines["app"] = live
        recovery.apps = [.init(id: "app", audioObjects: [100], effectiveOutputDeviceUID: "airpods", needsEngine: true)]
        suite.expect(!recovery.retryInvalidatedEngine(for: "app"), "an ordinary reconcile leaves the retry available")
        for uid in ["airpods", "airpods", "desk"] {
            recovery.apps = [.init(id: "app", audioObjects: [100], effectiveOutputDeviceUID: uid, needsEngine: true)]
            suite.expect(recovery.retryInvalidatedEngine(for: "app", invalidBuild: true), "invalid build handled")
        }
        suite.expect(live.stops == 0 && recovery.scheduledDelays == [0.5, 0.5]
                     && recovery.configurationRepairs["app"] != nil,
                     "exhausting one route preserves the old tap and allows the next route its own retry")

        if #available(macOS 14.4, *) { coalescing(suite) }
    }

    @available(macOS 14.4, *)
    private static func coalescing(_ suite: TestSuite) {
        typealias Watch = MixerLevelCompensationContract
        typealias HAL = Watch.HAL
        let saved = (HAL.processes, HAL.processOutputs, HAL.registrations, HAL.removalStatus, HAL.removalAttempts)
        defer {
            (HAL.processes, HAL.processOutputs, HAL.registrations, HAL.removalStatus, HAL.removalAttempts) = saved
        }
        HAL.registrations = []
        HAL.removalStatus = noErr
        HAL.processes = [0, 42, 99, 42]
        HAL.processOutputs = [42: [77]]
        var reads = 0
        let watch = Watch.LevelCompensationWatch.started(everyProcessExcept: [99]) { _ in reads += 1 }
        defer {
            watch.stop()
            Watch.TapGainEngine.teardownQueue.run()
        }
        watch.queue.run()
        suite.expect(watch.listenedObjects == [42], "zero, excluded and duplicate objects do not create extra listeners")
        reads = 0
        watch.lastReadAt = .greatestFiniteMagnitude
        watch.refresh(immediately: false)
        watch.refresh(immediately: true)
        watch.refresh(immediately: false)
        watch.queue.run()
        suite.expect(reads == 1, "one urgent event upgrades a pending backstop read exactly once")
        watch.lastReadAt = .greatestFiniteMagnitude
        watch.refresh(immediately: false)
        watch.queue.run()
        suite.expect(reads == 1, "the next batch does not inherit urgency")
    }
}
