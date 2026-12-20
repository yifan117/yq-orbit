// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.
// Modified by YQ Software Solutions, 20 December 2026. Control and telemetry discovery.

import Foundation

enum FanControlHardwareError: Error {
    case noFans
    case unsupported
    case alreadyControlled
    case operationFailed
    case unsafeControlState
}

/// The only SMC write policy used by Fan Control. It discovers the keys the
/// hardware actually exposes, accepts only sane reported bounds, and writes
/// only a validated cooling level or automatic mode. There is no arbitrary key
/// or RPM entry point.
final class FanControlHardware {
    private struct TelemetryFan {
        let index: Int
        let actual: SMCClient.Key
    }

    private struct Fan {
        let index: Int
        let actual: SMCClient.Key
        let minimum: SMCClient.Key
        let maximum: SMCClient.Key
        let target: SMCClient.Key
        let mode: SMCClient.Key
        let minimumRPM: Double
        let maximumRPM: Double
    }

    private struct TemperatureKeys {
        let cpu: [SMCClient.Key]
        let gpu: [SMCClient.Key]
    }

    private let client: SMCClient
    private var controlledFans: [Fan]?
    private var telemetryFans: [TelemetryFan]?
    private var cachedForceTestKey: SMCClient.Key?
    private var didDiscoverForceTestKey = false
    private var activeTargets: [Setting] = []
    private var temperatureKeys: TemperatureKeys?
    private let temperaturePlatform = TemperatureSensorSelector.currentPlatform()

    init?() {
        guard let client = SMCClient() else { return nil }
        self.client = client
    }

    func readOnlySnapshot() throws -> FanControlSnapshot {
        let result = try snapshot(isCooling: false, endsAt: nil, stopReason: nil)
        if let forceTest = forceTestKey(), try byteValue(forceTest) != 0 {
            throw FanControlHardwareError.alreadyControlled
        }
        return result
    }

    func telemetrySnapshot() throws -> FanControlSnapshot {
        let fans = try discoverTelemetryFans()
        guard let speeds = FanControlPolicy.telemetryReadings(
            expectedCount: fans.count,
            readings: fans.map { client.readValue($0.actual) }
        ) else {
            throw FanControlHardwareError.operationFailed
        }
        var snapshot = FanControlSnapshot.empty
        snapshot.fans = speeds.enumerated().map { position, speed in
            FanControlFanReading(index: fans[position].index, actualRPM: speed, minimumRPM: 0,
                                 maximumRPM: 0, targetRPM: 0, isManuallyControlled: false)
        }
        return snapshot
    }

    // Bind each validated speed to its fan before attempting any write.
    private struct Setting {
        let fan: Fan
        let rpm: Double
    }

    private func settings(for fans: [Fan], level: Int) throws -> [Setting] {
        try fans.map { fan in
            guard let speed = FanControlPolicy.coolingTargetRPM(
                minimum: fan.minimumRPM, maximum: fan.maximumRPM, level: level
            ) else { throw FanControlHardwareError.operationFailed }
            return Setting(fan: fan, rpm: speed)
        }
    }

    func startCooling(level: Int) throws -> [FanControlFanReading] {
        let fans = try discoverControlledFans()
        try requireAutomatic(fans)
        let plan = try settings(for: fans, level: level)
        // Rollback begins only once ownership and every target have passed
        // preflight. Earlier errors must never release another controller.
        do {
            if !acquireDirectly(plan) {
                try spinUp(fans)
                try applyTargets(plan)
            }
            try confirm(plan)
            return try readings(for: fans)
        } catch {
            _ = restoreAutomatic()
            throw error
        }
    }

    private func acquireDirectly(_ plan: [Setting]) -> Bool {
        // Try every pair even when an earlier write failed.
        let writes = plan.map { writeManualPair(for: $0.fan, target: $0.rpm) }
        guard !writes.contains(false) else { return false }
        Thread.sleep(forTimeInterval: 0.25)
        return plan.allSatisfy { (try? byteValue($0.fan.mode)) == 1 }
    }

