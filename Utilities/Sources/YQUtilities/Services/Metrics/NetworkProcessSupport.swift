// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: track nettop snapshots and streaming section phases.

import Darwin
import Foundation

struct NetworkProcessSample: Equatable {
    let pid: pid_t
    let name: String
    let bytesIn: Double
    let bytesOut: Double
}

enum NetworkProcessSupport {
    static let nettopArguments = [
        "-P", "-d", "-x",
        "-J", "bytes_in,bytes_out",
        "-L", "1",
        "-s", "1",
    ]
    static let externalNettopArguments = [
        "-P", "-d", "-x",
        "-t", "external",
        "-J", "bytes_in,bytes_out",
        "-L", "1",
        "-s", "1",
    ]

    static func currentActivitySamples(timeout: TimeInterval = 5.5) -> [NetworkProcessSample] {
        currentActivitySamples(arguments: nettopArguments, timeout: timeout) ?? []
    }

    /// Uses socket-flow counters instead of interface counters. This stays idle
    /// unless NetworkSampler detects that macOS stopped reporting inbound bytes.
    static func currentExternalActivitySamples(timeout: TimeInterval = 1) -> [NetworkProcessSample]? {
        currentActivitySamples(arguments: externalNettopArguments, timeout: timeout)
    }

    private static func currentActivitySamples(arguments: [String],
                                               timeout: TimeInterval) -> [NetworkProcessSample]? {
        let result = BoundedProcessRunner.run("/usr/bin/nettop", arguments,
                                              timeout: timeout,
                                              maxOutputBytes: 4 * 1024 * 1024)
        guard !result.timedOut, result.status == 0, !result.output.isEmpty else { return nil }
        let output = String(decoding: result.output, as: UTF8.self)
        return parseNettopCSV(output)
    }

    /// Parses CSV output from nettop logging mode. The last section is returned,
    /// whether the command produced one cumulative section or multiple sections.
    static func parseNettopCSV(_ output: String) -> [NetworkProcessSample] {
        // Reading backwards skips older sections without decoding their
        // process names or retaining their counters.
        var newest = [NetworkProcessSample]()
        for line in output.split(separator: "\n").reversed() {
            let fields = csvColumns(in: String(line))
            if fields.first == "time" { break }
            if let row = sample(fromCSVColumns: fields) { newest.append(row) }
        }
        return newest.reversed()
    }

    static func sample(fromCSVLine line: String) -> NetworkProcessSample? {
        sample(fromCSVColumns: csvColumns(in: line))
    }

    static func csvColumns(in line: String) -> [String] {
        line.split(separator: ",", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func sample(fromCSVColumns columns: [String]) -> NetworkProcessSample? {
        guard columns.count >= 4,
              columns[0] != "time",
              let process = processNameAndPID(from: columns[1]) else { return nil }
        let bytesIn = Double(columns[2]) ?? 0
        let bytesOut = Double(columns[3]) ?? 0
        guard bytesIn > 0 || bytesOut > 0 else { return nil }
        return NetworkProcessSample(pid: process.pid,
                                    name: process.name,
                                    bytesIn: bytesIn,
                                    bytesOut: bytesOut)
    }

    private static func processNameAndPID(from raw: String) -> (name: String, pid: pid_t)? {
        guard let dot = raw.lastIndex(of: ".") else { return nil }
        let namePart = raw[..<dot]
        let pidPart = raw[raw.index(after: dot)...]
        guard let pid = pid_t(String(pidPart)) else { return nil }
        let name = String(namePart).trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? "pid \(pid)" : name, pid)
    }
}

enum NetworkProcessSamplingPolicy {
    static let leaseDuration: TimeInterval = 12
    static let stopGrace: TimeInterval = 4
    static let sampleInterval: TimeInterval = 5
    static let maxDeltaGap: TimeInterval = 30

    static func renewedLease(now: TimeInterval) -> TimeInterval {
        now + leaseDuration
    }

    static func shortenedLease(currentExpiresAt: TimeInterval,
                               now: TimeInterval) -> TimeInterval {
        min(currentExpiresAt, now + stopGrace)
    }

    static func leaseIsActive(expiresAt: TimeInterval,
                              now: TimeInterval) -> Bool {
        expiresAt > now
    }
}

struct NetworkProcessDeltaTracker {
    private struct Snapshot {
        let time: TimeInterval
        var byPID: [pid_t: NetworkProcessSample]
    }

    private let maxGap: TimeInterval
    private var snapshot: Snapshot?

    init(maxGap: TimeInterval = NetworkProcessSamplingPolicy.maxDeltaGap) {
        self.maxGap = maxGap
    }

    func hasBaseline(now: TimeInterval) -> Bool {
        guard let snapshot else { return false }
        return now > snapshot.time && now - snapshot.time <= maxGap
    }

    mutating func rates(from samples: [NetworkProcessSample],
                        now: TimeInterval) -> [NetworkProcessSample] {
        let prior = hasBaseline(now: now) ? snapshot : nil
        var next = Snapshot(time: now, byPID: [:])
        next.byPID.reserveCapacity(samples.count)
        var result: [NetworkProcessSample] = []
        for current in samples {
            next.byPID[current.pid] = current
            guard let prior, let old = prior.byPID[current.pid] else { continue }
            let elapsed = now - prior.time
            func delta(_ a: Double, _ b: Double) -> Double {
                b >= a ? (b - a) / elapsed : 0
            }
            let down = delta(old.bytesIn, current.bytesIn)
            let up = delta(old.bytesOut, current.bytesOut)
            if down > 0 || up > 0 {
                result.append(NetworkProcessSample(pid: current.pid, name: current.name,
                                                   bytesIn: down, bytesOut: up))
            }
        }
        snapshot = next
        return result
    }

    mutating func reset() { snapshot = nil }
}

struct NetworkProcessDeltaStreamParser {
    private enum Phase { case awaitingHeader, cumulative, deltas }
    private var phase = Phase.awaitingHeader
    private var rows: [NetworkProcessSample] = []

    mutating func consumeCSVLine(_ line: String) -> [NetworkProcessSample]? {
        let fields = NetworkProcessSupport.csvColumns(in: line)
        if fields.first != "time" {
            if phase == .deltas, let row = NetworkProcessSupport.sample(fromCSVColumns: fields) {
                rows.append(row)
            }
            return nil
        }
        switch phase {
        case .awaitingHeader: phase = .cumulative
        case .cumulative: phase = .deltas
        case .deltas:
            defer { rows = [] }
            return rows
        }
        return nil
    }

    mutating func reset() { self = Self() }
}
