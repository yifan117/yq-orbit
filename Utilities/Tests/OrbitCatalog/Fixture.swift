// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import CryptoKit
import Foundation

enum ColorValue {}
enum SettingsPage {}
enum GlobalShortcut {}
struct AppFeature {
    var isAvailable = true
    static var monitorMemory = Self()
}
enum DefaultsKey { static let monitorMemoryMetric = "metric" }
enum Defaults { static let allowedMonitorMemoryMetrics = ["used", "app"] }
struct UserDefaults {
    static var standard = Self()
    var metric: String?
    func string(forKey key: String) -> String? { key == DefaultsKey.monitorMemoryMetric ? metric : nil }
}
struct Strings { let memoryMetricApp = "App" }
struct CommandBarFeatureStrings {
    let answerBatteryLabel = "Battery", answerBatteryCharging = "Charging", answerBatteryPlugged = "Plugged"
    let answerMemoryLabel = "Memory", answerMemoryFormat = "%@ of %@", answerStorageLabel = "Disk"
    let answerStorageFormat = "%@ free of %@", scriptBareSearchHint = "Bare", scriptSearchHint = "Run"
    let linkSearchHint = "Search", kindLink = "Link"
}

// Distinct units expose any mix-up between binary and decimal formatting.
enum MetricFormat {
    static func bytes(_ n: UInt64) -> String { "m\(n)" }
    static func diskBytes(_ n: UInt64) -> String { "d\(n)" }
}
enum CommandBarCatalog {
    static var cachedBattery: BatteryInfo?
    static var cachedMemory: (used: UInt64, appUsed: UInt64, total: UInt64)?
    static var cachedBootVolumeSpace: (free: UInt64, total: UInt64)?
    static var events = [String]()
    static func copyAnswer(_ value: String) { events.append(value) }
    static func open(_ link: CommandBarLink) { events.append("open " + link.name) }
    static func runScript(_ link: CommandBarLink) { events.append("run " + link.name) }
}
