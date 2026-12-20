// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Reworked process snapshots, ordering and action scheduling.
// Modified by YQ Software Solutions on 2026-12-20: isolate administrator fallback and recheck process identity.

import AppKit
import Darwin
import Foundation

/// One row of the live process list: either a single process, or - when
/// grouping is on - a responsible app with every helper process it owns
/// folded into it (`groupedCount > 1`).
struct KillProcessEntry: Identifiable, Equatable {
    let pid: pid_t
    let ppid: pid_t
    let name: String
    let path: String
    let cpuPercent: Double
    let memoryBytes: Double
    let isRegularApp: Bool
    let bundleURL: URL?
    let groupedCount: Int
    let isProtected: Bool
    /// Kernel start time in microseconds. A PID alone is reusable and is not a
    /// safe identity for a destructive action confirmed from an old row.
    let startedAt: UInt64?

    var id: pid_t { pid }
}

/// Lists every running process (via `ps`, the same source
/// `ProcessUsageService` uses for the resource breakdown) and kills,
/// force-kills, restarts, or tears down whole process trees. Backs both the
/// Kill Process settings page and its Command Bar rows, which share this
/// service's cache instead of shelling out twice.
final class KillProcessService: ObservableObject {
    static let shared = KillProcessService()

    enum SortBy: String {
        case cpu, memory, name, pid
    }

    private enum DirectKillResult {
        case killed, alreadyGone, needsAdmin, failed, stale
    }

    private struct KillTarget {
        let pid: pid_t
        let startedAt: UInt64
    }

    private struct AdminKillTarget {
        let target: KillTarget
        let startDescription: String
    }

    @Published private(set) var entries: [KillProcessEntry] = []
    @Published var query: String = ""
    @Published private(set) var sortBy: SortBy
    @Published private(set) var sortAscending: Bool
    @Published private(set) var groupRelated: Bool
    @Published private(set) var isRefreshing = false
    /// True once a `ps` snapshot has completed successfully at least once, so
    /// the view can tell "still loading for the first time" apart from
    /// "search matched nothing" - both look like an empty `entries` array
    /// otherwise.
    @Published private(set) var hasLoadedOnce = false

    // Refresh admission and publication both run on the main queue.
    private var lastRefresh: TimeInterval = 0
    private let cacheFreshSeconds: TimeInterval = 3

    private struct Restart {
        let pid: pid_t
        let url: URL
        let observer: NSObjectProtocol
    }
    private var pendingRestart: Restart?