    private func spinUp(_ fans: [Fan]) throws {
        if let key = forceTestKey(), !setByte(1, for: key, attempts: 20) {
            throw FanControlHardwareError.operationFailed
        }
        // Stopped fans may need the protective maximum while firmware
        // still owns them. All must enter manual mode before retargeting.
        for fan in fans {
            guard retry(10, operation: {
                try client.writeValue(fan.maximumRPM, to: fan.target)
                return true
            }) else { throw FanControlHardwareError.operationFailed }
        }
        Thread.sleep(forTimeInterval: 3)
        for fan in fans {
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            guard setMode(1, for: fan, untilUptime: deadline) else {
                throw FanControlHardwareError.operationFailed
            }
        }
    }

    private func applyTargets(_ plan: [Setting]) throws {
        for setting in plan {
            let fan = setting.fan
            guard retry(10, operation: {
                _ = writeManualPair(for: fan, target: setting.rpm)
                return matchesTarget(setting) && (try? byteValue(fan.mode)) == 1
            }) else { throw FanControlHardwareError.operationFailed }
        }
    }

    private func confirm(_ plan: [Setting]) throws {
        guard retry(10, operation: { verified(plan) }) else {
            throw FanControlHardwareError.operationFailed
        }
        activeTargets = plan
    }

    /// A failed watchdog write can be retried only with a verified fallback.
    func holdCooling(level: Int) throws {
        guard let fans = try? discoverControlledFans() else {
            throw FanControlHardwareError.unsafeControlState
        }
        do {
            let plan = try settings(for: fans, level: level)
            try applyTargets(plan)
            try confirm(plan)
        } catch {
            if !coolingIsIntact() { throw FanControlHardwareError.unsafeControlState }
            throw FanControlHardwareError.operationFailed
        }
    }

    /// A user's change to an active session. Unlike the watchdog's hold, any
    /// failure here returns the fans to the system at once.
    func updateCooling(level: Int) throws -> [FanControlFanReading] {
        let fans = try discoverControlledFans()
        guard FanControlPolicy.validCoolingLevel(level) else {
            throw FanControlHardwareError.operationFailed
        }
        // Past preflight, both a verified write and a complete sample are
        // required to keep manual control.
        guard (try? holdCooling(level: level)) != nil,
              let sample = try? readings(for: fans) else {
            _ = restoreAutomatic()
            throw FanControlHardwareError.operationFailed
        }
        return sample
    }

    func validateAutomaticControl() throws {
        try requireAutomatic(discoverControlledFans())
    }

    private func requireAutomatic(_ fans: [Fan]) throws {
        for fan in fans {
            guard try FanControlPolicy.isAutomaticMode(byteValue(fan.mode)) else {
                throw FanControlHardwareError.alreadyControlled
            }
        }
        if let key = forceTestKey(), try byteValue(key) != 0 {
            throw FanControlHardwareError.alreadyControlled
        }
    }

    /// Best effort across every discovered fan. Returning false keeps the
    /// helper's recovery marker in place so its watchdog continues retrying.
    func restoreAutomatic() -> Bool {
        guard let fans = try? discoverControlledFans() else { return false }
        for fan in fans {
            // Preserve the last safe target if firmware rejects the mode change.
            _ = setMode(0, for: fan, attempts: 20)
        }
        if let forceTest = forceTestKey() {
            _ = setByte(0, for: forceTest, attempts: 20)
        }
        let automatic = fans.allSatisfy { fan in
            (try? byteValue(fan.mode)).map(FanControlPolicy.isAutomaticMode) == true
        }
        let forceTestOff = forceTestKey().map { (try? byteValue($0)) == 0 } ?? true
        if automatic && forceTestOff { activeTargets.removeAll() }
        return automatic && forceTestOff
    }

    func snapshot(isCooling: Bool, endsAt: Date?,
                  stopReason: FanControlStopReason?,
                  coolingLevel: Int? = nil,
                  configuration: FanControlConfiguration? = nil) throws -> FanControlSnapshot {
        let fans = try discoverControlledFans()
        let fanReadings = try readings(for: fans)
        let temperatures = readTemperatures()
        return FanControlSnapshot(fans: fanReadings,
                                  isCooling: isCooling,
                                  endsAt: endsAt,
                                  stopReason: stopReason,
                                  coolingLevel: coolingLevel,
                                  configuration: configuration,
                                  temperatures: temperatures.readings,
                                  gpuPoweredDown: temperatures.gpuPoweredDown)
    }

