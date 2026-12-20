// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitCoolingRegressionTests {
    private typealias Fan = FanControlResumeContract

    static func run(_ suite: TestSuite) {
        inventory(suite)
        watchdog(suite)
        let store = Fan.UserDefaults.standard
        let thermal = Fan.ProcessInfo.processInfo
        let registration = Fan.Service.appService
        let saved = (store.values, thermal.thermalState, registration.status, Fan.Environment.available)
        defer { (store.values, thermal.thermalState, registration.status, Fan.Environment.available) = saved }
        Fan.Environment.available = true
        registration.status = .enabled
        thermal.thermalState = .nominal
        store.values = [:]
        wake(suite)
        store.values = [:]
        ownership(suite)
        store.values = [:]
        dismissal(suite)
    }

    private static func inventory(_ suite: TestSuite) {
        typealias Hardware = FanControlHardwareContract
        let previous = Hardware.SMCClient.current
        defer { Hardware.SMCClient.current = previous }
        let state = Hardware.State()
        Hardware.SMCClient.current = state
        let hardware = Hardware.FanControlHardware()!
        func error() -> Hardware.FanControlHardwareError? {
            do { _ = try hardware.telemetrySnapshot(); return nil }
            catch { return error as? Hardware.FanControlHardwareError }
        }
        for value: Double? in [nil, 0, -0.0] {
            state.values["FNum"] = value
            suite.expect(error() == .noFans, "missing and zero inventories are fanless")
        }
        for value: Double in [-1, .nan, .infinity, 0.0001, 1.5, 9] {
            state.values["FNum"] = value
            suite.expect(error() == .unsupported, "invalid nonzero inventory must not be cached")
        }
        state.values["FNum"] = 1.9999
        state.readValue = { _, _, _ in nil }
        suite.expect(error() == .noFans, "unreadable inventory remains retryable")
        state.readValue = nil
        suite.expect((try? hardware.telemetrySnapshot().fans.count) == 2 && state.writes.isEmpty,
                     "discovery recovers on the same probe and accepts sensor rounding")
    }

    private static func watchdog(_ suite: TestSuite) {
        let now = Date(timeIntervalSince1970: 100)
        func reason(_ age: Double, _ verification: Int, _ temperature: Int,
                    end: Date? = nil, state: ProcessInfo.ThermalState = .critical) -> FanControlStopReason? {
            FanControlPolicy.restoreReason(now: now, endsAt: end, heartbeatAge: age,
                verificationFailures: verification, temperatureFailures: temperature, thermalState: state)
        }
        let late = Double(7).nextUp
        suite.expect(reason(late, 3, 3, end: now) == .timeLimit, "expiration wins on the deadline")
        suite.expect(reason(late, 3, 3, end: now.addingTimeInterval(1)) == .heartbeatLost,
                     "the first instant past seven seconds takes priority over failures")
        suite.expect(reason(7, 3, 3) == .hardwareChanged && reason(7, 2, 3) == .temperatureUnavailable,
                     "verification takes priority when both failure limits are reached")
        suite.expect(reason(7, 2, 2, state: .serious) == .thermalPressure && reason(7, 2, 2, state: .fair) == nil,
                     "at exactly seven seconds, thermal state can decide the outcome")
    }

    private static func wake(_ suite: TestSuite) {
        let manual = FanControlConfiguration.manual(level: 65)
        let store = Fan.UserDefaults.standard
        store.set(true, forKey: DefaultsKey.fanControlResume)
        store.set(FanControlConfiguration.encodeResume(manual), forKey: DefaultsKey.fanControlResumeConfiguration)
        let client = Fan.Service()
        client.workspaceIsSleeping = true
        client.requestInFlight = .restore
        client.workspaceDidWake()
        client.requestInFlight = nil
        client.workspaceDidWake()
        suite.expect(!client.workspaceIsSleeping && client.applied.isEmpty,
                     "a wake during restore consumes its duplicate")
        client.workspaceIsSleeping = true
        Fan.ProcessInfo.processInfo.thermalState = .serious
        client.workspaceDidWake()
        suite.expect(client.scheduledResumes == [2] && client.applied.isEmpty,
                     "a hot wake starts the retry schedule without applying")
        Fan.ProcessInfo.processInfo.thermalState = .nominal
        client.cancelResumeAttempt()
        client.resumeFailures = 2
        client.snapshot.isCooling = true
        client.isWorking = true
        client.retryResume()
        client.isWorking = false
        client.retryResume()
        suite.expect(client.scheduledResumes == [2] && client.resumeFailures == 2 && client.applied.isEmpty,
                     "busy deferral precedes the cooling check and spends no failure")
        client.snapshot.isCooling = false
        client.retryResume()
        suite.expect(client.applied == [manual], "an eligible retry resumes the saved level exactly once")
    }

    private static func ownership(_ suite: TestSuite) {
        let client = Fan.Service()
        let link = Fan.Invalidating()
        client.connection = link
        client.supportsOwnedRestore = false
        let generation = client.beginRequest(.read)
        client.connectionLost(Fan.Invalidating())
        suite.expect(client.requestInFlight == .read && client.connection === link, "stale link is ignored")
        client.connectionLost(link)
        suite.expect(!client.finishRequest(generation, response: .success(.empty)) && client.awaitingSystemControl
                     && client.isWorking && client.error == .helperUnavailable,
                     "legacy ownership survives between requests but a lost link invalidates late status")
        var idle = FanControlSnapshot.empty
        idle.stopReason = .timeLimit
        client.applyStatus(.failure(.controlFailed, snapshot: idle))
        suite.expect(client.awaitingSystemControl, "failed idle status cannot release recovery")
        client.applyStatus(.success(idle))
        suite.expect(!client.awaitingSystemControl && !client.isWorking && client.interruption == .stopped(nil)
                     && !Fan.UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded),
                     "a successful idle status confirms handoff without adopting a global stop")

        client.supportsOwnedRestore = true
        client.activeConfiguration = .manual(level: 50)
        var other = FanControlSnapshot.empty
        other.isCooling = true
        client.applyStatus(.failure(.alreadyControlled, snapshot: other))
        suite.expect(client.awaitingSystemControl && !client.hadActiveControl && client.activeConfiguration == nil
                     && client.snapshot.isCooling, "another active client displaces ownership before publication")
    }

    private static func dismissal(_ suite: TestSuite) {
        let store = Fan.UserDefaults.standard
        store.set("", forKey: DefaultsKey.fanControlInterruptedStop)
        let client = Fan.Service()
        client.dismissStop(nil)
        var idle = FanControlSnapshot.empty
        idle.stopReason = .heartbeatLost
        client.apply(.success(idle))
        client.apply(.success(.empty))
        suite.expect(client.interruption == .dismissed(.heartbeatLost),
                     "an unknown dismissal learns its reason and survives missing history")
        idle.stopReason = .thermalPressure
        client.apply(.failure(.controlFailed, snapshot: idle))
        suite.expect(client.interruption == .dismissed(.heartbeatLost), "failed status cannot rearm a dismissal")
        client.apply(.success(idle))
        suite.expect(client.interruption == nil && client.interruptedStop == FanControlInterruption.acknowledgedStop
                     && store.string(forKey: DefaultsKey.fanControlDismissedStop) == nil,
                     "a new stop rearms the notice but still requires a manual apply")
    }
}
