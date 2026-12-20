// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: separate battery property decoding from sensor reads and health probing.

import Foundation
import IOKit
import IOKit.ps

/// One power reading. Every field is optional: a Mac mini has no battery, a
/// desktop may expose no SMC power key, so the UI shows only what is real.
struct PowerReading {
    var systemWatts: Double?       // total the Mac is consuming (SMC PSTR)
    var adapterWatts: Double?      // adapter input, including connected devices (SMC PDTR or desktop PD0R)
    var adapterMaxWatts: Double?   // the charger's rated wattage
    var batteryWatts: Double?      // + charging, - discharging
    var chargePercent: Int?        // current charge level
    var timeRemainingSeconds: TimeInterval? // system estimate while discharging
    var healthPercent: Double?     // max capacity vs design (battery health)
    var cycleCount: Int?
    var isCharging = false
    var externalConnected = false
    var hasBattery = false

    var isEmpty: Bool {
        systemWatts == nil && adapterWatts == nil && adapterMaxWatts == nil
            && batteryWatts == nil && !hasBattery
    }
}

/// Reads power without any special permission. Total system power and adapter
/// input come from the SMC (the same sensors Activity Monitor's energy tab is
/// built on); battery flow and the charger's rating come from AppleSmartBattery.
/// Anything the hardware does not expose stays nil.
final class PowerSampler {
    /// Internal-battery presence is immutable for the lifetime of a Mac boot.
    /// Resolve it once so desktops do not keep probing a service they cannot have.
    static var hasInternalBattery: Bool { batteryPresence.installed }

    /// Apple silicon desktops publish the battery service too, with
    /// BatteryInstalled false: it reports the power connection, not a battery.
    private static let batteryPresence: (service: Bool, installed: Bool) = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (false, false) }
        defer { IOObjectRelease(service) }
        let installed = IORegistryEntryCreateCFProperty(service, "BatteryInstalled" as CFString,
                                                        kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (true, (installed as? Bool) != false)
    }()

    private let smc: SMCClient?
    private lazy var sensors = (
        system: smc?.key(named: Self.systemPowerKey),
        adapter: smc?.key(named: Self.adapterPowerKey),
        rail: Self.hasInternalBattery ? nil : smc?.key(named: Self.dcInRailPowerKey)
    )
    private var batteryService: io_service_t = 0

    /// `PSTR` = System Total Power. `PDTR` = DC-In (adapter) Total Power.
    /// They stay separate because adapter input can include connected devices.
    /// `PD0R` is the DC-In rail. The Mac Studio (Mac17,15) reports 0 W for PDTR,
    /// so a Mac without a battery can use the rail as an adapter-input fallback.
    private static let systemPowerKey = "PSTR"
    private static let adapterPowerKey = "PDTR"
    private static let dcInRailPowerKey = "PD0R"

    init(smc: SMCClient?) {
        self.smc = smc
    }

    deinit {
        if batteryService != 0 {
            IOObjectRelease(batteryService)
        }
    }

    func sample() -> PowerReading {
        let system = plausibleWatts(sensors.system)
        let adapter = plausibleWatts(sensors.adapter)
        let rail = adapter == nil ? plausibleWatts(sensors.rail) : nil
        let installed = Self.hasInternalBattery
        var reading = Self.decode(batteryProperties(), installed: installed)
        if reading.hasBattery {
            reading.timeRemainingSeconds = BatteryTimeSupport.remainingSeconds(
                timeToEmptyMinutes: timeToEmptyMinutes(), externalConnected: reading.externalConnected,
                isCharging: reading.isCharging)
            // Prefer the smoothed System Information value when the probe is ready.
            MaxCapacityProbe.shared.refreshIfStale()
            if let reported = MaxCapacityProbe.shared.percent { reading.healthPercent = Double(reported) }
        }
        reading.adapterWatts = MetricFormat.adapterPowerWatts(
            measured: adapter, dcInRailWatts: rail, hasInternalBattery: installed,
            externalConnected: reading.externalConnected)
        reading.systemWatts = MetricFormat.systemPowerWatts(
            measured: system, batteryWatts: reading.batteryWatts, externalConnected: reading.externalConnected)
        return reading
    }

    private static func decode(_ properties: [String: Any]?, installed: Bool) -> PowerReading {
        var result = PowerReading()
        guard let properties else { return result }
        result.externalConnected = properties["ExternalConnected"] as? Bool ?? false
        if let adapter = properties["AdapterDetails"] as? [String: Any],
           let watts = adapter["Watts"] as? Int, watts > 0 {
            result.adapterMaxWatts = Double(watts)
        }
        guard installed else { return result }
        result.hasBattery = true
        result.isCharging = properties["IsCharging"] as? Bool ?? false
        result.cycleCount = properties["CycleCount"] as? Int
        if let voltage = properties["Voltage"] as? Int, voltage > 0,
           let current = properties["Amperage"] as? Int ?? properties["InstantAmperage"] as? Int,
           current != 0 {
            result.batteryWatts = (Double(voltage) / 1000) * (Double(current) / 1000)
        }
        if let current = properties["CurrentCapacity"] as? Int,
           let maximum = properties["MaxCapacity"] as? Int, maximum > 0 {
            result.chargePercent = Int((Double(current) / Double(maximum) * 100).rounded())
        }

        let nested = properties["BatteryData"] as? [String: Any]
        func capacity(_ key: String) -> Int? {
            intValue(properties[key]) ?? intValue(nested?[key])
        }
        let sources = ["NominalChargeCapacity", "FullChargeCapacity", "AppleRawMaxCapacity"]
        if let design = capacity("DesignCapacity"), design > 0,
           let full = sources.lazy.compactMap(capacity).first, full > 0 {
            result.healthPercent = min(100, Double(full) / Double(design) * 100)
        }
        return result
    }

    private func plausibleWatts(_ key: SMCClient.Key?) -> Double? {
        guard let key, let smc, let watts = smc.readValue(key), watts > 0, watts < 1000 else { return nil }
        return watts
    }

    private func batteryProperties() -> [String: Any]? {
        let service = resolvedBatteryService()
        guard service != 0 else { return nil }

        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == kIOReturnSuccess,
              let dict = properties?.takeRetainedValue() as? [String: Any]
        else {
            IOObjectRelease(service)
            batteryService = 0
            return nil
        }
        return dict
    }

    /// Uses the same public power-source field as the established battery
    /// monitor users are likely to compare against. A negative value means the
    /// system is still calculating, so the UI keeps that state instead of
    /// substituting a more volatile private estimate.
    private func timeToEmptyMinutes() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue()
        else { return nil }
        let sources = list as [CFTypeRef]
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                    as? [String: Any],
                  description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
                  let minutes = Self.intValue(description[kIOPSTimeToEmptyKey]) else { continue }
            return minutes
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let value as Int:
            return value
        case let value as NSNumber:
            let int64 = value.int64Value
            guard int64 >= Int64(Int.min), int64 <= Int64(Int.max) else { return nil }
            return Int(int64)
        case let value as String:
            return Int(value)
        default:
            return nil
        }
    }

    private func resolvedBatteryService() -> io_service_t {
        guard Self.batteryPresence.service else { return 0 }
        if batteryService != 0 { return batteryService }
        batteryService = IOServiceGetMatchingService(kIOMainPortDefault,
                                                     IOServiceMatching("AppleSmartBattery"))
        return batteryService
    }
}