    func coolingIsIntact() -> Bool {
        guard let fans = try? discoverControlledFans() else { return false }
        return fans.count == activeTargets.count && verified(activeTargets)
    }

    func readTemperatures() -> FanControlTemperatureSample {
        let keys = discoverTemperatureKeys()
        let cpuReadings = temperatureReadings(keys.cpu)
        let gpuReadings = keys.gpu.map { (key: $0.name, value: client.readValue($0)) }
        let readings = FanControlPolicy.aggregatedTemperatures(
            cpuReadings: cpuReadings,
            gpuReadings: gpuReadings.compactMap(\.value),
            platform: temperaturePlatform
        )
        let gpuPoweredDown = FanControlPolicy.gpuIsPoweredDown(
            modelIdentifier: TemperatureSensorSelector.modelIdentifier, readings: gpuReadings
        )
        return FanControlTemperatureSample(readings: readings, gpuPoweredDown: gpuPoweredDown)
    }

    // MARK: - Discovery

    private func fanCount() throws -> Int {
        // A zero count and an absent sensor both describe a fanless machine.
        let reported = client.key(named: "FNum").flatMap(client.readValue)
        guard let reported, reported != 0 else { throw FanControlHardwareError.noFans }
        guard let count = FanControlPolicy.fanCount(from: reported) else {
            throw FanControlHardwareError.unsupported
        }
        return count
    }

    // Both discovery paths require a tachometer. Keep independent caches:
    // an incomplete control set can still supply every actual speed.
    private func tachometer(_ index: Int) throws -> TelemetryFan {
        guard let key = client.key(named: "F\(index)Ac") else { throw FanControlHardwareError.unsupported }
        return TelemetryFan(index: index, actual: key)
    }

    private func discoverTelemetryFans() throws -> [TelemetryFan] {
        if let telemetryFans { return telemetryFans }
        let inventory = try (0..<fanCount()).map(tachometer)
        telemetryFans = inventory
        return inventory
    }

    private func discoverControlledFans() throws -> [Fan] {
        if let controlledFans { return controlledFans }
        let inventory = try (0..<fanCount()).map { try controls(for: tachometer($0)) }
        controlledFans = inventory
        return inventory
    }

    private func controls(for sensor: TelemetryFan) throws -> Fan {
        let prefix = "F\(sensor.index)"
        func required(_ suffix: String) throws -> SMCClient.Key {
            guard let key = client.key(named: prefix + suffix) else { throw FanControlHardwareError.unsupported }
            return key
        }
        let lower = try required("Mn")
        let upper = try required("Mx")
        let target = try required("Tg")
        var mode: SMCClient.Key?
        for suffix in ["md", "Md"] {
            guard let key = try? required(suffix), client.readBytes(key) != nil else { continue }
            mode = key
            break
        }
        guard let mode, mode.dataSize == 1,
              let low = client.readValue(lower), let high = client.readValue(upper),
              FanControlPolicy.validBounds(minimum: low, maximum: high),
              SMCValueCodec.encode(high, type: target.dataType, size: Int(target.dataSize)) != nil else {
            throw FanControlHardwareError.unsupported
        }
        return Fan(index: sensor.index, actual: sensor.actual, minimum: lower, maximum: upper,
                   target: target, mode: mode, minimumRPM: low, maximumRPM: high)
    }

    private func forceTestKey() -> SMCClient.Key? {
        if didDiscoverForceTestKey { return cachedForceTestKey }
        didDiscoverForceTestKey = true
        guard let key = client.key(named: "Ftst"), key.dataSize == 1 else { return nil }
        cachedForceTestKey = key
        return key
    }

    private func discoverTemperatureKeys() -> TemperatureKeys {
        if let temperatureKeys { return temperatureKeys }
        func cpuSensor(_ name: String) -> Bool {
            TemperatureSensorSelector.isCPUTemperatureKey(name, platform: temperaturePlatform)
        }
        var cpu: [SMCClient.Key] = []
        var gpu: [SMCClient.Key] = []
        for key in client.keys(where: { cpuSensor($0) || $0.hasPrefix("Tg") }) {
            if cpuSensor(key.name) { cpu.append(key) }
            if key.name.hasPrefix("Tg") { gpu.append(key) }
        }
        let inventory = TemperatureKeys(cpu: cpu, gpu: gpu)
        temperatureKeys = inventory
        return inventory
    }

