// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Select routed bridges without building two intermediate interface lists.
// Modified by YQ Software Solutions on 2026-12-20: share quantity formatting and use full-width clock conversion.

import Foundation

/// Cumulative interface byte counters (since boot), read from the kernel.
/// 64-bit so they never wrap on fast links — the reason totals stay accurate.
struct NetworkCounters: Equatable {
    var received: UInt64 = 0
    var sent: UInt64 = 0
    /// The interfaces summed. Another set reads as other counters, so a
    /// change of connection never shows as a burst of traffic.
    var interfaces: Set<String> = []
}

/// Detects the macOS failure mode where outbound interface counters keep moving
/// while inbound counters stay frozen. The first suspect sample only primes the
/// process reader; a second consecutive sample is required before using it.
struct NetworkCounterFallback {
    private enum State { case normal, suspect, frozen }
    private var state = State.normal
    var isActive: Bool { state == .frozen }

    mutating func observe(previous: NetworkCounters,
                          current: NetworkCounters) -> (sampleProcesses: Bool, useProcessDownload: Bool) {
        // Only a steady receive counter can be frozen. Resets invalidate
        // both readings, and an idle tick breaks a tentative diagnosis.
        if current.received != previous.received || current.sent < previous.sent {
            reset()
        } else if state != .frozen {
            if current.sent == previous.sent {
                reset()
            } else {
                state = state == .normal ? .suspect : .frozen
            }
        }
        return (state != .normal, isActive)
    }

    mutating func reset() { state = .normal }
}

struct DiskIOCounters: Equatable {
    var read: UInt64 = 0
    var written: UInt64 = 0
}

/// Pure, deterministic helpers for the system monitor: number formatting, the
/// fixed-size history buffer, network speed math and interface filtering.
///
/// Everything here depends only on Foundation — no IOKit, no AppKit, no UI — so
/// it compiles and runs standalone in the unit-test target (`./build.sh --test`).
enum MetricFormat {
    /// Numbers follow the reader's region. A region may use a decimal comma
    /// even when the interface is in English. Tests can pin the region here.
    static var locale: Locale = .current

    // MARK: Memory

    /// Matches Activity Monitor's Memory Used: app memory, wired memory,
    /// compressed memory and the reserved tagged-memory storage region.
    static func memoryUsed(totalBytes: UInt64,
                           appBytes: UInt64,
                           pageSize: UInt64,
                           wiredPages: UInt64,
                           compressorPages: UInt64,
                           tagStoragePages: UInt64) -> UInt64 {
        guard pageSize != 0 else { return 0 }
        // Each term is nonnegative. Check the remaining space before
        // multiplying, then clamp only after the entire sum succeeds.
        var bytes = appBytes
        for count in [wiredPages, compressorPages, tagStoragePages] {
            guard count <= (UInt64.max - bytes) / pageSize else { return 0 }
            bytes += count * pageSize
        }
        return min(totalBytes, bytes)
    }

    /// Purgeable internal pages do not count because the system can reclaim
    /// them on demand.
    static func appMemory(totalBytes: UInt64,
                          pageSize: UInt64,
                          internalPages: UInt64,
                          purgeablePages: UInt64) -> UInt64 {
        guard internalPages >= purgeablePages else { return 0 }
        return pageBytes(pageCount: internalPages - purgeablePages, pageSize: pageSize, totalBytes: totalBytes)
    }

    /// Physical RAM held by the compressor. Already counted inside Memory Used.
    static func compressedMemory(totalBytes: UInt64,
                                 pageSize: UInt64,
                                 compressorPages: UInt64) -> UInt64 {
        pageBytes(pageCount: compressorPages, pageSize: pageSize, totalBytes: totalBytes)
    }

    /// File-backed pages the system can drop. Memory Used already excludes them.
    static func cachedFiles(totalBytes: UInt64,
                            pageSize: UInt64,
                            fileBackedPages: UInt64) -> UInt64 {
        pageBytes(pageCount: fileBackedPages, pageSize: pageSize, totalBytes: totalBytes)
    }

    private static func pageBytes(pageCount: UInt64, pageSize: UInt64, totalBytes: UInt64) -> UInt64 {
        guard totalBytes > 0, pageSize > 0 else { return 0 }
        let bytes = pageCount.multipliedReportingOverflow(by: pageSize)
        guard !bytes.overflow else { return 0 }
        return min(bytes.partialValue, totalBytes)
    }

    /// Keeps every memory surface on the same persisted choice. Unknown
    /// values intentionally fall back to total memory in use.
    static func selectedMemory<Value>(used: Value, app: Value, metric: String) -> Value {
        metric == "app" ? app : used
    }