    private init() {
        sortBy = SortBy(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.killProcessSortBy) ?? "cpu") ?? .cpu
        sortAscending = UserDefaults.standard.bool(forKey: DefaultsKey.killProcessSortAscending)
        groupRelated = UserDefaults.standard.bool(forKey: DefaultsKey.killProcessGroupRelated)
    }

    var sortedEntries: [KillProcessEntry] {
        // Select the column once. Equal metrics and names always use ascending PID.
        let ascending = sortAscending
        let metric: KeyPath<KillProcessEntry, Double>
        switch sortBy {
        case .name:
            return entries.sorted {
                KillProcessSupport.nameComesBefore($0.name, $1.name, lhsPID: $0.pid,
                                                    rhsPID: $1.pid, ascending: ascending)
            }
        case .pid:
            return entries.sorted { ascending ? $0.pid < $1.pid : $0.pid > $1.pid }
        case .memory: metric = \.memoryBytes
        case .cpu: metric = \.cpuPercent
        }
        return entries.sorted {
            KillProcessSupport.numberComesBefore($0[keyPath: metric], $1[keyPath: metric],
                                                  lhsPID: $0.pid, rhsPID: $1.pid, ascending: ascending)
        }
    }

    var filteredEntries: [KillProcessEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return sortedEntries }
        return sortedEntries.filter {
            $0.name.lowercased().contains(needle) || String($0.pid) == needle
        }
    }

    /// Column-header sorting: clicking the active column flips direction,
    /// clicking a different one switches to it at that column's natural
    /// default direction (highest-first for CPU/memory/PID, A-Z for name).
    func toggleSort(_ value: SortBy) {
        if sortBy == value {
            sortAscending.toggle()
        } else {
            sortBy = value
            sortAscending = value == .name
        }
        UserDefaults.standard.set(sortBy.rawValue, forKey: DefaultsKey.killProcessSortBy)
        UserDefaults.standard.set(sortAscending, forKey: DefaultsKey.killProcessSortAscending)
    }

    func setGroupRelated(_ value: Bool) {
        groupRelated = value
        UserDefaults.standard.set(value, forKey: DefaultsKey.killProcessGroupRelated)
        refresh(force: true)
    }

    /// Refreshes the process list off the main thread and republishes on the
    /// main thread. `force` bypasses the freshness cache, so a kill's
    /// reconciling refresh and an explicit tap of the refresh button always
    /// see the current state. `completion` always fires on the main thread,
    /// even when the cache was already fresh, so a caller that needs the
    /// current snapshot (the Command Bar's lazy load) can sequence off it
    /// instead of guessing at a delay.
    func refresh(force: Bool = false, completion: (() -> Void)? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.refresh(force: force, completion: completion) }
            return
        }

        if !force && ProcessInfo.processInfo.systemUptime - lastRefresh < cacheFreshSeconds {
            completion?()
            return
        }

        isRefreshing = true
        let grouped = groupRelated
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let snapshot = Self.snapshot(grouped: grouped)
            DispatchQueue.main.async { [weak self] in
                self?.publish(snapshot)
                completion?()
            }
        }
    }

    private func publish(_ snapshot: [KillProcessEntry]?) {
        // Keep the last good list through a failed read. Throttle retries too.
        if let snapshot {
            entries = snapshot
            hasLoadedOnce = true
        }
        isRefreshing = false
        lastRefresh = ProcessInfo.processInfo.systemUptime
    }

    // MARK: - Kill

    /// Resolve tree membership on the worker. A failed root identity check
    /// aborts the entire request before reading the descendant table.
    private enum Selection {
        case targets([KillTarget])
        case tree(KillTarget)

        func resolve() -> [KillTarget]? {
            switch self {
            case .targets(let targets):
                return targets
            case .tree(let root):
                guard KillProcessService.identityMatches(root) else { return nil }
                let children = KillProcessService.descendants(of: root.pid)
                var targets: [KillTarget] = []
                for pid in children where !KillProcessService.isProtected(pid: pid) {
                    if let child = KillProcessService.currentTarget(pid: pid) {
                        targets.append(child)
                    }
                }
                targets.reverse()
                targets.append(root)
                return targets
            }
        }
    }

    private func submit(_ selection: Selection, name: String, force: Bool,
                        completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let targets = selection.resolve() else { return }
            let removed = self.killBatch(targets, force: force, adminPromptProcessName: name)
            self.finishKill(removed: removed, completion: completion)
        }
    }

    func kill(_ entry: KillProcessEntry, force: Bool) {
        guard !entry.isProtected, let target = Self.target(for: entry) else { return }
        submit(.targets([target]), name: entry.name, force: force)
    }

    /// Kills a process identified by its pid, name, and kernel start time.
    /// This is the shared safe path for rows supplied by another feature.
    func kill(pid: pid_t,
              name: String,
              startedAt: UInt64,
              force: Bool,
              completion: (() -> Void)? = nil) {
        guard !Self.isProtected(pid: pid, name: name) else {
            completion?()
            return
        }
        let target = KillTarget(pid: pid, startedAt: startedAt)
        submit(.targets([target]), name: name, force: force, completion: completion)
    }

    func killAll(named name: String, force: Bool) {
        let targets = entries.compactMap { row -> KillTarget? in
            guard row.name == name, !row.isProtected else { return nil }
            return Self.target(for: row)
        }
        guard !targets.isEmpty else { return }
        submit(.targets(targets), name: name, force: force)
    }

    func killTree(_ entry: KillProcessEntry, force: Bool) {
        guard !entry.isProtected, let root = Self.target(for: entry) else { return }
        submit(.tree(root), name: entry.name, force: force)
    }

    /// Sends the direct-kill signal to every pid, then escalates every pid
    /// that came back EPERM through a single `AdminShell` prompt, so killing
    /// several processes owned by another user asks for the password once.
    private func killBatch(_ targets: [KillTarget],
                           force: Bool,
                           adminPromptProcessName: String) -> Set<pid_t> {
        var removed = Set<pid_t>()
        let pending = targets.compactMap { target -> AdminKillTarget? in
            guard !Self.isProtected(pid: target.pid), Self.identityMatches(target) else { return nil }
            switch Self.attemptDirectKill(target: target, force: force) {
            case .failed, .stale: return nil
            case .alreadyGone, .killed:
                removed.insert(target.pid)
                return nil
            case .needsAdmin:
                guard let start = Self.currentStartDescription(pid: target.pid),
                      Self.identityMatches(target) else { return nil }
                return AdminKillTarget(target: target, startDescription: start)
            }
        }
        if !pending.isEmpty {
            removed.formUnion(Self.requestAdminTermination(pending, force: force, name: adminPromptProcessName))
        }
        return removed
    }

    private static func requestAdminTermination(_ pending: [AdminKillTarget], force: Bool, name: String) -> Set<pid_t> {
        let flag = force ? "-9" : "-15"
        let commands = pending.map { item in
            let pid = item.target.pid
            let stamp = "$(LC_ALL=C /bin/ps -p \(pid) -o lstart= | /usr/bin/xargs)"
            return "if [ \"\(stamp)\" = '\(item.startDescription)' ]; then /bin/kill \(flag) \(pid); fi"
        }
        let format = FeatureStrings.killProcess(L10n.shared.language).adminPromptFormat
        let prompt = String(format: format, name)
        guard AdminShell.runSync(commands.joined(separator: "; "), prompt: prompt) else { return [] }
        return Set(pending.compactMap { identityMatches($0.target) ? nil : $0.target.pid })
    }

    private static func attemptDirectKill(target: KillTarget, force: Bool) -> DirectKillResult {
        guard identityMatches(target) else { return .stale }
        let application = NSRunningApplication(processIdentifier: target.pid).flatMap { app in
            !app.isTerminated && app.activationPolicy == .regular ? app : nil
        }
        let signal = force ? SIGKILL : SIGTERM

        // Resolving the application may have raced PID reuse. Revalidate
        // immediately before either route, and never signal a refusing GUI app.
        guard identityMatches(target) else { return .stale }
        if let application {
            let accepted = force ? application.forceTerminate() : application.terminate()
            return accepted ? .killed : .failed
        }
        guard Darwin.kill(target.pid, signal) != 0 else { return .killed }
        switch errno {
        case EPERM: return .needsAdmin
        case ESRCH: return .alreadyGone
        default: return .failed
        }
    }

    /// Removes killed rows immediately so the list feels responsive, then
    /// reconciles with a real `ps` snapshot shortly after - long enough for
    /// the kernel to have reaped the process, short enough nobody notices
    /// the wait.
    private func finishKill(removed: Set<pid_t>, completion: (() -> Void)? = nil) {
        DispatchQueue.main.async {
            if !removed.isEmpty {
                self.entries.removeAll { removed.contains($0.pid) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refresh(force: true)
            completion?()
        }
    }

    /// Every descendant of `pid`, walked in memory from a single `ps` parent
    /// table. The BFS used to run `pgrep -P` once per pid it had found, so
    /// tearing down a tree of a few hundred processes forked that many short
    /// lived helpers one after another - seconds of stalling while the list
    /// had already dropped the rows.
    ///
    /// A grandchild forked between this snapshot and the signal is missed;
    /// the per-pid `pgrep` walk raced the same way, and `killBatch` still
    /// re-checks every target's identity before it signals anything.
    private static func descendants(of pid: pid_t) -> [pid_t] {
        let listing = Shell.run("/bin/ps", ["-eo", "pid,ppid"])
        guard listing.status == 0 else { return [] }
        let parents: [(pid: pid_t, ppid: pid_t)] = listing.output
            .split(separator: "\n").dropFirst().compactMap { line in
                let columns = line.split(separator: " ", omittingEmptySubsequences: true)
                guard columns.count >= 2, let child = pid_t(columns[0]),
                      let parent = pid_t(columns[1]) else { return nil }
                return (child, parent)
            }
        return KillProcessSupport.descendants(of: pid, parents: parents)
    }

    // MARK: - Restart

    func canRestart(_ entry: KillProcessEntry) -> Bool {
        !entry.isProtected && entry.bundleURL != nil && entry.startedAt != nil
    }

    /// Terminates the app, waits for the real termination notification (not
    /// a fixed delay), then relaunches it - the same sequence
    /// `CommandBarService.restart` uses for its own restart row.
    func restart(_ entry: KillProcessEntry) {
        guard !entry.isProtected,
              let url = entry.bundleURL,
              let target = Self.target(for: entry) else { return }
        cancelPendingRestart()
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let request = self.pendingRestart,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier == request.pid else { return }
            self.cancelPendingRestart()
            NSWorkspace.shared.openApplication(at: request.url, configuration: NSWorkspace.OpenConfiguration()) {
                [weak self] _, _ in self?.refresh(force: true)
            }
        }
        pendingRestart = Restart(pid: entry.pid, url: url, observer: observer)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            switch Self.attemptDirectKill(target: target, force: false) {
            case .killed, .alreadyGone: return
            case .failed, .needsAdmin, .stale:
                DispatchQueue.main.async { [weak self] in self?.cancelPendingRestart() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            if self?.pendingRestart?.pid == entry.pid { self?.cancelPendingRestart() }
        }
    }

    private func cancelPendingRestart() {
        guard let request = pendingRestart else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(request.observer)
        pendingRestart = nil
    }

    // MARK: - Protected Processes

    static func isProtected(pid: pid_t, name: String = "", path: String = "") -> Bool {
        KillProcessSupport.isProtected(pid: pid, name: name, path: path)
    }

    static func startTime(for pid: pid_t) -> UInt64? {
        currentStartTime(pid: pid)
    }

    private static func target(for entry: KillProcessEntry) -> KillTarget? {
        guard let startedAt = entry.startedAt else { return nil }
        return KillTarget(pid: entry.pid, startedAt: startedAt)
    }

    private static func currentTarget(pid: pid_t) -> KillTarget? {
        currentStartTime(pid: pid).map { KillTarget(pid: pid, startedAt: $0) }
    }

    private static func identityMatches(_ target: KillTarget) -> Bool {
        currentStartTime(pid: target.pid) == target.startedAt
    }

    private static func currentStartTime(pid: pid_t,
                                         expectedParent: pid_t? = nil,
                                         expectedPath: String? = nil) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        if let expectedParent, expectedParent != pid_t(info.pbi_ppid) { return nil }
        // A bare process name is not a path to compare against the executable.
        if let path = expectedPath, path.contains("/"), executablePath(pid: pid) != path {
            return nil
        }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    private static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func currentStartDescription(pid: pid_t) -> String? {
        let result = Shell.run("/usr/bin/env", ["LC_ALL=C", "/bin/ps", "-p", String(pid),
                                                "-o", "lstart="])
        guard result.status == 0 else { return nil }
        return KillProcessSupport.normalizedStartDescription(result.output)
    }

    // MARK: - Snapshot

    /// Nil on a failed or clearly-wrong snapshot (a timed-out or non-zero
    /// `ps`, or zero rows parsed - never legitimately true on a running Mac),
    /// so a transient hiccup can be told apart from an actually-empty list.
    private static func snapshot(grouped: Bool) -> [KillProcessEntry]? {
        let result = Shell.run("/bin/ps", ["-eo", "pid,ppid,pcpu,rss,comm"])
        guard result.status == 0 else { return nil }
        let rows = parsePS(result.output)
        guard !rows.isEmpty else { return nil }
        return (grouped ? groupedByApp(rows) : rows).sorted { $0.cpuPercent > $1.cpuPercent }
    }

    /// Only the first four fields are space-delimited. The executable path
    /// occupies the remainder and can itself contain spaces.
    private struct Sample {
        let pid: pid_t
        let parent: pid_t
        let path: String
        let cpu: Double
        let bytes: Double

        init?(_ line: Substring) {
            let fields = line.split(separator: " ", maxSplits: 4)
            guard fields.count == 5, let process = pid_t(fields[0]), process > 0,
                  let parent = pid_t(fields[1]), let percent = Double(fields[2]) else { return nil }
            pid = process
            self.parent = parent
            cpu = percent
            bytes = (Double(fields[3]) ?? 0) * 1024
            path = fields[4].trimmingCharacters(in: .whitespaces)
        }
    }

    private static func parsePS(_ output: String) -> [KillProcessEntry] {
        output.split(separator: "\n").dropFirst().compactMap { line in
            guard let sample = Sample(line) else { return nil }
            let name = sample.path.contains("/") ? (sample.path as NSString).lastPathComponent : sample.path
            let app = NSRunningApplication(processIdentifier: sample.pid)
            let start = currentStartTime(pid: sample.pid, expectedParent: sample.parent, expectedPath: sample.path)
            return entry(pid: sample.pid, parent: sample.parent, name: name, path: sample.path,
                         cpu: sample.cpu, bytes: sample.bytes, count: 1, app: app, start: start)
        }
    }

    private static func entry(pid: pid_t, parent: pid_t, name: String, path: String,
                              cpu: Double, bytes: Double, count: Int,
                              app: NSRunningApplication?, start: UInt64?) -> KillProcessEntry {
        let protected = isProtected(pid: pid, name: name, path: path) || start == nil
        return KillProcessEntry(
            pid: pid, ppid: parent, name: ResponsibleProcess.displayName(pid: pid, fallback: name),
            path: path, cpuPercent: cpu, memoryBytes: bytes, isRegularApp: app?.activationPolicy == .regular,
            bundleURL: app?.bundleURL, groupedCount: count, isProtected: protected, startedAt: start)
    }

    /// Helpers may precede the owner. Retain only the owner's identity and
    /// running totals, so grouping never needs a second list of all helpers.
    private struct Group {
        var primary: KillProcessEntry?
        var cpu = 0.0
        var bytes = 0.0
        var count = 0

        mutating func include(_ row: KillProcessEntry, owner: pid_t) {
            if row.pid == owner && primary == nil { primary = row }
            cpu += row.cpuPercent
            bytes += row.memoryBytes
            count += 1
        }
    }

    private static func groupedByApp(_ rows: [KillProcessEntry]) -> [KillProcessEntry] {
        var groups = [pid_t: Group]()
        for row in rows {
            let owner = ResponsibleProcess.owner(of: row.pid)
            groups[owner, default: Group()].include(row, owner: owner)
        }
        return groups.values.compactMap { group in
            guard let owner = group.primary else { return nil }
            return entry(pid: owner.pid, parent: owner.ppid, name: owner.name, path: owner.path,
                         cpu: group.cpu, bytes: group.bytes, count: group.count,
                         app: NSRunningApplication(processIdentifier: owner.pid), start: owner.startedAt)
        }
    }
}
