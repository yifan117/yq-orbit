// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Darwin
import Foundation

final class PortManagerService: ObservableObject {
    static let shared = PortManagerService()
    @Published private(set) var entries: [PortManagerEntry] = []
    @Published var query = ""
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasLoadedOnce = false
    @Published private(set) var refreshFailed = false

    var filteredEntries: [PortManagerEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter { "\($0.port) \($0.processName) \($0.pid) \($0.address)".lowercased().contains(q) }
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshFailed = false
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.snapshot()
            DispatchQueue.main.async {
                if let result {
                    self.entries = result
                    self.hasLoadedOnce = true
                }
                self.refreshFailed = result == nil
                self.isRefreshing = false
            }
        }
    }

    func terminate(_ entry: PortManagerEntry, force: Bool) {
        guard AppFeature.killProcess.isAvailable, let startedAt = entry.startedAt else { return }
        KillProcessService.shared.kill(pid: entry.pid,
                                       name: entry.processName,
                                       startedAt: startedAt,
                                       force: force) { [weak self] in
            self?.refresh()
        }
    }

    private static func startTimes() -> [pid_t: UInt64] {
        let capacity = max(Int(proc_listallpids(nil, 0)), 1) + 32
        var storage = Array(repeating: pid_t(0), count: capacity)
        let reported = storage.withUnsafeMutableBytes {
            Int(proc_listallpids($0.baseAddress, Int32($0.count)))
        }
        guard reported > 0 else { return [:] }
        return storage.prefix(reported).reduce(into: [:]) { table, pid in
            if pid > 0 { table[pid] = KillProcessService.startTime(for: pid) }
        }
    }

    private static func snapshot() -> [PortManagerEntry]? {
        let before = startTimes()
        let listing = Shell.run("/usr/sbin/lsof", PortManagerSupport.lsofArguments)
        // Warnings and an empty listing can both return a positive status.
        guard listing.status >= 0 else { return nil }
        var rows = PortManagerSupport.parseLsof(listing.output)
        for i in rows.indices {
            let row = rows[i]
            // Leave new, reused or unreadable PIDs visible but read-only.
            guard let identity = before[row.pid],
                  KillProcessService.startTime(for: row.pid) == identity else { continue }
            rows[i] = PortManagerEntry(port: row.port, protocolName: row.protocolName,
                                       address: row.address, pid: row.pid,
                                       processName: row.processName, startedAt: identity)
        }
        return rows
    }
}