    private func temperatureReadings(_ keys: [SMCClient.Key]) -> [(key: String, value: Double)] {
        keys.compactMap { key in
            guard let value = client.readValue(key),
                  value >= TemperatureSensorSelector.minimumChipTemperature,
                  FanControlPolicy.validTemperature(value) else { return nil }
            return (key.name, value)
        }
    }

    // MARK: - Reads and writes

    private func readings(for fans: [Fan]) throws -> [FanControlFanReading] {
        // Read all four registers before validating. Each sample uses the
        // current bounds independently of the cached write configuration.
        try fans.map { fan in
            func sample(_ key: SMCClient.Key) throws -> Double {
                guard let rpm = client.readValue(key) else { throw FanControlHardwareError.operationFailed }
                return rpm
            }
            let actual = try sample(fan.actual)
            let minimum = try sample(fan.minimum)
            let maximum = try sample(fan.maximum)
            let requested = try sample(fan.target)
            guard FanControlPolicy.validReading(actual), FanControlPolicy.validReading(requested),
                  FanControlPolicy.validBounds(minimum: minimum, maximum: maximum) else {
                throw FanControlHardwareError.operationFailed
            }
            let automatic = try FanControlPolicy.isAutomaticMode(byteValue(fan.mode))
            return FanControlFanReading(index: fan.index, actualRPM: max(0, actual), minimumRPM: minimum,
                                        maximumRPM: maximum, targetRPM: max(0, requested),
                                        isManuallyControlled: !automatic)
        }
    }

    private func matchesTarget(_ setting: Setting) -> Bool {
        guard let value = client.readValue(setting.fan.target) else { return false }
        return FanControlPolicy.targetRPMMatches(target: value, expected: setting.rpm)
    }

    private func verified(_ plan: [Setting]) -> Bool {
        plan.allSatisfy { (try? byteValue($0.fan.mode)) == 1 && matchesTarget($0) }
    }

    // Failed SMC calls and mismatched readbacks share a retry budget.
    private func retry(_ attempts: Int, operation: () throws -> Bool) -> Bool {
        for attempt in 0..<attempts {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
            if (try? operation()) == true { return true }
        }
        return false
    }

    private func byteValue(_ key: SMCClient.Key) throws -> UInt8 {
        guard let bytes = client.readBytes(key), bytes.count == 1 else {
            throw FanControlHardwareError.operationFailed
        }
        return bytes[0]
    }

    private func setMode(_ value: UInt8, for fan: Fan, attempts: Int) -> Bool {
        guard setByte(value, for: fan.mode, attempts: attempts) else { return false }
        return (try? byteValue(fan.mode)) == value
    }

    // Keep mode and target adjacent. Even if the first call fails the
    // target must be attempted, then checked independently by the caller.
    private func writeManualPair(for fan: Fan, target: Double) -> Bool {
        guard target.isFinite else { return false }
        // Mode is best effort. Only the target write decides whether the
        // caller can proceed to verification.
        try? client.writeBytes([1], to: fan.mode)
        return (try? client.writeValue(target, to: fan.target)) != nil
    }

    private func setMode(_ value: UInt8, for fan: Fan, untilUptime deadline: TimeInterval) -> Bool {
        repeat {
            if setMode(value, for: fan, attempts: 1) { return true }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 { return false }
            Thread.sleep(forTimeInterval: min(0.1, remaining))
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    private func setByte(_ value: UInt8, for key: SMCClient.Key, attempts: Int) -> Bool {
        retry(attempts) {
            try client.writeBytes([value], to: key)
            return try byteValue(key) == value
        }
    }

    /// Whether this Mac exposes a fan the app can actually drive. It asks the
    /// same discovery the control path uses, so "controllable" means the very
    /// keys a cooling write needs, not merely a reported fan count. Hardware
    /// does not change under a running process, so the answer is computed once.
    static let hasControllableFan: Bool = {
        guard let hardware = FanControlHardware() else { return false }
        return (try? hardware.discoverControlledFans())?.isEmpty == false
    }()
}
