// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions, 20 December 2026.

import Foundation

MetricFormat.locale = Locale(identifier: "en_US_POSIX")
let defaults = UserDefaults.standard
var sample = SystemSnapshot()
sample.cpuUsage = 0.315
sample.cpuTemperature = 42
sample.gpuTemperature = 39
sample.power = PowerReading(chargePercent: 5, hasBattery: true)
sample.batteryTemperature = 23
sample.netDownBytesPerSec = 100
defaults.values = ["appearance": "values", "combine": "true", "spacing": "compact"]
let order: [MenuBarMetric] = [.cpuTemperature, .gpu, .network, .cpu, .gpuTemperature, .batteryTemperature, .battery, .batteryTime]
func render(_ metrics: [MenuBarMetric]) -> [MenuBarSegment] {
    MenuBarRenderer.segments(for: sample, metrics: metrics)
}
let row = render(order)
guard row.count == 7,
      case .metricBlock("CPU", "32% 42°", "100% 999°", .dense, nil, .none) = row[0],
      case .text("\u{200A}") = row[1],
      case let .metricBlock(gpu, "39°", "999°", .dense, nil, .none) = row[2], gpu.hasPrefix("GPU"),
      case .metricBlock("BAT", "5% 23°", "100% 999°", .dense, nil, .low) = row[4],
      case .metricBlock("BAT", "...", "99h 59m", .dense, nil, .none) = row[6]
else { fatalError("Pair by first position and skip one-sided network data: \(row)") }

defaults.values["appearance"] = "bars"
let bars = render(order)
guard bars.count == 11, case .usageBarBlock("CPU", 0.315?, .dense, nil) = bars[2],
      case .batteryBlock(5, false, false, .low, .dense) = bars[8]
else { fatalError("Bars must separate temperatures: \(bars)") }

sample.power?.externalConnected = true
precondition(render([.batteryTime]).isEmpty)
precondition(MenuBarRenderer.lines(for: sample, metrics: [.gpu, .network]).isEmpty)
precondition(MenuBarRenderer.reservedContentColumns(for: [], includesCountdown: true) == 8)
precondition(MenuBarRenderer.reservedContentColumns(for: [.cpu, .gpu], includesCountdown: true) == 35)
precondition(MenuBarRenderer.reservedContentColumns(for: [.cpu, .gpu], includesCountdown: false) == 24)
print("Menu bar renderer checks passed")

let sessions: [[String: Any]] = [
    ["kCGSSessionUserIDKey": 8, "kCGSSessionSecureInputPID": 456],
    ["kCGSSessionUserIDKey": 9, "kCGSSessionSecureInputPID": 123],
    ["kCGSSessionUserIDKey": 10],
    ["kCGSSessionUserIDKey": 11, "kCGSSessionSecureInputPID": -1],
]
precondition(SessionFixture.sessionHolder(in: sessions, user: 9) == .holder(123))
precondition(SessionFixture.sessionHolder(in: sessions, user: 10) == .noHolder)
precondition(SessionFixture.sessionHolder(in: sessions, user: 11) == .noHolder)
precondition(SessionFixture.sessionHolder(in: sessions, user: 12) == .unavailable)
print("Secure input session checks passed")
