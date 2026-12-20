// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

enum OrbitSamplingRegressionTests {
    static func run(_ suite: TestSuite) {
        let monitor = SystemMonitorCPUTests.Monitor()
        monitor.ticks = (.max, .max, 100, 8)
        suite.expect(monitor.readCPUUsage(now: 0) == nil, "wide tick sums prime the baseline")
        monitor.ticks = (.max, .max, 103, 9)
        suite.expect(monitor.readCPUUsage(now: 12.5) == 0.25,
                     "nice ticks count as busy at the inclusive sampling deadline")

        monitor.lastCPUUsage = 0.25
        monitor.lastCPUUsageReadAt = 12.5
        monitor.ticks = (0, 0, 0, 0)
        suite.expect(monitor.readCPUUsage(now: 26) == nil && monitor.lastCPUUsage == 0.25,
                     "regressed counters rebase before the gap check")
        suite.expect(monitor.readCPUUsage(now: 38) == nil, "unchanged ticks refresh just the baseline")
        monitor.ticks = (1, 1, 2, 0)
        suite.expect(monitor.readCPUUsage(now: 50) == 0.5, "a flat reading starts the next interval")
        monitor.ticks = (1, 2, 3, 0)
        suite.expect(monitor.readCPUUsage(now: 62.501) == nil && monitor.lastCPUUsage == nil
                     && monitor.lastCPUUsageReadAt == nil, "a gap beyond the deadline invalidates both cached fields")
    }
}
