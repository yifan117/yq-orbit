// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: resolve composite HID priority and decode connected Bluetooth accessories.

import Foundation

enum PeripheralBatteryKind: String, Comparable {
    case keyboard, mouse, trackpad, audio, device

    var menuLabel: String {
        switch self {
        case .keyboard: return "KBD"
        case .mouse: return "MOU"
        case .trackpad: return "TRK"
        case .audio: return "AUD"
        case .device: return "PER"
        }
    }

    static func < (lhs: PeripheralBatteryKind, rhs: PeripheralBatteryKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct PeripheralBatteryDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let percent: Int
    let kind: PeripheralBatteryKind
}

struct BluetoothBatteryReading: Equatable {
    let id: String
    let name: String
    let percent: Int
}

enum PeripheralBatterySupport {
    static let percentKeys = [
        "BatteryPercent",
        "BatteryPercentRemaining",
        "BatteryLevel",
        "Battery Level",
        "Battery",
    ]

    static func percent(from value: Any?) -> Int? {
        let raw: Double?
        switch value {
        case let number as NSNumber:
            raw = number.doubleValue
        case let int as Int:
            raw = Double(int)
        case let double as Double:
            raw = double
        case let float as Float:
            raw = Double(float)
        case let string as String:
            let cleaned = string
                .replacingOccurrences(of: "%", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            raw = Double(cleaned)
        default:
            raw = nil
        }
        guard let raw, raw.isFinite else { return nil }
        // Failable, not clamping: a value past Int.max is a device lying, not a
        // 0...100 reading, so it returns nil like every other unusable input.
        guard let rounded = Int(exactly: raw.rounded()) else { return nil }
        guard (0...100).contains(rounded) else { return nil }
        return rounded
    }

    static func percent(in properties: [String: Any]) -> Int? {
        for key in percentKeys {
            if let percent = percent(from: properties[key]) {
                return percent
            }
        }
        return nil
    }

    static func bool(from value: Any?) -> Bool {
        switch value {
        case let number as NSNumber:
            return number.boolValue
        case let string as String:
            let normalized = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return ["1", "true", "yes", "y"].contains(normalized)
        default:
            return false
        }
    }

    static func int(from value: Any?) -> Int? {
        switch value {
        case let number as NSNumber:
            return number.intValue
        case let int as Int:
            return int
        case let string as String:
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    static func string(from value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func name(in properties: [String: Any]) -> String? {
        for key in ["Product", "ProductName", "DeviceName", "IOProviderClass"] {
            if let name = string(from: properties[key]) {
                return name
            }
        }
        return nil
    }

    static func isBuiltIn(_ properties: [String: Any]) -> Bool {
        for key in ["Built-In", "BuiltIn", "Builtin", "built-in"] {
            if bool(from: properties[key]) {
                return true
            }
        }
        return false
    }

    static func usagePairs(from value: Any?) -> [[String: Any]] {
        guard let pairs = value as? [Any] else { return [] }
        return pairs.compactMap { pair in
            if let dict = pair as? [String: Any] {
                return dict
            }
            if let dict = pair as? NSDictionary {
                return dict as? [String: Any]
            }
            return nil
        }
    }

    static func kind(product: String,
                     minorType: String? = nil,
                     primaryUsagePage: Int?,
                     primaryUsage: Int?,
                     usagePairs: [[String: Any]]) -> PeripheralBatteryKind {
        let label = (product + " " + (minorType ?? "")).lowercased()
        let rules: [(PeripheralBatteryKind, [String])] = [
            (.keyboard, ["keyboard"]), (.mouse, ["mouse"]), (.trackpad, ["trackpad", "track pad"]),
            (.audio, ["airpods", "headphone", "headset", "buds"])
        ]
        for (category, terms) in rules where terms.contains(where: { label.contains($0) }) {
            return category
        }

        // Explicit product labels outrank HID reports. A composite device
        // can report several usages, with mouse taking highest priority.
        var best = PeripheralBatteryKind.device
        func consider(_ page: Int?, _ usage: Int?) {
            guard let page, let usage else { return }
            switch (page, usage) {
            case (1, 2): best = .mouse
            case (1, 6), (7, _): best = .keyboard
            case (13, 5) where best == .device: best = .trackpad
            default: break
            }
        }
        consider(primaryUsagePage, primaryUsage)
        for pair in usagePairs {
            if best == .mouse { break }
            func field(_ key: String) -> Int? {
                for prefix in ["Device", "Primary", ""] {
                    if let value = int(from: pair[prefix + key]) { return value }
                }
                return nil
            }
            consider(field("UsagePage"), field("Usage"))
        }
        return best
    }

    static func shouldInclude(name: String?, isBuiltIn: Bool, percent: Int?) -> Bool {
        guard let name, !name.isEmpty, percent != nil else { return false }
        return !isBuiltIn
    }

    static func bluetoothDevices(fromSystemProfilerJSON data: Data) -> [PeripheralBatteryDevice] {
        let devices = connectedBluetoothEntries(from: data).compactMap { entry -> PeripheralBatteryDevice? in
            guard let level = bluetoothPercent(in: entry.properties) else { return nil }
            let address = string(from: entry.properties["device_address"])
            let id = address.map { "Bluetooth:" + $0 } ?? "BluetoothName:" + entry.name.lowercased()
            return PeripheralBatteryDevice(id: id, name: entry.name, percent: level, kind: entry.kind)
        }
        return sorted(devices)
    }

    static func bluetoothKindsByName(fromSystemProfilerJSON data: Data) -> [String: PeripheralBatteryKind] {
        connectedBluetoothEntries(from: data).reduce(into: [:]) { kinds, entry in
            kinds[normalizedBluetoothName(entry.name)] = entry.kind
        }
    }

    static func mergingBluetoothReadings(_ readings: [BluetoothBatteryReading],
                                         into devices: [PeripheralBatteryDevice],
                                         knownKinds: [String: PeripheralBatteryKind]) -> [PeripheralBatteryDevice] {
        var result = devices
        var seenIDs = Set(devices.map(\.id))
        var seenNames = Set(devices.map { normalizedBluetoothName($0.name) })

        for reading in readings {
            let normalizedName = normalizedBluetoothName(reading.name)
            let id = "BluetoothGATT:\(reading.id)"
            guard !normalizedName.isEmpty,
                  (0...100).contains(reading.percent),
                  seenIDs.insert(id).inserted,
                  seenNames.insert(normalizedName).inserted else {
                continue
            }
            let kind = knownKinds[normalizedName]
                ?? kind(product: reading.name,
                        primaryUsagePage: nil,
                        primaryUsage: nil,
                        usagePairs: [])
            result.append(PeripheralBatteryDevice(id: id,
                                                  name: reading.name,
                                                  percent: reading.percent,
                                                  kind: kind))
        }
        return sorted(result)
    }

    private struct Accessory {
        let name: String
        let properties: [String: Any]
        var kind: PeripheralBatteryKind {
            PeripheralBatterySupport.kind(product: name,
                                          minorType: PeripheralBatterySupport.string(from: properties["device_minorType"]),
                                          primaryUsagePage: nil, primaryUsage: nil, usagePairs: [])
        }
    }

    private static func connectedBluetoothEntries(from data: Data) -> [Accessory] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let controllers = root["SPBluetoothDataType"] as? [Any] else { return [] }

        return controllers.compactMap(dictionary).flatMap { controller -> [Accessory] in
            let entries = controller["device_connected"] as? [Any] ?? []
            return entries.compactMap(dictionary).flatMap { names in
                names.compactMap { name, raw in
                    dictionary(from: raw).map { Accessory(name: name, properties: $0) }
                }
            }
        }
    }

    private static func normalizedBluetoothName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func bluetoothPercent(in properties: [String: Any]) -> Int? {
        let prefix = "device_batteryLevel"
        if let main = percent(from: properties[prefix + "Main"]) ?? percent(from: properties[prefix]) {
            return main
        }
        return properties.compactMap { key, value in
            key.hasPrefix(prefix) ? percent(from: value) : nil
        }.min()
    }

    private static func dictionary(from value: Any) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            return dictionary
        }
        if let dictionary = value as? NSDictionary {
            return dictionary as? [String: Any]
        }
        return nil
    }

    static func sorted(_ devices: [PeripheralBatteryDevice]) -> [PeripheralBatteryDevice] {
        devices.sorted {
            if $0.percent != $1.percent { return $0.percent < $1.percent }
            if $0.kind != $1.kind { return $0.kind < $1.kind }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func menuBarMetric(for devices: [PeripheralBatteryDevice]) -> (label: String, value: String)? {
        let devices = sorted(devices)
        guard let first = devices.first else { return nil }
        let extra = devices.count > 1 ? "+\(min(9, devices.count - 1))" : ""
        return (first.kind.menuLabel, "\(first.percent)%\(extra)")
    }
}

/// A cache keeps the time of its observation, including per-device sources:
/// refreshing HID does not make a cached Bluetooth percentage current.
struct PeripheralBatterySample: Equatable {
    var devices: [PeripheralBatteryDevice] = []
    var observedAt: [String: TimeInterval] = [:]
}

enum PeripheralBatteryRefreshPolicy {
    static func shouldStartBluetoothRefresh(now: TimeInterval,
                                            lastStartedAt: TimeInterval,
                                            lastFinishedAt: TimeInterval,
                                            isRunning: Bool,
                                            interval: TimeInterval) -> Bool {
        guard !isRunning else { return false }
        let lastAttempt = max(lastStartedAt, lastFinishedAt)
        return now - lastAttempt >= interval
    }
}
