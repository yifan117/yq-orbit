// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Use isolated CLI, queue, connectivity and archive fixtures.

enum AgentCodexServer {}
struct Claude {}
struct CursorTranscriptFiles {
    init(path: String) { preconditionFailure("Unexpected path lookup") }
    var flat: URL { preconditionFailure() }
}

final class DispatchQueue {
    static let main = DispatchQueue()
    var jobs = [() -> Void]()
    func async(_ body: @escaping () -> Void) { jobs.append(body) }
    func drain() { while !jobs.isEmpty { jobs.removeFirst()() } }
}

final class BoundedProcessCancellation { var isCancelled = false }
final class AgentCLIConversation {
    let input = Pipe()
    var deadline = DispatchTime.distantFuture
    var cancellation: BoundedProcessCancellation?
    var replies = [[String: Any]]()
    func next() -> [String: Any]? { replies.isEmpty ? nil : replies.removeFirst() }
}

enum NotchAgentSupport {
    static let idleTurn: TimeInterval = 600
    static let defaultLimitThreshold = 80.0
    static var threshold: Double? = 80
    static func limitThreshold() -> Double? { threshold }
    static func finishMinimum() -> TimeInterval? { 10 }
    static func dailyBudget() -> Double? { nil }
}

final class NWPathMonitor {
    enum Status { case satisfied, disconnected }
    struct Path { let status: Status }
    var pathUpdateHandler: ((Path) -> Void)?
    var started: DispatchQueue?
    func start(queue: DispatchQueue) { started = queue }
}

final class Log {
    let provider: AgentProvider
    var restarted: Bool
    var needsUsageReplay = false
    var cutoff: Date?
    var saved: AgentProvider { provider }
    init(_ provider: AgentProvider, restarted: Bool = false) {
        self.provider = provider
        self.restarted = restarted
    }
    func dropCursorCoverage(before date: Date) { cutoff = date }
}

enum AgentUsageArchive {
    struct Contents {
        let providers: Set<AgentProvider>
        let store: AgentUsageStore.Saved
        let cursors: [AgentProvider]
    }
    static var attempts = [Contents]()
    static func save(_ contents: Contents) -> Bool {
        attempts.append(contents)
        return attempts.count > 1
    }
}

final class Service {
    let store = AgentUsageStore()
    var cursors = [String: Log]()
    var enabled: Set<AgentProvider> = [.cursor, .codex]
    var progressMark: Int { cursors["cursor"]?.cutoff == nil ? 0 : 1 }
    var savedMark: Int?
    var lastSave = Date.distantPast
    let queue = DispatchQueue()
    var network: NWPathMonitor?
    var offlineSince: (date: Date, uptime: TimeInterval)?
    var connectivity = [Bool]()
    func networkChanged(online: Bool) { connectivity.append(online) }
    var readerSession = 1, session = 1
    var running = true
    var providers: [AgentProvider] = [.codex]
    var previousLimits = [AgentProvider: AgentLimits]()
    var warned = [String: (provider: AgentProvider, window: AgentLimitWindow)]()
    final class Events {
        var sent = [AgentUsageEvent]()
        func send(_ event: AgentUsageEvent) { sent.append(event) }
    }
    let events = Events()
}

final class Profiles {
    struct Profile { let id: String }
    enum Failure { case missingCLI }
    struct State {
        let profile: Profile
        var id: String { profile.id }
        var attempted: Date?
        var failure: Failure? = .missingCLI
    }
    typealias Reader = (Profile, String?, BoundedProcessCancellation) -> String
    let queue = DispatchQueue()
    var states = ["a", "b", "c"].map { State(profile: Profile(id: $0)) }
    var waiting: [(id: String, asked: Bool)] = [("removed", true), ("a", false), ("b", true), ("c", true)]
    var running: (id: String, cancellation: BoundedProcessCancellation)?
    var shellPath: String?
    var loginShellPath: () -> String? = { "shell" }
    var reader: Reader? = { _, path, _ in path ?? "default" }
    static func apps() -> [URL] { preconditionFailure() }
    static func reader(apps: [URL]) -> Reader { preconditionFailure() }
    var results = [String]()
    func finish(_ profile: Profile, _ result: String) { results.append(profile.id + ":" + result) }
}

