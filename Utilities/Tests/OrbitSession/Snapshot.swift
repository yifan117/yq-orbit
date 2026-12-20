// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. In-memory process snapshot fixtures.

private enum Shell {
    static var listing = (status: 0, output: "")
    static func run(_ path: String, _ arguments: [String]) -> (status: Int, output: String) {
        precondition(path == "/bin/ps" && arguments == ["-eo", "pid,ppid,pcpu,rss,comm"])
        return listing
    }
}

private enum ResponsibleProcess {
    static func owner(of pid: pid_t) -> pid_t { pid == 700002 || pid == 700004 ? 700001 : pid }
    static func displayName(pid: pid_t, fallback: String) -> String { fallback }
}

private struct NSRunningApplication {
    enum Policy { case regular }
    let activationPolicy = Policy.regular
    let bundleURL: URL? = nil
    init?(processIdentifier: pid_t) {
        guard processIdentifier == 700001 else { return nil }
    }
}

extension KillProcessService {
    private static func isProtected(pid: pid_t, name: String = "", path: String = "") -> Bool {
        KillProcessSupport.isProtected(pid: pid, name: name, path: path)
    }

    private static func currentStartTime(pid: pid_t, expectedParent: pid_t? = nil,
                                         expectedPath: String? = nil) -> UInt64? {
        if expectedParent == nil { return pid == 700004 ? nil : UInt64(pid) }
        guard expectedParent == 1, expectedPath == "/Apps/Test App" else { return nil }
        return UInt64(pid)
    }

    private static func descendants(of pid: pid_t) -> [pid_t] {
        [700002, 1, 700003, 700004]
    }

    private func submitFixture(_ work: () -> Void) { work() }

    private func killBatch(_ targets: [KillTarget], force: Bool, adminPromptProcessName: String) -> Set<pid_t> {
        batches.append(targets.map(\.pid))
        return []
    }

    private func finishKill(removed: Set<pid_t>, completion: (() -> Void)? = nil) { completion?() }

    private func checkSelection(_ suite: TestSuite) {
        func row(_ pid: pid_t, start: UInt64?, protected: Bool = false) -> KillProcessEntry {
            KillProcessEntry(pid: pid, ppid: 1, name: "Agent", path: "Agent", cpuPercent: 0, memoryBytes: 0,
                             isRegularApp: false, bundleURL: nil, groupedCount: 1,
                             isProtected: protected, startedAt: start)
        }
        let root = row(700001, start: 700001)
        let blocked = row(700005, start: 700005, protected: true)
        let unknown = row(700006, start: nil)
        entries = [root, blocked, unknown, row(700002, start: 700002)]
        kill(blocked, force: true)
        kill(unknown, force: false)
        killTree(row(700001, start: 42), force: true)
        killAll(named: "agent", force: true)
        suite.expect(batches.isEmpty, "protected, missing, stale tree and inexact name requests submit no batch")
        killTree(root, force: false)
        suite.expect(batches == [[700003, 700002, 700001]],
                     "a tree skips protected and unidentified children and places the root last")
        killAll(named: "Agent", force: true)
        suite.expect(batches.last == [700001, 700002], "exact name selects only identified unprotected rows")
        var completed = 0
        kill(pid: 1, name: "launchd", startedAt: 1, force: true) { completed += 1 }
        suite.expect(completed == 1 && batches.count == 2, "protected PID completes without submitting a batch")
        kill(pid: 700002, name: "Agent", startedAt: 700002, force: false) { completed += 1 }
        suite.expect(completed == 2 && batches.last == [700002], "a submitted PID forwards its completion")
    }

    static func check(_ suite: TestSuite) {
        KillProcessService().checkSelection(suite)
        let helper = "700002 700001 9.25 12 helper"
        Shell.listing.output = "header\nmalformed\n0 1 0 0 kernel_task\n700003 1 bad 42 exe"
        suite.expect(snapshot(grouped: false) == nil, "reject a listing with no usable rows")
        Shell.listing.output += "\n" + helper
        suite.expect(snapshot(grouped: true) == [], "a helper alone cannot become its missing owner")
        Shell.listing.output += """

            700001   1   1.5    4   /Apps/Test App
            700003   1   9      -   loginwindow
            700004   700001  0.25   1   helper two
            """
        let rows = snapshot(grouped: false) ?? []
        suite.expect(rows.map(\.pid) == [700002, 700003, 700001, 700004], "snapshot starts in CPU order")
        suite.expect(rows.first?.isProtected == true && rows.first?.startedAt == nil,
                     "missing identities protect a row")
        suite.expect(rows.first { $0.pid == 700003 }?.memoryBytes == 0, "invalid RSS falls back to zero")
        let grouped = snapshot(grouped: true) ?? []
        suite.expect(grouped.map(\.pid) == [700001, 700003], "grouped rows sort by combined CPU")
        if let owner = grouped.first {
            suite.expect(owner.cpuPercent == 11 && owner.memoryBytes == 17 * 1024 && owner.groupedCount == 3,
                         "count helpers before and after the owner once")
            suite.expect(owner.name == "Test App" && owner.path == "/Apps/Test App" && owner.ppid == 1
                         && owner.startedAt == 700001 && owner.isRegularApp && !owner.isProtected,
                         "the real owner supplies the action identity and app details")
        }
        Shell.listing.status = 1
        suite.expect(snapshot(grouped: false) == nil, "discard a failed command even with partial output")
    }
}

@main
enum SessionSnapshotChecks {
    static func main() {
        let suite = TestSuite()
        KillProcessService.check(suite)
        suite.finish()
    }
}
