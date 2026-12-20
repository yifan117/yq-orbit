// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitLightingRegressionTests {
    static func run(_ suite: TestSuite) {
        recovery(suite)
        dimming(suite)
        speakers(suite)
    }

    private static func recovery(_ suite: TestSuite) {
        typealias D = DisplayRestorationTests
        typealias H = D.Hardware
        let environment = (D.UserDefaults.standard, D.DispatchQueue.main, H.fingerprints, H.online)
        let transactions = (H.lidRead, H.succeeds, H.transactions, H.configurations)
        let observers = (H.callback, H.onSubscribe, H.registrations, H.destroyedPorts, H.released)
        defer {
            (D.UserDefaults.standard, D.DispatchQueue.main, H.fingerprints, H.online) = environment
            (H.lidRead, H.succeeds, H.transactions, H.configurations) = transactions
            (H.callback, H.onSubscribe, H.registrations, H.destroyedPorts, H.released) = observers
        }
        D.DispatchQueue.main = D.Queue()
        D.UserDefaults.standard = D.UserDefaults()
        H.lidRead = nil
        H.callback = nil
        H.onSubscribe = nil
        H.online = [2, 3]
        H.fingerprints = [2: "1:2:3", 3: "4:5:0"]
        H.succeeds = false
        H.configurations = []
        let store = D.UserDefaults.standard
        store.stored = [-1, 0, 2, Int(UInt32.max) + 1]
        store.fingerprints = ["2": "1:2:3"]
        let service = D.BrightnessService()
        service.restoreDisplaysLeftOff()
        suite.expect(H.configurations.map(\.id) == [2] && service.managedDisabledIDs == [2]
                     && service.deferredRestoration.ids == [2], "only the valid failed display is kept")
        service.knownDisplayFingerprints[9] = "stale"
        service.stateLock.withLock {
            service.recordDiscoveredTopology(online: [3], active: [3], mirrorSources: [:],
                                             fingerprints: [3: "4:5:0"])
        }
        suite.expect(service.knownDisplayFingerprints == [2: "1:2:3", 3: "4:5:0"],
                     "a failed enable survives a gap in discovery while stale identities expire")
        H.succeeds = true
        service.deferredRestoration.keep(3, externalFingerprint: "4:5:0")
        suite.expect(service.restoreDisplay(3) == .changedDisplay && H.configurations.count == 1,
                     "an anonymous saved identity cannot authorise an external enable")
        service.deferredRestoration.keep(3, externalFingerprint: "4:5:6")
        suite.expect(service.restoreDisplay(3) == .failed && H.configurations.count == 1,
                     "a missing live serial defers a known owner's enable without a transaction")
        service.restoreDisplaysLeftOff()
        suite.expect(H.configurations.map(\.id) == [2, 2] && service.managedDisabledIDs.isEmpty
                     && !store.stored.contains(2) && service.deferredRestoration.ids == [3],
                     "a successful retry clears only the recovered owner")
    }

    private static func dimming(_ suite: TestSuite) {
        typealias D = SoftwareDimmingRouteContract
        let store = D.UserDefaults.standard
        defer { D.UserDefaults.standard = store }
        D.UserDefaults.standard = D.UserDefaults.Store()
        let service = D.Service()
        let route = D.Route(ddcPathKey: "old", lastDDCValue: 50)
        service.routes[7] = D.Route(ddcPathKey: "new", lastDDCValue: 20)
        service.ddcSucceeds = false
        suite.expect(!service.writeExtendedBrightness(0.1, to: 7, route: route, service: NSObject())
                     && service.events == ["ddc:0"], "a refused hardware minimum blocks picture dimming")
        service.ddcSucceeds = true
        suite.expect(service.writeExtendedBrightness(0.125, to: 7, route: route, service: NSObject())
                     && service.events == ["ddc:0", "ddc:0", "picture:0.5"]
                     && service.routes[7]?.lastDDCValue == 20, "a late write cannot seed a replacement route")
    }

    private static func speakers(_ suite: TestSuite) {
        typealias D = DisplaySpeakerVolumeTests
        let saved = (D.Service.shared, D.DispatchQueue.main)
        defer { (D.Service.shared, D.DispatchQueue.main) = saved }
        let service = D.Service()
        D.Service.shared = service
        D.DispatchQueue.main = D.Queue()
        service.readSelectedAudioOutput()
        service.audioOutputQueue.runOne()
        service.actualDevice = 32
        service.readSelectedAudioOutput()
        D.DispatchQueue.main.runOne()
        suite.expect(service.selectedAudioOutput == nil, "an older device lookup cannot republish its UID")
        service.finish()
        suite.expect(service.selectedAudioOutput?.uid == "monitor-b", "the newest device owns the selection")

        let target = BrightnessSupport.SpeakerTarget(displayID: 7, path: "dock")
        let audio = BrightnessSupport.MonitorSpeakerOutput(target: target, volume: 0.4, muted: nil, canToggleMute: false)
        service.displays = [D.BrightnessDisplay(id: 7, name: "Monitor A", audio: audio)]
        service.audioRoutes[7] = D.AudioRoute(path: target.path, fingerprint: service.displayFingerprint,
                                             service: NSObject(), registryEntryID: 1, chipAddress: 55,
                                             hasNativeMute: false, unmutesLeavingZero: false)
        service.scannedAudio = true
        var replies: [String] = []
        func set(_ percent: Int) {
            service.requestSpeakers(.set(volume: Double(percent) / 100, muted: nil), target: target) {
                replies.append("\(percent):\($0)")
            }
        }
        service.requestSpeakers(.toggleMute, target: target) { replies.append("mute:\($0)") }
        set(50)
        set(60)
        set(70)
        suite.expect(replies == ["mute:false", "60:false"] && service.pendingAudio.count == 1,
                     "unsupported mute fails immediately and only the pending absolute level is replaced")
        service.finish()
        suite.expect(replies == ["mute:false", "60:false", "50:false", "70:true"]
                     && service.writes.map(\.value) == [70] && !service.audioWriteInFlight,
                     "a superseded transaction releases the queue for the latest intent")
        service.requestSpeakers(.set(volume: 0.75, muted: nil), target: target) { accepted in
            set(80)
            suite.expect(accepted && service.pendingAudio.count == 1 && service.workQueue.jobs.isEmpty,
                         "reentrant work stays queued until the previous completion returns")
        }
        service.workQueue.runOne()
        D.DispatchQueue.main.runOne()
        set(90)
        service.wantsMonitorVolume = false
        service.syncWithPreferences()
        service.syncWithPreferences()
        service.finish()
        suite.expect(replies.suffix(2) == ["90:false", "80:false"] && service.refreshes == 1
                     && service.audioOutputListener == nil && service.displays.first?.audio == nil
                     && service.writes.map(\.value) == [70, 75], "disabling cancels both writes and forces one scan")
    }
}
