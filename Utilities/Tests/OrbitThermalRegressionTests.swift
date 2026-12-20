// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitThermalRegressionTests {
    static func run(_ suite: TestSuite) {
        checkStatusAndReservation(suite)
        checkSupersededSwap(suite)
        checkRemoval(suite)
        checkCooling(suite)
    }

    private static func checkStatusAndReservation(_ suite: TestSuite) {
        typealias Fan = FanControlResumeContract
        let store = Fan.UserDefaults.standard
        let registration = Fan.Service.appService
        let saved = (store.values, Fan.Environment.available, registration.status)
        defer { (store.values, Fan.Environment.available, registration.status) = saved }
        let version = DefaultsKey.fanControlHelperVersion
        let recovery = DefaultsKey.fanControlRecoveryNeeded
        let pending = DefaultsKey.fanControlUnregisterPending
        store.values = [:]
        Fan.Environment.available = true
        registration.status = .enabled
        let client = Fan.Service()
        client.panelIsVisible = true
        client.connection = Fan.Invalidating()
        var idle = FanControlResponse.success(.empty)
        idle.supportsUnregisterPreparation = true
        client.statusResponse = idle
        client.proxy.holdNextStatus = true
        client.requestStatus(checkRegistration: true)
        client.requestStatus()
        suite.expect(client.proxy.statusReads == 1, "a pending poll excludes a second status request")
        _ = client.beginRequest(.apply)
        client.proxy.heldStatus?()
        client.proxy.heldStatus = nil
        suite.expect(client.requestInFlight == .apply && store.string(forKey: version) == nil,
                     "a superseded status cannot bootstrap a version or end the current Apply")
        client.requestInFlight = nil
        client.requestStatus(checkRegistration: true)
        suite.expect(store.string(forKey: version) == Fan.Service.helperVersion && client.proxy.preparationCount == 0,
                     "a current reply initializes an unversioned daemon without replacing it")

        store.set("previous", forKey: version)
        client.proxy.holdPreparation = true
        let channel = client.connection
        client.requestStatus(checkRegistration: true)
        suite.expect(client.proxy.preparationCount == 1 && client.isWorking,
                     "a visible panel asks the idle older daemon for a reservation")
        Fan.Environment.available = false
        client.proxy.heldPreparation?()
        client.proxy.heldPreparation = nil
        suite.expect(channel?.invalidated == true && client.connection == nil && !client.isWorking
                     && client.registrationAttemptedVersion == nil && store.string(forKey: version) == "previous",
                     "disabling before preference sync releases a late reservation without swapping")

        store.set(true, forKey: pending)
        store.set(true, forKey: recovery)
        client.checkingUnregister = true
        client.startTimerIfNeeded()
        let timer = client.timer
        client.finishUnregisterCheck(reserved: false, controlConfirmed: false)
        suite.expect(client.awaitingSystemControl && client.interruptedStop == "" && store.bool(forKey: recovery)
                     && !store.bool(forKey: pending) && timer?.invalidated == true && !client.observing,
                     "unconfirmed teardown ends polling but leaves recovery evidence for the next launch")
    }

    private static func checkSupersededSwap(_ suite: TestSuite) {
        typealias Fan = FanControlResumeContract
        let registration = Fan.Service.appService
        let saved = (registration.fails, registration.holdUnregister, registration.unregisterAttempts)
        defer { (registration.fails, registration.holdUnregister, registration.unregisterAttempts) = saved }
        registration.fails = true
        registration.holdUnregister = false
        let client = Fan.Service()
        let reservation = Fan.Invalidating()
        client.connection = reservation
        client.replaceReservedRegistration(using: reservation)
        suite.expect(client.connection == nil && client.requestInFlight == .replaceRegistration
                     && client.isWorking && !reservation.invalidated,
                     "only the queued completion can release a detached reservation")
        _ = client.beginRequest(.restore)
        let deadline = Date().addingTimeInterval(1)
        while !reservation.invalidated && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        suite.expect(reservation.invalidated && client.requestInFlight == .restore
                     && client.isWorking && client.error == nil,
                     "a stale unregister error releases its channel without disturbing a newer restore")
    }

    private static func checkRemoval(_ suite: TestSuite) {
        typealias Removal = SelfUninstallContract
        typealias Channel = Removal.NSXPCConnection
        let saved = (Removal.appService, Channel.restoreReply, Channel.restoreCalls)
        defer { (Removal.appService, Channel.restoreReply, Channel.restoreCalls) = saved }
        Removal.appService = Removal.SMAppService()
        Removal.appService.status = .enabled
        let rejected = Removal.FanControlIPC.encode(FanControlResponse.failure(.controlFailed))
        for reply: Data? in [nil, Data([0xff]), rejected] {
            Channel.restoreReply = reply
            Channel.restoreCalls = 0
            suite.expect(!Removal.FanControlRemoval.restoreAndUnregisterForRemoval()
                         && Channel.restoreCalls == 1 && Removal.appService.unregisterAttempts == 0,
                         "transport errors, malformed data and refused restores must keep the daemon registered")
        }
        Channel.restoreReply = Removal.FanControlIPC.encode(FanControlResponse.success(.empty))
        Removal.appService.unregisterFails = true
        suite.expect(!Removal.FanControlRemoval.restoreAndUnregisterForRemoval()
                     && Removal.appService.unregisterAttempts == 1,
                     "successful restoration alone cannot report a clean removal")
    }

    private static func checkCooling(_ suite: TestSuite) {
        typealias Fans = FanControlHardwareContract
        let clock = Fans.ProcessInfo.processInfo
        let saved = (Fans.SMCClient.current, Fans.Thread.waits, clock.systemUptime)
        defer { (Fans.SMCClient.current, Fans.Thread.waits, clock.systemUptime) = saved }
        let state = Fans.State()
        Fans.SMCClient.current = state
        guard let hardware = Fans.FanControlHardware(), (try? hardware.startCooling(level: 50)) != nil else {
            suite.expect(false, "synthetic fans must enter manual control")
            return
        }
        state.writes.removeAll()
        suite.expect((try? hardware.updateCooling(level: 51)) == nil && state.writes.isEmpty && hardware.coolingIsIntact(),
                     "an invalid step leaves the active session untouched")
        state.values["F1Mx"] = 0
        suite.expect((try? hardware.updateCooling(level: 75)) == nil && state.automatic && !hardware.coolingIsIntact(),
                     "invalid live bounds after a verified write release every fan")
    }
}
