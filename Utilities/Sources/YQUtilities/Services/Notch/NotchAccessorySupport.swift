// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: track known accessories separately from low battery episodes.
// Modified by YQ Software Solutions on 2026-12-20. Classify peripherals by device type and input capabilities.

import Foundation

enum NotchAccessorySupport {
    static let lowThreshold = 20
    static let recoveryThreshold = 25
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.notchAccessories.isAvailable(in: defaults)
            && AppFeature.monitorPower.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchAccessoriesEnabled)
    }

    // Check specific models before the family name they contain.
    private static let audioSymbols = [
        (model: "airpods max", symbol: "airpodsmax"),
        (model: "airpods pro", symbol: "airpodspro"),
        (model: "airpods", symbol: "airpods")
    ]

    static func symbol(for kind: PeripheralBatteryKind, name: String) -> String {
        let category = kind != .device ? kind : PeripheralBatterySupport.kind(
            product: name, primaryUsagePage: nil, primaryUsage: nil, usagePairs: [])
        switch category {
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .device: return "dot.radiowaves.left.and.right"
        case .audio:
            let label = name.lowercased()
            return audioSymbols.first { label.contains($0.model) }?.symbol ?? "headphones"
        }
    }

    /// Phones, tablets, computers and network access points are not
    /// accessories, and their Bluetooth links come and go without anyone
    /// reaching for them. Every other class announces a connection,
    /// including a device that declares no class at all.
    static func announcesConnection(majorClass: UInt32) -> Bool {
        !(0x01...0x03).contains(majorClass)
    }

    /// A name says what an accessory is only until someone renames it. The
    /// Bluetooth class of device it announces still does, from a speaker or
    /// a car down to the trackpad that sets a pointer's digitizer bits.
    /// Major and minor classes as the Bluetooth assigned numbers define them.
    static func symbol(name: String, majorClass: UInt32, minorClass: UInt32) -> String {
        let named = PeripheralBatterySupport.kind(product: name, primaryUsagePage: nil, primaryUsage: nil, usagePairs: [])
        guard named == .device else { return symbol(for: named, name: name) }
        if majorClass == 0x05 {
            // The low nibble identifies the peripheral. The high bits
            // distinguish a pointing device from a keyboard.
            let type = minorClass & 0x0F
            if type == 1 || type == 2 { return "gamecontroller" }
            if type == 3 { return "av.remote" }
            if minorClass & 0x30 == 0x20 { return symbol(for: type == 5 ? .trackpad : .mouse, name: name) }
            if minorClass & 0x10 != 0 { return symbol(for: .keyboard, name: name) }
        }
        switch majorClass {
        case 0x04:
            switch minorClass {
            case 1, 2, 6: return symbol(for: .audio, name: name)
            case 4: return "mic"
            case 5, 7, 10: return "hifispeaker"
            case 8: return "car"
            case 14, 15: return "tv"
            case 18: return "gamecontroller"
            default: break
            }
        case 0x06 where minorClass & 0x20 != 0: return "printer"
        case 0x07 where minorClass == 1: return "applewatch"
        case 0x07 where minorClass == 5: return "eyeglasses"
        case 0x08: return "gamecontroller"
        default: break
        }
        return symbol(for: .device, name: name)
    }

    static func identity(_ device: PeripheralBatteryDevice) -> String {
        // The existing sampler coalesces the same physical accessory by name
        // when its reading moves between HID, system metadata and Bluetooth.
        device.kind.rawValue + ":" + device.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Missing telemetry is not a disconnection or a recharge. A low episode
/// survives both, until an actual reading reaches the recovery threshold.
struct NotchAccessoryBatteryState {
    // Keep a bounded FIFO of known devices. Membership in the low set
    // means a new warning must wait for a measured recovery.
    private var known = Set<String>()
    private var low = Set<String>()
    private var order: [String] = []
    private var lastObservation: [String: TimeInterval] = [:]

    func isFresh(_ device: PeripheralBatteryDevice, in sample: PeripheralBatterySample,
                 observedAfter activation: TimeInterval) -> Bool {
        let key = NotchAccessorySupport.identity(device)
        guard (0...100).contains(device.percent), let observedAt = sample.observedAt[device.id],
              observedAt.isFinite else { return false }
        return observedAt >= activation && observedAt > (lastObservation[key] ?? -.greatestFiniteMagnitude)
    }

    mutating func consume(_ sample: PeripheralBatterySample, observedAfter activation: TimeInterval) -> [PeripheralBatteryDevice] {
        let fresh = sample.devices.filter { isFresh($0, in: sample, observedAfter: activation) }
        for device in fresh {
            lastObservation[NotchAccessorySupport.identity(device)] = sample.observedAt[device.id]
        }
        return consume(fresh)
    }

    mutating func consume(_ devices: [PeripheralBatteryDevice]) -> [PeripheralBatteryDevice] {
        var alerts: [PeripheralBatteryDevice] = []
        for device in devices where (0...100).contains(device.percent) {
            let key = NotchAccessorySupport.identity(device)
            let baseline = known.insert(key).inserted
            if baseline {
                order.append(key)
                if order.count > 128 {
                    let expired = order.removeFirst()
                    known.remove(expired)
                    low.remove(expired)
                    lastObservation.removeValue(forKey: expired)
                }
            }
            switch device.percent {
            case ...NotchAccessorySupport.lowThreshold:
                if low.insert(key).inserted && !baseline { alerts.append(device) }
            case NotchAccessorySupport.recoveryThreshold...:
                low.remove(key)
            default:
                break
            }
        }
        return PeripheralBatterySupport.sorted(alerts)
    }
}

struct NotchAccessoryConnectionState {
    private var connectedIDs: Set<String> = []
    mutating func establishBaseline(_ ids: Set<String>) { connectedIDs = ids }
    mutating func connected(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        return connectedIDs.insert(id).inserted
    }
    mutating func disconnected(_ id: String) { connectedIDs.remove(id) }
}
