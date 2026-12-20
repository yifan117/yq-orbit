// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: unify process sampling reservations and counter baselines.

import AppKit
import Foundation
import IOKit

/// One row of the per-app breakdown shown when a System stat is expanded.
struct ProcessUsage: Identifiable, Equatable {
    let pid: pid_t
    let name: String
    /// CPU/GPU/energy: percentage (0–100). Memory: bytes. Network: total bytes/s.
    let value: Double
    let networkDownBytesPerSec: Double?
    let networkUpBytesPerSec: Double?
    /// Kernel start time of the responsible process; a PID can be reused while this row is cached.
    let startedAt: UInt64?

    var id: pid_t { pid }

    init(pid: pid_t,
         name: String,
         value: Double,
         networkDownBytesPerSec: Double? = nil,
         networkUpBytesPerSec: Double? = nil,
         startedAt: UInt64? = nil) {
        self.pid = pid
        self.name = name
        self.value = value
        self.networkDownBytesPerSec = networkDownBytesPerSec
        self.networkUpBytesPerSec = networkUpBytesPerSec
        self.startedAt = startedAt
    }
}

/// Answers "which apps are eating this resource?" for the panel's System
/// section. CPU and GPU come from cumulative per-process counters sampled as
/// deltas; memory uses `ps` to rank candidates before reading kernel footprint.
/// Helper processes are consolidated under the app responsible for them, so one
/// app shows up once instead of as a pile of helper rows.
final class ProcessUsageService {
    static let shared = ProcessUsageService()

    private struct CachedRows {
        var rows: [ProcessUsage]
        var updatedAt: TimeInterval
    }

    private let cacheLock = NSLock()
    private let cacheFreshSeconds: TimeInterval = 5
    private let memoryCacheFreshSeconds: TimeInterval = 8
    private let staleCacheSeconds: TimeInterval = 18
    private let maximumCachedRows = 60
    // All snapshots and sampling reservations are protected by cacheLock.
    // Network uses a renewable lease instead of a synchronous reservation.
    private var snapshots: [BreakdownKind: CachedRows] = [:]
    private var sampling: Set<BreakdownKind> = []
    private var networkLoading = false
    private var networkLeaseExpiresAt: TimeInterval = 0
    private var networkDeltaTracker = NetworkProcessDeltaTracker()
    private let networkSamplerLock = NSLock()
    private var networkSamplerRunning = false
    private var networkSamplerGeneration = 0

    private init() {}

    func cachedTop(_ kind: BreakdownKind, limit: Int, maxAge: TimeInterval = 18) -> [ProcessUsage]? {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return limitedRows(snapshots[kind], limit: limit, now: now, maxAge: maxAge)
    }

    func top(_ kind: BreakdownKind,
             limit: Int,
             sampleInterval: TimeInterval = 2,
             cpuPercentage: Double? = nil,
             gpuPercentage: Double? = nil) -> [ProcessUsage] {
        switch kind {
        case .cpu:
            return topCPU(limit: limit,
                          sampleInterval: sampleInterval,
                          aggregatePercentage: cpuPercentage)
        case .gpu:
            return topGPU(limit: limit,
                          sampleInterval: sampleInterval,
                          aggregatePercentage: gpuPercentage)
        case .memory: return topMemory(limit: limit)
        case .energy:
            return topEnergy(limit: limit,
                             sampleInterval: sampleInterval,
                             cpuPercentage: cpuPercentage,
                             gpuPercentage: gpuPercentage)
        case .network: return topNetwork(limit: limit)
        }
    }

    func clearCachedRows() {
        cacheLock.lock()
        snapshots.removeAll()
        cacheLock.unlock()
    }

    func startNetworkMonitoring() {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        networkLeaseExpiresAt = NetworkProcessSamplingPolicy.renewedLease(now: now)
        if snapshots[.network]?.rows.isEmpty ?? true {
            networkLoading = true
        }
        cacheLock.unlock()
        startNetworkSampler()
    }

