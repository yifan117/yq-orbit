// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Added deterministic system metric regressions.

import Foundation

enum OrbitMetricsRegressionTests {
    static func run(_ suite: TestSuite) {
        quantities(suite)
        counters(suite)
        devices(suite)
        timing(suite)
    }

    private static func quantities(_ suite: TestSuite) {
        let original = MetricFormat.locale
        defer { MetricFormat.locale = original }
        MetricFormat.locale = Locale(identifier: "en_US_POSIX")
        let edge = 1023.5 * 1024
        suite.expect(MetricFormat.bytesPerSecCompact(edge.nextDown) == "1023K"
                     && MetricFormat.bytesPerSecCompact(edge) == "1.0M",
                     "binary promotion starts at the rounding boundary")
        suite.expect(MetricFormat.bitsPerSec(999.5 / 8) == "1.0 Kbps"
                     && MetricFormat.bitsPerSecCompact(999.5 / 8) == "1.0Kb",
                     "decimal bit rates promote on the same boundary in both displays")
        suite.expect(MetricFormat.diskBytes(999_999).hasSuffix(" KB"),
                     "disk capacity keeps its unit until the exact decimal boundary")
        suite.expect(MetricFormat.machTimeNanoseconds(.max, numerator: .max, denominator: .max) == .max,
                     "a full-width product may still yield a representable quotient")
        suite.expect(MetricFormat.machTimeNanoseconds(.max, numerator: .max, denominator: UInt32.max - 1) == nil,
                     "reject a clock quotient that cannot fit")
        suite.expect(MetricFormat.memoryUsed(totalBytes: 32, appBytes: .max, pageSize: 1,
                                           wiredPages: 0, compressorPages: 0, tagStoragePages: 1) == 0,
                     "validate the final memory term before clamping")
        let limit = UInt64.max / DiskSupport.nvmeDataUnitBytes
        let high = limit >> 32
        let low = limit & 0xffff_ffff
        suite.expect(DiskSupport.nvmeBytes(low: low, high: high) == limit * DiskSupport.nvmeDataUnitBytes
                     && DiskSupport.nvmeBytes(low: low + 1, high: high) == nil,
                     "the final representable NVMe unit is accepted")
        let space = DiskSupport.capacity(total: 100, rawFree: 0, importantFree: 120)
        suite.expect(space?.free == 100 && space?.used == 100 && space?.purgeable == 100,
                     "a full disk with reclaimable space retains its physical usage")
    }

    private static func counters(_ suite: TestSuite) {
        var tracker = NetworkProcessDeltaTracker(maxGap: 3)
        func rates(_ time: Double, _ down: Double, _ up: Double) -> [NetworkProcessSample] {
            tracker.rates(from: [.init(pid: 17, name: "a.b", bytesIn: down, bytesOut: up)], now: time)
        }
        suite.expect(rates(1, 12, 10).isEmpty && rates(4, 2, 16) == [
            NetworkProcessSample(pid: 17, name: "a.b", bytesIn: 0, bytesOut: 2)
        ], "an inbound reset at the gap limit keeps the outbound rate")
        suite.expect(rates(8, 100, 200).isEmpty && rates(9, 103, 200).first?.bytesIn == 3,
                     "an excessive gap replaces the baseline")
        var stream = NetworkProcessDeltaStreamParser()
        for line in ["time", "0,a.b.17,2,4", "time", "1,a.b.17,4,6"] {
            suite.expect(stream.consumeCSVLine(line) == nil, "wait for the next section boundary")
        }
        suite.expect(stream.consumeCSVLine("time")?.first?.name == "a.b"
                     && stream.consumeCSVLine("time") == [], "complete and empty sections stay distinct")
        stream.reset()
        suite.expect(stream.consumeCSVLine("time") == nil && stream.consumeCSVLine("time") == nil,
                     "restarting skips another cumulative section")
        let zero = CPUCoreTicks(user: 0, system: 0, idle: 0, nice: 0)
        suite.expect(zero.usage(since: CPUCoreTicks(user: 1 << 31, system: 0, idle: 0, nice: 0)) == 1
                     && zero.usage(since: CPUCoreTicks(user: (1 << 31) - 1, system: 0, idle: 0, nice: 0)) == nil,
                     "half the tick range separates rollover from reset")
    }

    private static func devices(_ suite: TestSuite) {
        let pairs = [["UsagePage": 7, "Usage": 1], ["PrimaryUsagePage": 1, "DeviceUsage": 2]]
        suite.expect(PeripheralBatterySupport.kind(product: "Combo", primaryUsagePage: 13,
                                                   primaryUsage: 5, usagePairs: pairs) == .mouse,
                     "a composite pointer takes priority across HID aliases")
        let json = #"{"SPBluetoothDataType":[{"device_connected":[{"Pods":{"device_batteryLevelCase":36,"device_batteryLevelOther":"9%"}}]}]}"#
        suite.expect(PeripheralBatterySupport.bluetoothDevices(fromSystemProfilerJSON: Data(json.utf8))
            .first?.percent == 9, "an unnamed battery component can be the lowest reading")
        let usb: [String: Any] = ["idVendor": 4, "idProduct": 2, "locationID": 6, "USB Serial Number": "abc"]
        suite.expect(USBDeviceSampler.parseDevice(properties: usb, registryEntryID: 17)?.id == "4-2-17",
                     "registry identity takes priority over serial and location")
        let readings = [(key: "aux", value: 98.0), (key: "Tp01", value: 40.0), (key: "Tp05", value: 125.0)]
        suite.expect(TemperatureSensorSelector.displayedCPUTemperature(readings: readings, platform: .appleM1Family) == 40,
                     "only plausible mapped readings participate when one is available")
        let groups = CPUCoreLayout.rows(groups: [.init(name: "Super", indices: Array(0..<7))], width: 72)
        suite.expect(groups.flatMap { $0 }.map { $0.group.indices.count } == [3, 2, 2],
                     "balanced splitting keeps the first piece largest")
    }

    private static func timing(_ suite: TestSuite) {
        let cadence = MonitorSamplingPolicy.wakeTicks(for: [.disk, .temperature, .peripheralBattery],
                                                      intervalSeconds: 1, foreground: false)
        suite.expect(cadence == 5 && MonitorSamplingPolicy.alignedTick(11, wakeTicks: cadence) == 15,
                     "mixed background periods align to a shared wake tick")
        var gate = SustainedAlertGate()
        func check(_ time: TimeInterval, _ value: Double?) -> Bool {
            gate.shouldAlert(reading: value, threshold: 90, readAt: time)
        }
        suite.expect(!check(0, 90) && !check(11, nil) && !check(12, 91)
                     && check(24, 90) && !check(24, 95), "missing readings reset the hold and repeats never extend it")
    }
}
