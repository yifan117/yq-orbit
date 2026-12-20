// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Isolate fallback measurement and read routing records with bounded offsets.

import Darwin
import Foundation
import SystemConfiguration

/// One network reading: instantaneous speed plus session totals.
struct NetworkReading {
    var downBytesPerSec: Double?   // nil until there is a previous sample
    var upBytesPerSec: Double?
    var totalDown: UInt64          // accumulated since the app started watching
    var totalUp: UInt64
}

/// Samples cumulative interface byte counters and derives speed + session totals.
/// State (previous counters, accumulated totals) is only touched from the
/// monitor's serial queue, so no extra synchronization is needed.
final class NetworkSampler {
    private var previous: (counters: NetworkCounters, time: TimeInterval)?
    private var totalDown: UInt64 = 0
    private var totalUp: UInt64 = 0
    private var counterFallback = NetworkCounterFallback()
    private var processDeltaTracker = NetworkProcessDeltaTracker(maxGap: 30)
    private let counterReader: () -> NetworkCounters?
    private let processReader: () -> [NetworkProcessSample]?

    /// After a gap longer than this (sampling was paused), the previous reading
    /// is treated as a fresh baseline instead of producing a misleading spike.
    private static let maxGap: TimeInterval = 10

    init(counterReader: @escaping () -> NetworkCounters? = NetworkSampler.readCounters,
         processReader: @escaping () -> [NetworkProcessSample]? = {
             NetworkProcessSupport.currentExternalActivitySamples()
         }) {
        self.counterReader = counterReader
        self.processReader = processReader
    }

    func sample(now: TimeInterval) -> NetworkReading {
        var result = NetworkReading(downBytesPerSec: nil, upBytesPerSec: nil, totalDown: totalDown, totalUp: totalUp)
        guard let next = counterReader() else { return result }
        let baseline = previous
        previous = (next, now)
        guard let baseline, baseline.counters.interfaces == next.interfaces,
              now > baseline.time, now - baseline.time <= Self.maxGap else {
            processDeltaTracker.reset()
            counterFallback.reset()
            return result
        }

        let start = baseline.counters
        let seconds = now - baseline.time
        let speed = MetricFormat.netSpeed(previous: start, current: next, elapsed: seconds)
        result.downBytesPerSec = speed.down
        result.upBytesPerSec = speed.up
        if let measured = processDownload(from: start, to: next, at: now) {
            result.downBytesPerSec = measured
            accumulate(rate: measured, elapsed: seconds, into: &result.totalDown)
        } else {
            result.totalDown += next.received - min(start.received, next.received)
        }
        result.totalUp += next.sent - min(start.sent, next.sent)
        totalDown = result.totalDown
        totalUp = result.totalUp
        return result
    }

    private func processDownload(from start: NetworkCounters, to end: NetworkCounters, at now: TimeInterval) -> Double? {
        let action = counterFallback.observe(previous: start, current: end)
        guard action.sampleProcesses, let rows = processReader() else {
            if !action.useProcessDownload { processDeltaTracker.reset() }
            return nil
        }
        let usable = processDeltaTracker.hasBaseline(now: now) && action.useProcessDownload
        // Feed even the tentative sample so the next interval has a baseline.
        let deltas = processDeltaTracker.rates(from: rows, now: now)
        return usable ? deltas.reduce(0) { $0 + $1.bytesIn } : nil
    }

    private func accumulate(rate: Double, elapsed: TimeInterval, into total: inout UInt64) {
        let bytes = rate * elapsed
        guard bytes.isFinite, bytes > 0 else { return }
        guard bytes < Double(UInt64.max) else {
            total = UInt64.max
            return
        }
        let amount = UInt64(bytes.rounded(.down))
        let addition = total.addingReportingOverflow(amount)
        total = addition.overflow ? UInt64.max : addition.partialValue
    }

    /// Sums received/sent bytes across the physical interfaces via the routing
    /// socket (`NET_RT_IFLIST2`), which reports 64-bit counters in `if_data64` —
    /// unlike `getifaddrs`, whose 32-bit counters wrap and corrupt totals.
    static func readCounters() -> NetworkCounters? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else {
            return nil
        }

        var perInterface: [String: (received: UInt64, sent: UInt64)] = [:]
        buffer.withUnsafeBytes { bytes in
            var cursor = 0
            var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
            while length - cursor >= MemoryLayout<if_msghdr>.size {
                let header = bytes.loadUnaligned(fromByteOffset: cursor, as: if_msghdr.self)
                let size = Int(header.ifm_msglen)
                guard size > 0, size <= length - cursor else { break }
                defer { cursor += size }
                guard Int32(header.ifm_type) == RTM_IFINFO2,
                      length - cursor >= MemoryLayout<if_msghdr2>.size else { continue }
                let message = bytes.loadUnaligned(fromByteOffset: cursor, as: if_msghdr2.self)
                guard if_indextoname(UInt32(message.ifm_index), &name) != nil else { continue }
                let counters = message.ifm_data
                perInterface[String(cString: name)] = (counters.ifi_ibytes, counters.ifi_obytes)
            }
        }
        var result = NetworkCounters()
        result.interfaces = MetricFormat.countedNetworkInterfaces(Array(perInterface.keys),
                                                                  primaries: primaryInterfaces())
        for name in result.interfaces {
            guard let counters = perInterface[name] else { continue }
            result.received += counters.received
            result.sent += counters.sent
        }
        return result
    }

    private static let store = SCDynamicStoreCreate(nil, "com.yqsoftware.utilities.network-sampler" as CFString, nil, nil)

    /// The interfaces the system routes IPv4 and IPv6 through.
    private static func primaryInterfaces() -> [String] {
        guard let store else { return [] }
        return ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"].compactMap { key in
            (SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any])?["PrimaryInterface"] as? String
        }
    }
}