    /// Menu bar memory should keep its slot even while a transient sample is
    /// unavailable, so the status item does not disappear and reappear.
    static func menuBarMemoryPercent(used: UInt64?, total: UInt64?) -> String {
        guard let used, let total, total > 0 else { return "--%" }
        return percent(Double(used) / Double(total))
    }

    // MARK: Byte sizes

    /// Capacities step up only at the exact decimal boundary. For rates
    /// and binary totals, step up when the rounded display reaches the base.
    private struct Quantity {
        enum Scale { case storage, binary, bits }

        let amount: Double
        let tier: Int

        init(_ input: Double, scale: Scale) {
            let radix = scale == .binary ? 1024.0 : 1000.0
            let boundary = scale == .storage ? radix : radix - 0.5
            var value = max(0, input)
            var index = 0
            while index < 5 && value >= boundary {
                value /= radix
                index += 1
            }
            amount = value
            tier = index
        }

        var byteUnit: String { ["B", "KB", "MB", "GB", "TB", "PB"][tier] }

        func display(unit: String, precise: Bool = false) -> String {
            let format: String
            if precise && tier >= 4 {
                format = "%.2f"
            } else {
                format = tier > 0 && amount < 10 ? "%.1f" : "%.0f"
            }
            return String(format: format, locale: MetricFormat.locale, amount) + " " + unit
        }

        func compact(bits: Bool) -> String {
            let prefix = ["", "K", "M", "G", "T", "P"][tier]
            let suffix = bits ? prefix + "b" : tier == 0 ? "B" : prefix
            if tier > 0 && amount < 10 {
                let tenths = (amount * 10).rounded()
                if tenths == 100 { return "10" + suffix }
                return String(format: "%.1f", locale: MetricFormat.locale, tenths / 10) + suffix
            }
            return String(Int(amount.rounded())) + suffix
        }
    }

    static func scale(_ bytes: Double) -> (value: Double, unit: String) {
        let quantity = Quantity(bytes, scale: .binary)
        return (quantity.amount, quantity.byteUnit)
    }

    static func bytes(_ bytes: UInt64) -> String {
        let quantity = Quantity(Double(bytes), scale: .binary)
        return quantity.display(unit: quantity.byteUnit)
    }

    static func diskBytes(_ bytes: UInt64) -> String {
        let quantity = Quantity(Double(bytes), scale: .storage)
        return quantity.display(unit: quantity.byteUnit)
    }

    static func diskBytesPrecise(_ bytes: UInt64) -> String {
        let quantity = Quantity(Double(bytes), scale: .storage)
        return quantity.display(unit: quantity.byteUnit, precise: true)
    }

    static func bytesPerSec(_ bytesPerSecond: Double) -> String {
        let rate = Quantity(bytesPerSecond, scale: .binary)
        return rate.display(unit: rate.byteUnit + "/s")
    }

    static func bytesPerSecCompact(_ bytesPerSecond: Double) -> String {
        Quantity(bytesPerSecond.isFinite ? bytesPerSecond : 0, scale: .binary).compact(bits: false)
    }

    /// Whether live network speeds show bits ("12 Mbps") or bytes ("1.5 MB/s").
    /// Only an explicit choice of bits reads as bits, so someone who never
    /// picked a unit keeps the bytes they always saw.
    static var networkSpeedInBits: Bool {
        UserDefaults.standard.string(forKey: DefaultsKey.networkSpeedUnit) == NetworkSpeedUnit.bits.rawValue
    }

    /// A network speed in the chosen unit. Used in the panel.
    static func networkRate(_ bytesPerSecond: Double, inBits: Bool = networkSpeedInBits) -> String {
        inBits ? bitsPerSec(bytesPerSecond) : bytesPerSec(bytesPerSecond)
    }

    /// A compact network speed in the chosen unit, for the menu bar and lists.
    static func networkRateCompact(_ bytesPerSecond: Double, inBits: Bool = networkSpeedInBits) -> String {
        inBits ? bitsPerSecCompact(bytesPerSecond) : bytesPerSecCompact(bytesPerSecond)
    }

    private static func bitRate(_ bytes: Double) -> Quantity {
        Quantity(bytes.isFinite ? bytes * 8 : 0, scale: .bits)
    }

    static func bitsPerSec(_ bytesPerSecond: Double) -> String {
        let rate = bitRate(bytesPerSecond)
        return rate.display(unit: ["bps", "Kbps", "Mbps", "Gbps", "Tbps", "Pbps"][rate.tier])
    }

    static func bitsPerSecCompact(_ bytesPerSecond: Double) -> String {
        bitRate(bytesPerSecond).compact(bits: true)
    }

    // MARK: Watts & percentages