let suite = TestSuite()
OrbitAccountsRegressionTests.run(suite)

suite.run("CLI framing and control traffic") {
    let versions = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).appendingPathComponent("versions")
    suite.expect(Claude.newest(in: versions.path).isEmpty, "missing version root")
    for name in ["v9.2", "v10.1", "10.1.1", "v", "v20.beta", "v10.10", "v10.9"] {
        try! FileManager.default.createDirectory(at: versions.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    suite.expect(Claude.newest(in: versions.path) == ["v10.10", "v10.9", "10.1.1", "v10.1", "v9.2"].map { versions.path + "/" + $0 },
                 "sort numeric components including prefixes, ignoring malformed names")

    let channel = AgentCLIConversation()
    channel.deadline = .now()
    channel.cancellation = BoundedProcessCancellation()
    suite.expect(!channel.send([:]), "an expired cancellable request is skipped")
    channel.deadline = .distantFuture
    channel.cancellation?.isCancelled = true
    suite.expect(!channel.send([:]), "cancelled requests are skipped")
    channel.cancellation = nil
    channel.deadline = .now()
    suite.expect(!channel.send(["invalid": Date()]) && channel.send(["path": "a/b"]),
                 "an invalid object cannot corrupt the following uncancellable write")
    try! channel.input.fileHandleForWriting.close()
    suite.expect(channel.input.fileHandleForReading.readDataToEndOfFile() == Data("{\"path\":\"a/b\"}\n".utf8),
                 "one complete newline-terminated frame")
    suite.expect(!channel.send([:]), "write failure is reported")

    let cli = Claude()
    channel.replies = [["type": "control_response"]]
    let rejected = cli.ask(channel, id: "unused", request: [:]).map { _ in true }
    suite.expect(rejected == .failure(.unreachable) && channel.replies.count == 1, "failed send consumes no replies")
    let reply: [String: Any] = ["request_id": "usage", "subtype": "success", "response": ["ok": 1]]
    let stream = AgentCLIConversation()
    stream.replies = [["type": "notice", "response": reply],
                      ["type": "control_response", "response": ["request_id": "other"]],
                      ["type": "control_response", "response": reply]]
    let value = try? cli.ask(stream, id: "usage", request: ["subtype": "get_usage"]).get()
    suite.expect(value?["ok"] as? Int == 1 && stream.replies.isEmpty, "only matching control responses complete an ask")
    try! stream.input.fileHandleForWriting.close()
    let wire = try! JSONSerialization.jsonObject(with: stream.input.fileHandleForReading.readDataToEndOfFile()) as! [String: Any]
    suite.expect(wire["type"] as? String == "control_request" && wire["request_id"] as? String == "usage"
                 && (wire["request"] as? [String: String])?["subtype"] == "get_usage", "request carries the control envelope")
    for (message, reason) in [("Unsupported auth", Claude.Failure.outdated), ("SIGN IN", .needsSignIn), ("busy", .unreachable)] {
        let error = AgentCLIConversation()
        error.replies = [["type": "control_response", "response": ["request_id": "q", "error": message]]]
        let result = cli.ask(error, id: "q", request: [:]).map { _ in true }
        suite.expect(result == .failure(reason), "control error classification for \(message)")
    }
}

suite.run("Archive and network transitions") {
    let host = Service()
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let cursor = Log(.cursor, restarted: true)
    host.cursors = ["cursor": cursor, "db": Log(.opencode), "old": Log(.claude, restarted: true), "log": Log(.codex)]
    cursor.needsUsageReplay = true
    host.saveProgress(now: now)
    suite.expect(host.lastSave == .distantPast && cursor.cutoff == nil && AgentUsageArchive.attempts.isEmpty,
                 "no pruning or overwriting during replay")
    cursor.needsUsageReplay = false
    host.saveProgress(now: now)
    suite.expect(host.savedMark == nil && host.lastSave == now && cursor.cutoff == now.addingTimeInterval(-AgentUsageSnapshot.historyDuration),
                 "failed persistence leaves a dirty mark")
    host.saveProgress(now: now)
    host.saveProgress(now: now.addingTimeInterval(1))
    suite.expect(host.savedMark == 1 && AgentUsageArchive.attempts.count == 2 && Set(AgentUsageArchive.attempts.last!.cursors) == [.codex, .cursor],
                 "retry once after pruning, retaining restarted Cursor only")
    host.watchNetwork()
    let monitor = host.network!
    host.watchNetwork()
    suite.expect(host.network === monitor && monitor.started === host.queue, "only one reader-queue monitor")
    monitor.pathUpdateHandler?(.init(status: .disconnected))
    suite.expect(host.offlineSince != nil, "first loss starts the offline grace period")
    host.offlineSince = (now, 123)
    monitor.pathUpdateHandler?(.init(status: .disconnected))
    suite.expect(host.offlineSince?.uptime == 123, "a repeated loss keeps the original grace period")
    host.session = 2
    host.readerSession = 2
    monitor.pathUpdateHandler?(.init(status: .satisfied))
    DispatchQueue.main.drain()
    suite.expect(host.connectivity == [true] && host.offlineSince == nil, "stale queued losses cannot reach a new session")
}

suite.run("Delivery and renewal order") {
    let host = Service()
    let now = Date(timeIntervalSince1970: 123)
    func window(_ id: String, _ percent: Double) -> AgentLimitWindow {
        AgentLimitWindow(id: id, kind: .session, minutes: 60, scope: nil, usedPercent: percent, resetsAt: nil)
    }
    func check(_ a: Double, _ b: Double) {
        host.store.setLimits(AgentLimits(provider: .codex, windows: [window("a", a), window("b", b)],
                                        observedAt: now, source: .account))
        host.checkLimits()
    }
    check(20, 30)
    suite.expect(host.previousLimits.isEmpty, "replay cannot update the alert baseline")
    host.store.reportsTransitions = true
    check(20, 30)
    check(80, 50)
    check(79, 50)
    suite.expect(host.warned["a"] != nil, "a one point correction is not a renewal")
    check(0, 90)
    check(0, 90)
    DispatchQueue.main.drain()
    let expected: [AgentUsageEvent] = [.limitWarning(provider: .codex, window: window("a", 80)),
                                       .limitWarning(provider: .codex, window: window("b", 90)),
                                       .limitReset(provider: .codex, window: window("a", 0))]
    suite.expect(host.events.sent == expected && host.warned.count == 1, "crossings precede early resets exactly once")
    host.report(expected[0])
    NotchAgentSupport.threshold = nil
    let finished = AgentUsageEvent.finished(provider: .codex, duration: 10, cost: 0, tokens: 1, project: "")
    host.report(finished)
    host.report(.finished(provider: .codex, duration: 9, cost: 0, tokens: 1, project: ""))
    host.report(.finished(provider: .claude, duration: 10, cost: 0, tokens: 1, project: ""))
    host.report(.budgetReached(spent: 2, budget: 1, partial: false))
    DispatchQueue.main.drain()
    host.report(finished)
    host.session += 1
    DispatchQueue.main.drain()
    suite.expect(host.events.sent == expected + [finished], "delivery rechecks session, preferences, provider and inclusive duration")
}

suite.run("Profile sequencing") {
    let profiles = Profiles()
    var searches = 0
    profiles.loginShellPath = { searches += 1; return "shell" }
    profiles.startNext()
    profiles.startNext()
    suite.expect(profiles.running?.id == "a" && profiles.queue.jobs.count == 1 && profiles.states[1].attempted == nil,
                 "removed homes are skipped without starting competing reads")
    for _ in 0..<3 {
        profiles.queue.drain()
        DispatchQueue.main.drain()
    }
    suite.expect(profiles.results == ["a:default", "b:shell", "c:shell"] && searches == 1 && profiles.running == nil,
                 "only explicit missing-CLI retry resolves PATH and later reads reuse it")
    let stale = Profiles()
    stale.waiting = [("a", true)]
    stale.startNext()
    stale.queue.drain()
    let replacement = BoundedProcessCancellation()
    stale.running = ("a", replacement)
    DispatchQueue.main.drain()
    suite.expect(stale.running?.cancellation === replacement && stale.shellPath == nil && stale.results.isEmpty,
                 "a cancelled check cannot update a replacement with the same ID")
}
suite.finish()