    func stopNetworkMonitoring(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        if force {
            networkLeaseExpiresAt = 0
            networkLoading = false
            networkDeltaTracker.reset()
        } else {
            networkLeaseExpiresAt = NetworkProcessSamplingPolicy.shortenedLease(
                currentExpiresAt: networkLeaseExpiresAt,
                now: now
            )
        }
        cacheLock.unlock()
        if force {
            stopNetworkSampler()
        }
    }

    var networkMonitoringIsWarmingUp: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let hasCachedRows = snapshots[.network]?.rows.isEmpty == false
        return networkMonitoringActive(now: now) && networkLoading && !hasCachedRows
    }

    func canActivate(_ row: ProcessUsage) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: row.pid),
              app.activationPolicy == .regular,
              !app.isTerminated
        else { return false }
        return true
    }

    /// CPU/GPU rows may be named "pid N"; check the executable as well as the
    /// cached process identity before offering a destructive action.
    func canForceQuit(_ row: ProcessUsage) -> Bool {
        guard AppFeature.killProcess.isAvailable,
              let startedAt = row.startedAt,
              KillProcessService.startTime(for: row.pid) == startedAt,
              let executable = Self.executableName(row.pid) else { return false }
        return !KillProcessSupport.isProtected(pid: row.pid, name: executable)
            && !KillProcessSupport.isProtected(pid: row.pid, name: row.name)
    }

    func confirmForceQuit(_ row: ProcessUsage, inNotch: Bool) {
        guard canForceQuit(row), let startedAt = row.startedAt else { return }
        let strings = FeatureStrings.killProcess(L10n.shared.language)
        let title = String(format: strings.confirmForceKillFormat, row.name)
        let cancel = L10n.shared.s.uninstallerCancel
        if inNotch {
            DispatchQueue.main.async { [weak self] in
                guard NSAlert.confirmAboveIsland(title, message: "", action: strings.forceKillButton,
                                                 destructive: true, cancel: cancel) else { return }
                self?.forceQuit(row, startedAt: startedAt)
            }
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.addButton(withTitle: strings.forceKillButton).hasDestructiveAction = true
        // Escape cancels in every language, as in the island's confirmation.
        alert.addButton(withTitle: cancel).keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        forceQuit(row, startedAt: startedAt)
    }

    private func forceQuit(_ row: ProcessUsage, startedAt: UInt64) {
        guard canForceQuit(row) else { return }
        KillProcessService.shared.kill(pid: row.pid, name: row.name, startedAt: startedAt, force: true)
    }

    private static func executableName(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    func activate(_ row: ProcessUsage) {
        guard canActivate(row),
              let app = NSRunningApplication(processIdentifier: row.pid)
        else { return }
        ActivationHandoff.yield(to: app)
        if !app.activate(from: NSRunningApplication.current, options: []) {
            app.activate(options: [])
        }
    }

    // MARK: - Energy

    /// macOS does not expose Activity Monitor's Energy Impact as a `ps` column.
    /// For the live battery list, combine the current CPU and GPU app shares and
    /// keep only rows that are meaningfully active right now.
    func topEnergy(limit: Int = 5,
                   sampleInterval: TimeInterval = 2,
                   cpuPercentage: Double? = nil,
                   gpuPercentage: Double? = nil) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        return refresh(.energy, limit: limit, now: now, freshness: max(0.5, sampleInterval * 0.8)) {
            let count = max(12, 3 * limit)
            let cpu = topCPU(limit: count, sampleInterval: sampleInterval, aggregatePercentage: cpuPercentage)
            let gpu = topGPU(limit: count, sampleInterval: sampleInterval, aggregatePercentage: gpuPercentage)
            return Self.energyRows(cpu: cpu, gpu: gpu)
        }
    }

    private static func energyRows(cpu: [ProcessUsage], gpu: [ProcessUsage]) -> [ProcessUsage] {
        let groups = Dictionary(grouping: cpu + gpu, by: \.pid)
        // Rank by uncapped work. Only the displayed percentage is bounded.
        let active = groups.compactMap { pid, contributions -> ProcessUsage? in
            let work = contributions.reduce(0.0) { $0 + $1.value }
            guard work >= 2, let last = contributions.last else { return nil }
            let display = contributions.first { !$0.name.hasPrefix("pid ") } ?? last
            let consistent = contributions.allSatisfy { $0.startedAt == last.startedAt }
            return ProcessUsage(pid: pid, name: display.name, value: work,
                                startedAt: consistent ? last.startedAt : nil)
        }
        return active.sorted { $0.value > $1.value }.map {
            ProcessUsage(pid: $0.pid, name: $0.name, value: MetricFormat.boundedPercentage($0.value),
                         startedAt: $0.startedAt)
        }
    }

    // MARK: - Network

    func topNetwork(limit: Int = 5) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        let monitoring = networkMonitoringActive(now: now)
        if monitoring {
            networkLeaseExpiresAt = NetworkProcessSamplingPolicy.renewedLease(now: now)
        }
        if let cached = limitedRows(snapshots[.network], limit: limit, now: now, maxAge: monitoring ? staleCacheSeconds : cacheFreshSeconds) {
            cacheLock.unlock()
            return cached
        }
        if monitoring {
            networkLoading = true
            cacheLock.unlock()
            startNetworkSampler()
            return []
        }
        cacheLock.unlock()
        return []
    }

    private func startNetworkSampler() {
        networkSamplerLock.lock()
        guard !networkSamplerRunning else {
            networkSamplerLock.unlock()
            return
        }
        networkSamplerRunning = true
        networkSamplerGeneration &+= 1
        let generation = networkSamplerGeneration
        networkSamplerLock.unlock()
        scheduleNetworkSample(generation: generation, delay: 0)
    }

    private func stopNetworkSampler() {
        networkSamplerLock.lock()
        networkSamplerRunning = false
        networkSamplerGeneration &+= 1
        networkSamplerLock.unlock()
    }

    private func scheduleNetworkSample(generation: Int, delay: TimeInterval) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.networkSamplerIsCurrent(generation) else { return }
            guard self.networkLeaseIsCurrent() else {
                self.stopNetworkSampler()
                return
            }
            let sampleStartedAt: UInt64? = AppFeature.killProcess.isAvailable ? mach_absolute_time() : nil
            let samples = NetworkProcessSupport.currentActivitySamples()
            guard self.networkSamplerIsCurrent(generation) else { return }
            guard self.networkLeaseIsCurrent() else {
                self.stopNetworkSampler()
                return
            }
            self.publishNetworkSamples(samples, sampleStartedAt: sampleStartedAt)
            guard self.networkLeaseIsCurrent() else {
                self.stopNetworkSampler()
                return
            }
            self.scheduleNetworkSample(generation: generation,
                                       delay: NetworkProcessSamplingPolicy.sampleInterval)
        }
    }

    private func networkSamplerIsCurrent(_ generation: Int) -> Bool {
        networkSamplerLock.lock()
        let current = networkSamplerRunning && networkSamplerGeneration == generation
        networkSamplerLock.unlock()
        return current
    }

    private func networkLeaseIsCurrent() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        let current = networkMonitoringActive(now: now)
        if !current {
            networkLoading = false
            networkDeltaTracker.reset()
        }
        cacheLock.unlock()
        return current
    }

    private func publishNetworkSamples(_ samples: [NetworkProcessSample], sampleStartedAt: UInt64?) {
        let now = ProcessInfo.processInfo.systemUptime
        cacheLock.lock()
        // A priming sample only records the baseline and yields no rates; keep
        // the warming-up state until a real delta exists, or the UI would show
        // "no activity" for the first ~5 s even during a heavy download.
        let hadBaseline = networkDeltaTracker.hasBaseline(now: now)
        let rateSamples = networkDeltaTracker.rates(from: samples, now: now)
        if hadBaseline {
            networkLoading = false
        }
        cacheLock.unlock()

        let rows = groupedNetworkByApp(rateSamples, sampleStartedAt: sampleStartedAt)

        cacheLock.lock()
        if rows.isEmpty,
           let cache = snapshots[.network],
           !cache.rows.isEmpty,
           now - cache.updatedAt <= cacheFreshSeconds {
            cacheLock.unlock()
            return
        }
        snapshots[.network] = cachedRows(from: rows)
        cacheLock.unlock()
    }

    private func networkMonitoringActive(now: TimeInterval) -> Bool {
        NetworkProcessSamplingPolicy.leaseIsActive(expiresAt: networkLeaseExpiresAt,
                                                   now: now)
    }

    // MARK: - CPU

    private struct Baseline<Counter> {
        let time: TimeInterval
        let values: [pid_t: Counter]
    }

    private var cpuBaseline: Baseline<UInt64>?
    private var gpuBaseline: Baseline<Double>?

    func topCPU(limit: Int = 5,
                sampleInterval: TimeInterval = 2,
                aggregatePercentage: Double? = nil) -> [ProcessUsage] {
        counterRows(.cpu, baseline: \.cpuBaseline, limit: limit, interval: sampleInterval,
                    aggregate: aggregatePercentage, read: Self.cpuTimePerPid) { elapsed in
            let cores = ProcessInfo.processInfo.activeProcessorCount
            return { before, after in
                let share = MetricFormat.processCPUPercentage(previousNanoseconds: before,
                                                               currentNanoseconds: after,
                                                               elapsed: elapsed, processorCount: cores)
                return share >= 0.01 ? share : nil
            }
        }
    }

    /// Both cumulative sources prime on the first sample and after long gaps.
    /// The reservation spans the read and grouping, but the lock spans neither.
    private func counterRows<T>(_ kind: BreakdownKind,
                                baseline: ReferenceWritableKeyPath<ProcessUsageService, Baseline<T>?>,
                                limit: Int, interval: TimeInterval, aggregate: Double?,
                                read: () -> [pid_t: T],
                                percentage: (TimeInterval) -> (T, T) -> Double?) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        let minimum = max(0.5, interval * 0.8)
        return refresh(kind, limit: limit, now: now, tooSoon: {
            guard let last = self[keyPath: baseline] else { return false }
            return now - last.time < minimum
        }) {
            let cutoff = AppFeature.killProcess.isAvailable ? mach_absolute_time() : nil
            let values = read()
            let prior = cacheLock.withLock {
                let saved = self[keyPath: baseline]
                self[keyPath: baseline] = Baseline(time: now, values: values)
                return saved
            }
            guard let prior, now > prior.time, now - prior.time < max(30, interval * 4) else { return nil }
            let share = percentage(now - prior.time)
            let rows = values.compactMap { pid, value -> ProcessUsage? in
                guard let old = prior.values[pid], let usage = share(old, value) else { return nil }
                return ProcessUsage(pid: pid, name: "pid \(pid)", value: usage)
            }
            return reconciledUsageRows(groupedByApp(rows, sampleStartedAt: cutoff),
                                       aggregatePercentage: aggregate)
        }
    }

    /// Cumulative user + system CPU nanoseconds for every process visible to
    /// libproc. Deltas over the monitor interval avoid `ps`'s separate average.
    private static func cpuTimePerPid() -> [pid_t: UInt64] {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS else { return [:] }
        let estimatedCount = max(1, Int(proc_listallpids(nil, 0)))
        var pids = [pid_t](repeating: 0, count: estimatedCount + 32)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [:] }

        var perPid: [pid_t: UInt64] = [:]
        perPid.reserveCapacity(Int(count))
        for pid in pids.prefix(min(Int(count), pids.count)) where pid > 0 {
            var info = rusage_info_current()
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
                }
            }
            guard status == 0 else { continue }
            let total = info.ri_user_time.addingReportingOverflow(info.ri_system_time)
            guard !total.overflow,
                  let nanoseconds = MetricFormat.machTimeNanoseconds(
                      total.partialValue,
                      numerator: timebase.numer,
                      denominator: timebase.denom
                  ) else { continue }
            perPid[pid] = nanoseconds
        }
        return perPid
    }

    // MARK: - Memory

    func topMemory(limit: Int = 5) -> [ProcessUsage] {
        let now = ProcessInfo.processInfo.systemUptime
        return refresh(.memory, limit: limit, now: now, freshness: memoryCacheFreshSeconds) {
            let cutoff = AppFeature.killProcess.isAvailable ? mach_absolute_time() : nil
            let result = Shell.run("/bin/ps", ["-Aceo", "pid,rss,comm", "-m"])
            guard result.status == 0 else { return nil }
            // Rank by RSS but prefer physical footprint to avoid counting shared
            // and purgeable pages in each process (issue #174).
            let candidates = parsePS(result.output, maxRows: rawProcessRowLimit(for: limit)) {
                (Double($0) ?? 0) * 1024
            }
            let measured = candidates.map { row in
                ProcessUsage(pid: row.pid, name: row.name,
                             value: Self.physicalFootprint(of: row.pid) ?? row.value)
            }
            return groupedByApp(measured, sampleStartedAt: cutoff)
        }
    }

    /// The kernel's physical memory footprint of a process, readable for any
    /// process without special privileges. Returns nil when the process died
    /// between the ps snapshot and this call.
    private static func physicalFootprint(of pid: pid_t) -> Double? {
        var info = rusage_info_current()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        guard status == 0, info.ri_phys_footprint > 0 else { return nil }
        return Double(info.ri_phys_footprint)
    }

    /// Lines look like "  437  12.5 WindowServer" (value column varies).
    private func parsePS(_ output: String, maxRows: Int, transform: (String) -> Double) -> [ProcessUsage] {
        var rows: [ProcessUsage] = []
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard columns.count == 3, let pid = pid_t(columns[0]) else { continue }
            let value = transform(String(columns[1]))
            guard value > 0 else { continue }
            rows.append(ProcessUsage(pid: pid,
                                     name: String(columns[2]).trimmingCharacters(in: .whitespaces),
                                     value: value))
            if rows.count >= maxRows { break }
        }
        return rows
    }

    private func rawProcessRowLimit(for limit: Int) -> Int {
        max(limit * 10, 120)
    }

    // MARK: - Consolidation

    /// Sums per-process values under each process's responsible app and keeps
    /// the heaviest `limit` rows. The row's pid becomes the responsible pid,
    /// so the app's proper name and icon are shown.
    private func groupedByApp(_ rows: [ProcessUsage], sampleStartedAt: UInt64?) -> [ProcessUsage] {
        var totals: [pid_t: Double] = [:]
        var fallbackNames: [pid_t: String] = [:]
        var unsafeOwners: Set<pid_t> = []
        let identityCutoff = AppFeature.killProcess.isAvailable ? sampleStartedAt : nil

        for row in rows {
            let owner = ResponsibleProcess.owner(of: row.pid)
            if let identityCutoff, !Self.processExisted(row.pid, before: identityCutoff) {
                unsafeOwners.insert(owner)
            }
            totals[owner, default: 0] += row.value
            if fallbackNames[owner] == nil {
                fallbackNames[owner] = row.name
            }
        }

        let grouped = totals
            .sorted { $0.value > $1.value }
            .map { owner, value in
                ProcessUsage(pid: owner,
                             name: ResponsibleProcess.displayName(pid: owner,
                                                                  fallback: fallbackNames[owner] ?? "pid \(owner)"),
                             value: value)
            }
        return withForceQuitIdentity(grouped, sampleStartedAt: identityCutoff, unsafeOwners: unsafeOwners)
    }

    private func reconciledUsageRows(_ rows: [ProcessUsage],
                                     aggregatePercentage: Double?) -> [ProcessUsage] {
        let sampledTotal = rows.reduce(0) { $0 + $1.value }
        let scale = MetricFormat.processReconciliationScale(sampledTotal: sampledTotal,
                                                             aggregatePercentage: aggregatePercentage)
        return rows.map { row in
            ProcessUsage(pid: row.pid,
                         name: row.name,
                         value: MetricFormat.boundedPercentage(row.value * scale),
                         startedAt: row.startedAt)
        }
    }

    private func groupedNetworkByApp(_ samples: [NetworkProcessSample], sampleStartedAt: UInt64?) -> [ProcessUsage] {
        var totals: [pid_t: (down: Double, up: Double)] = [:]
        var fallbackNames: [pid_t: String] = [:]
        var unsafeOwners: Set<pid_t> = []
        let identityCutoff = AppFeature.killProcess.isAvailable ? sampleStartedAt : nil

        for sample in samples {
            let owner = ResponsibleProcess.owner(of: sample.pid)
            if let identityCutoff, !Self.processExisted(sample.pid, before: identityCutoff) {
                unsafeOwners.insert(owner)
            }
            var total = totals[owner] ?? (0, 0)
            total.down += sample.bytesIn
            total.up += sample.bytesOut
            totals[owner] = total
            if fallbackNames[owner] == nil {
                fallbackNames[owner] = sample.name
            }
        }

        let grouped = totals
            .map { owner, value in
                ProcessUsage(pid: owner,
                             name: ResponsibleProcess.displayName(pid: owner,
                                                                  fallback: fallbackNames[owner] ?? "pid \(owner)"),
                             value: value.down + value.up,
                             networkDownBytesPerSec: value.down,
                             networkUpBytesPerSec: value.up)
            }
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
        return withForceQuitIdentity(grouped, sampleStartedAt: identityCutoff, unsafeOwners: unsafeOwners)
    }

    /// Bind only processes that existed before sampling began. A new process
    /// holding a sampled PID must never supply the cached row's kill identity.
    private func withForceQuitIdentity(_ rows: [ProcessUsage],
                                       sampleStartedAt: UInt64?,
                                       unsafeOwners: Set<pid_t>) -> [ProcessUsage] {
        guard AppFeature.killProcess.isAvailable, let sampleStartedAt else { return rows }
        return rows.enumerated().map { index, row in
            guard index < maximumCachedRows, !unsafeOwners.contains(row.pid),
                  let startedAt = KillProcessService.startTime(for: row.pid),
                  Self.processExisted(row.pid, before: sampleStartedAt) else { return row }
            return ProcessUsage(pid: row.pid, name: row.name, value: row.value,
                                networkDownBytesPerSec: row.networkDownBytesPerSec,
                                networkUpBytesPerSec: row.networkUpBytesPerSec,
                                startedAt: startedAt)
        }
    }

    /// Kernel boot-relative time avoids wall-clock changes during a sample.
    private static func processExisted(_ pid: pid_t, before sampleStartedAt: UInt64) -> Bool {
        var info = rusage_info_current()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        return status == 0 && info.ri_proc_start_abstime > 0
            && info.ri_proc_start_abstime <= sampleStartedAt
    }

    // MARK: - GPU

    func topGPU(limit: Int = 5,
                sampleInterval: TimeInterval = 2,
                aggregatePercentage: Double? = nil) -> [ProcessUsage] {
        counterRows(.gpu, baseline: \.gpuBaseline, limit: limit, interval: sampleInterval,
                    aggregate: aggregatePercentage, read: Self.gpuTimePerPid) { elapsed in
            let duration = elapsed * 1_000_000_000
            return { before, after in
                guard after > before else { return nil }
                let share = (after - before) / duration * 100
                return share >= 0.05 ? min(share, 100) : nil
            }
        }
    }

    /// A failed or priming read may serve stale data. A successful empty
    /// sample must replace it. Clearing the cache leaves reservations intact.
    private func refresh(_ kind: BreakdownKind, limit: Int, now: TimeInterval,
                         freshness: TimeInterval? = nil, tooSoon: () -> Bool = { false },
                         load: () -> [ProcessUsage]?) -> [ProcessUsage] {
        let hit = cacheLock.withLock { () -> [ProcessUsage]? in
            let old = snapshots[kind]
            if let freshness, let rows = limitedRows(old, limit: limit, now: now, maxAge: freshness) {
                return rows
            }
            if tooSoon() || !sampling.insert(kind).inserted {
                return limitedRows(old, limit: limit, now: now, maxAge: staleCacheSeconds) ?? []
            }
            return nil
        }
        if let hit { return hit }

        let result = load()
        return cacheLock.withLock {
            sampling.remove(kind)
            guard let result else {
                return limitedRows(snapshots[kind], limit: limit, now: ProcessInfo.processInfo.systemUptime,
                                   maxAge: staleCacheSeconds) ?? []
            }
            snapshots[kind] = cachedRows(from: result)
            return Array(result.prefix(limit))
        }
    }

    private func cachedRows(from rows: [ProcessUsage]) -> CachedRows {
        CachedRows(rows: Array(rows.prefix(maximumCachedRows)),
                   updatedAt: ProcessInfo.processInfo.systemUptime)
    }

    private func limitedRows(_ cache: CachedRows?, limit: Int, now: TimeInterval, maxAge: TimeInterval) -> [ProcessUsage]? {
        guard let cache, now - cache.updatedAt <= maxAge else { return nil }
        return Array(cache.rows.prefix(limit))
    }

    /// Walks the accelerator's user clients and sums `accumulatedGPUTime`
    /// (nanoseconds of GPU work since the context was created) per process.
    private static func gpuTimePerPid() -> [pid_t: Double] {
        var perPid: [pid_t: Double] = [:]

        var accelIterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("IOAccelerator"),
                                           &accelIterator) == kIOReturnSuccess else { return perPid }
        defer { IOObjectRelease(accelIterator) }

        var accelerator = IOIteratorNext(accelIterator)
        while accelerator != 0 {
            defer {
                IOObjectRelease(accelerator)
                accelerator = IOIteratorNext(accelIterator)
            }

            var clients = io_iterator_t()
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == kIOReturnSuccess
            else { continue }
            defer { IOObjectRelease(clients) }

            var client = IOIteratorNext(clients)
            while client != 0 {
                defer {
                    IOObjectRelease(client)
                    client = IOIteratorNext(clients)
                }

                guard let creatorRef = IORegistryEntryCreateCFProperty(
                          client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0),
                      let creator = creatorRef.takeRetainedValue() as? String,
                      let pid = Self.pid(fromCreator: creator)
                else { continue }

                guard let usageRef = IORegistryEntryCreateCFProperty(
                          client, "AppUsage" as CFString, kCFAllocatorDefault, 0),
                      let usage = usageRef.takeRetainedValue() as? [[String: Any]]
                else { continue }

                for entry in usage {
                    if let time = entry["accumulatedGPUTime"] as? Double {
                        perPid[pid, default: 0] += time
                    } else if let time = entry["accumulatedGPUTime"] as? Int64 {
                        perPid[pid, default: 0] += Double(time)
                    }
                }
            }
        }
        return perPid
    }

    /// "pid 437, WindowServer" → 437
    private static func pid(fromCreator creator: String) -> pid_t? {
        guard creator.hasPrefix("pid ") else { return nil }
        let digits = creator.dropFirst(4).prefix { $0.isNumber }
        return pid_t(digits)
    }

}