    /// The top of an auto-scaled graph: the peak rounded up to 1, 2 or 5 of a
    /// unit, so its label reads "2.0 MB/s" and it only moves when the traffic
    /// crosses a step. `unitStep` is 1024 for byte rates and 1000 for watts.
    static func graphCeiling(_ peak: Double, unitStep: Double) -> Double {
        for power in 0..<6 {
            for step in [1.0, 2, 5, 10, 20, 50, 100, 200, 500] {
                let ceiling = step * pow(unitStep, Double(power))
                if ceiling >= peak { return ceiling }
            }
        }
        return peak
    }

    /// A network graph ceiling in bytes per second that lands on a round
    /// number in the chosen unit, so `networkRate` labels it as "20 Kbps"
    /// or "2.0 KB/s" rather than an awkward conversion of the other.
    static func networkGraphCeiling(_ peakBytesPerSecond: Double,
                                    inBits: Bool = networkSpeedInBits) -> Double {
        guard inBits else { return graphCeiling(peakBytesPerSecond, unitStep: 1024) }
        return graphCeiling(peakBytesPerSecond * 8, unitStep: 1000) / 8
    }

    /// Power, e.g. "8.5 W" / "23 W" (one decimal under 10, none above).
    static func watts(_ value: Double) -> String {
        let magnitude = abs(value)
        return magnitude < 10 ? String(format: "%.1f W", locale: Self.locale, value) : String(format: "%.0f W", locale: Self.locale, value)
    }

    /// Compact power for the menu bar, e.g. "9W".
    static func wattsCompact(_ value: Double) -> String {
        String(format: "%.0fW", locale: Self.locale, value.rounded())
    }

    static func systemPowerWatts(measured: Double?,
                                 batteryWatts: Double?,
                                 externalConnected: Bool) -> Double? {
        if let measured { return measured }
        guard !externalConnected, let batteryWatts, batteryWatts < 0 else { return nil }
        return -batteryWatts
    }

    /// DC-In can include connected devices even without a battery. Keep the
    /// desktop rail fallback in adapter input, separate from system power.
    static func adapterPowerWatts(measured: Double?,
                                  dcInRailWatts: Double?,
                                  hasInternalBattery: Bool,
                                  externalConnected: Bool) -> Double? {
        if let measured { return measured }
        guard !hasInternalBattery, externalConnected else { return nil }
        return dcInRailWatts
    }

    /// A 0...1 fraction as a rounded percentage, e.g. "12%".
    static func percent(_ fraction: Double) -> String {
        "\(Int((max(0, min(1, fraction)) * 100).rounded()))%"
    }

    /// Keeps process breakdown values on the same 0...100 scale as the
    /// aggregate hardware meters.
    static func boundedPercentage(_ percentage: Double) -> Double {
        guard percentage.isFinite else { return 0 }
        return max(0, min(100, percentage))
    }

    static func machTimeNanoseconds(_ ticks: UInt64,
                                    numerator: UInt32,
                                    denominator: UInt32) -> UInt64? {
        let product = ticks.multipliedFullWidth(by: UInt64(numerator))
        let divisor = UInt64(denominator)
        // This also excludes a zero divisor. A high word at least as
        // large as the divisor cannot produce a 64-bit quotient.
        guard product.high < divisor else { return nil }
        return divisor.dividingFullWidth(product).quotient
    }

    /// Converts a process's cumulative CPU-time delta into its share of the
    /// machine over the same wall-clock interval used by the system monitor.
    static func processCPUPercentage(previousNanoseconds: UInt64,
                                     currentNanoseconds: UInt64,
                                     elapsed: TimeInterval,
                                     processorCount: Int) -> Double {
        guard currentNanoseconds >= previousNanoseconds,
              elapsed > 0, elapsed.isFinite else { return 0 }
        let capacityNanoseconds = elapsed * 1_000_000_000 * Double(max(1, processorCount))
        return boundedPercentage(Double(currentNanoseconds - previousNanoseconds) / capacityNanoseconds * 100)
    }

    /// Sampling APIs do not share a clock and can briefly over-attribute work.
    /// Never let the process rows claim more than the matching aggregate meter.
    static func processReconciliationScale(sampledTotal: Double,
                                           aggregatePercentage: Double?) -> Double {
        guard sampledTotal.isFinite, sampledTotal > 0,
              let aggregatePercentage, aggregatePercentage.isFinite else { return 1 }
        return min(1, boundedPercentage(aggregatePercentage) / sampledTotal)
    }

    /// Smooths the GPU usage readout enough to hide one-sample compositor spikes
    /// from opening the menu panel, without hiding sustained load.
    static func stabilizedGPUUsage(previous: Double?, current: Double) -> Double {
        let value = current.isFinite ? max(0, min(1, current)) : 0
        guard let previous, previous.isFinite else { return value }
        let baseline = max(0, min(1, previous))
        if value > baseline {
            return min(value, baseline + 0.20)
        }
        return baseline * 0.35 + value * 0.65
    }

