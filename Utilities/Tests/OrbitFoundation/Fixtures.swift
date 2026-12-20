// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions, 20 December 2026.

import Foundation

// Shadow Foundation's defaults for this executable. No persistent domain,
// running monitor, display, or power source participates in these checks.
final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: String] = [:]
    func string(forKey key: String) -> String? { values[key] }
    func bool(forKey key: String) -> Bool { values[key] == "true" }
    func integer(forKey key: String) -> Int { 0 }
}

enum DefaultsKey {
    static let menuBarPreset = "preset", menuBarMetricAppearance = "appearance"
    static let menuBarCombineTemperatures = "combine", temperatureUnit = "unit"
    static let menuBarMetricSpacing = "spacing", menuBarDiskStyle = "disk"
    static let menuBarMemoryStyle = "memory", monitorMemoryMetric = "metric"
    static let networkSpeedUnit = "network", menuBarNetworkUploadFirst = "upload"
    static let menuBarUsageBarMediumThreshold = "medium", menuBarUsageBarHighThreshold = "high"
    static let menuBarUsageBarNormalColor = "normal", menuBarUsageBarElevatedColor = "elevated"
    static let menuBarUsageBarCriticalColor = "critical"
}

enum Defaults {
    static func sanitizedMenuBarPreset(_ raw: String) -> String { raw }
    static func sanitizedMenuBarMetricAppearance(_ raw: String) -> String { raw }
    static func sanitizedMenuBarMetricSpacing(_ raw: String) -> String { raw }
    static func sanitizedMenuBarMemoryStyle(_ raw: String) -> String { raw }
    static func sanitizedMonitorMemoryMetric(_ raw: String) -> String { raw }
}

struct Strings { let memoryMetricApp = "App", memoryMetricUsed = "Used" }
struct ConnectedUSBDevice {}
enum SystemMonitor { static let fanTelemetryCount = 2 }
struct L10n { static let shared = L10n(); let language = "en" }
struct FeatureStrings {
    let menuBarLabel = "USB"
    static func connectedDevices(_ language: String) -> FeatureStrings { FeatureStrings() }
}
enum NotchSupport {
    static func menuBarBatteryWarning(percent: Int?, externalConnected: Bool) -> BatteryWarning {
        !externalConnected && (percent ?? 100) <= 10 ? .low : .none
    }
}
enum BatteryPowerSupport {
    static func menuBarSymbol(percent: Int, isCharging: Bool, externalConnected: Bool) -> String {
        preconditionFailure("No symbol drawing in the segment tests")
    }
}
enum FanControlPolicy {
    static func menuBarValue(for speeds: [Double]) -> String? { speeds.isEmpty ? nil : "1200/1400" }
    static func menuBarWidthUnits(fanCount: Int) -> Int { 17 }
}
extension MenuBarSpacingSupport {
    static func compactReserve(label: String, value: String) -> String { value }
}