    /// Temperature, stored internally as Celsius and formatted in the user's
    /// preferred display unit.
    static func temperature(_ celsius: Double, unit: TemperatureUnit) -> String {
        switch unit {
        case .celsius:
            return String(format: "%.0f °C", locale: Self.locale, celsius)
        case .fahrenheit:
            return String(format: "%.0f °F", locale: Self.locale, celsius * 9 / 5 + 32)
        }
    }

    /// Compact temperature for tight surfaces like the menu bar. The settings
    /// page still makes the active unit explicit.
    static func temperatureCompact(_ celsius: Double, unit: TemperatureUnit) -> String {
        switch unit {
        case .celsius:
            return String(format: "%.0f°", locale: Self.locale, celsius)
        case .fahrenheit:
            return String(format: "%.0f°", locale: Self.locale, celsius * 9 / 5 + 32)
        }
    }

    static func temperatureUnitSuffix(_ unit: TemperatureUnit) -> String {
        switch unit {
        case .celsius: return "°C"
        case .fahrenheit: return "°F"
        }
    }

    static func uptime(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)min" }
        return "\(minutes)min"
    }

    // MARK: Network speed & filtering

    /// Per-second download/upload from two cumulative readings. Guards against a
    /// zero/negative interval and counter resets (interface down, rare wrap):
    /// a non-increasing counter yields 0 for that tick rather than a bogus spike.
    static func netSpeed(previous: NetworkCounters,
                         current: NetworkCounters,
                         elapsed: Double) -> (down: Double, up: Double) {
        (rate(previous.received, current.received, elapsed), rate(previous.sent, current.sent, elapsed))
    }

    static func diskSpeed(previous: DiskIOCounters,
                          current: DiskIOCounters,
                          elapsed: Double) -> (read: Double, write: Double) {
        (rate(previous.read, current.read, elapsed), rate(previous.written, current.written, elapsed))
    }

    private static func rate(_ start: UInt64, _ end: UInt64, _ interval: Double) -> Double {
        guard interval > 0, end >= start else { return 0 }
        return Double(end - start) / interval
    }

    /// Whether an interface counts toward "real" network throughput. Loopback and
    /// virtual interfaces (AirDrop, VPN tunnels, bridges, etc.) are excluded so a
    /// VPN does not double-count the traffic already seen on the physical NIC.
    /// `feth` interfaces come in pairs that each see the other's traffic the
    /// other way round, so summing both made download and upload equal (#3429).
    static func includeNetworkInterface(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let excluded = ["lo", "gif", "stf", "awdl", "llw", "nan", "utun", "bridge",
                        "ap", "anpi", "p2p", "XHC", "vmenet", "tap", "tun", "feth"]
        return !excluded.contains { name.hasPrefix($0) }
    }

    /// The interfaces whose counters make up the reading. A bridge the system
    /// routes through is the connection itself, as when a virtual network
    /// carries all traffic and the Wi-Fi sits idle, so then the primary
    /// interfaces are counted instead: leaving the bridge out would leave
    /// nothing, and adding its members would count the same traffic twice.
    /// A VPN tunnel as primary keeps the usual rule, which counts the
    /// physical interface underneath it.
    static func countedNetworkInterfaces(_ names: [String], primaries: [String]) -> Set<String> {
        let routes = Set(primaries).intersection(names)
        if routes.contains(where: { $0.hasPrefix("bridge") }) {
            return routes.filter { name in name.hasPrefix("bridge") || includeNetworkInterface(name) }
        }
        return Set(names.lazy.filter(includeNetworkInterface))
    }
}

enum TemperatureUnit: String {
    case celsius
    case fahrenheit
}

/// How live network speeds read: bytes ("1.5 MB/s"), the default, or bits
/// ("12 Mbps"), the way connection speeds are usually quoted.
enum NetworkSpeedUnit: String {
    case bytes
    case bits
}

/// Fixed-size ring of recent samples (oldest → newest) for the history graphs.
/// Appending past `capacity` drops the oldest values.
struct MetricHistory {
    let capacity: Int
    private(set) var values: [Double] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    mutating func push(_ value: Double) {
        values.append(value)
        if values.count > capacity {
            values.removeFirst(values.count - capacity)
        }
    }

    /// Graph data is useful only while a graph surface is visible. Returning an
    /// empty publication at rest leaves this ring intact for the next opening
    /// without making every background sample copy its retained array.
    func publishedValues(whileVisible visible: Bool) -> [Double] {
        visible ? values : []
    }
}
