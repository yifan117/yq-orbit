// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Model queued requests, unanswered credits and CLI shutdown.

/// Run one turn at a time, including delayed escalation, without starting a child.
final class DispatchQueue {
    static let main = DispatchQueue(label: "main")
    static let delayed = DispatchQueue(label: "delayed")
    static func global(qos: DispatchQoS.QoSClass) -> DispatchQueue { delayed }
    init(label: String, qos: DispatchQoS.QoSClass = .default) {}
    private var jobs: [() -> Void] = []
    func async(_ body: @escaping () -> Void) { jobs.append(body) }
    func asyncAfter(deadline: DispatchTime, execute body: @escaping () -> Void) { jobs.append(body) }
    func run() { jobs.removeFirst()() }
    var count: Int { jobs.count }
}

struct AgentLimits: Equatable {}
enum AgentUsageService {
    static let shared = Sink()
    struct Sink { func noteLimits(_ value: AgentLimits) { preconditionFailure("unexpected publication") } }
}
struct NSWorkspace {
    static let shared = NSWorkspace()
    func urlsForApplications(withBundleIdentifier: String) -> [URL] { preconditionFailure("unexpected lookup") }
}

extension AgentCodexServer {
    static let appIdentifiers: [String] = []
    static var searches = 0
    static var attempts: [(String?, String)] = []
    static var next: Result<Outcome, Failure> = .failure(.unreachable)
    static var installed = true
    static var reading = summary("first")
    static func summary(_ credit: String) -> AgentCodexResetSummary {
        .init(available: 1, resets: [.init(id: credit, expiresAt: nil)], limits: nil, checkedAt: Date())
    }
    static func loginShellPath() -> String? {
        searches += 1
        return "/fixture"
    }
    static func executable(apps: [URL], home: URL, searchPath: String?) -> URL? {
        installed && searchPath == "/fixture" ? URL(fileURLWithPath: "/fixture/tool") : nil
    }
    static func environment(for executable: URL, searchPath: String?) -> [String: String] {
        ["PATH": searchPath ?? ""]
    }
    static func check(_ tool: URL, environment: [String: String]) -> Result<AgentCodexResetSummary, Failure> {
        precondition(environment["PATH"] == "/fixture")
        return .success(reading)
    }
    static func redeem(_ tool: URL, environment: [String: String], credit: String?, key: String)
        -> (outcome: Result<Outcome, Failure>, summary: AgentCodexResetSummary?) {
        precondition(environment["PATH"] == "/fixture")
        attempts.append((credit, key))
        return (next, reading)
    }
}

extension AgentCodexResetService {
    func checkRequests() {
        typealias Server = AgentCodexServer
        func complete() {
            queue.run()
            DispatchQueue.main.run()
        }
        refresh()
        refresh(searchingShell: true)
        precondition(checking && queue.count == 1 && Server.searches == 0)
        complete()
        precondition(!checking && failure == .missing && Server.searches == 0)
        refresh(searchingShell: true)
        precondition(Server.searches == 0)
        complete()
        precondition(Server.searches == 1 && summary == Server.reading && failure == nil)

        Server.reading = Server.summary("next")
        refresh(searchingShell: true)
        redeem()
        redeem()
        refresh()
        precondition(queue.count == 2 && checking && redeeming)
        complete()
        precondition(!checking && redeeming && Server.searches == 1 && Server.attempts.isEmpty)
        complete()
        precondition(!redeeming && finished?.outcome == nil && Server.attempts[0].0 == "first")
        Server.next = .success(.alreadyRedeemed)
        redeem()
        complete()
        precondition(Server.attempts[0] == Server.attempts[1] && finished?.outcome == .alreadyRedeemed)

        Server.next = .failure(.refused)
        redeem()
        complete()
        precondition(Server.attempts[2].0 == "next" && Server.attempts[2].1 != Server.attempts[1].1)
        pending = Attempt(key: "expired", credit: "old", date: .distantPast)
        redeem()
        complete()
        precondition(Server.attempts[3].0 == "next" && Server.attempts[3].1 != "expired")
        Server.installed = false
        redeem()
        complete()
        precondition(failure == .missing && summary == nil && !redeeming && pending == nil)
        redeem()
        precondition(queue.count == 0 && Server.attempts.count == 4)
    }
}

final class Conversation {
    final class Child: @unchecked Sendable {
        var isRunning = true
        var terminated = false
        var processIdentifier: Child { self }
        func terminate() { terminated = true }
    }
    final class Channel {
        var closed = false
        var readabilityHandler: Bool? = true
        var fileHandleForReading: Channel { self }
        var fileHandleForWriting: Channel { self }
        func close() throws { closed = true }
    }
    final class Cancellation {
        var released: Child?
        func release(_ child: Child) { released = child }
    }
    let process = Child(), input = Channel(), output = Channel()
    var cancellation: Cancellation?
}

// The fake identifier cannot be passed to Darwin.kill.
func kill(_ child: Conversation.Child, _ signal: Int32) {
    precondition(signal == SIGKILL && child.terminated && child.isRunning)
    child.isRunning = false
}

AgentCodexResetService.shared.checkRequests()
let ordinary = Conversation()
ordinary.end()
precondition(ordinary.input.closed && !ordinary.process.terminated)
DispatchQueue.delayed.run()
precondition(ordinary.process.terminated && ordinary.process.isRunning)
DispatchQueue.delayed.run()
precondition(!ordinary.process.isRunning)
let stopped = Conversation()
stopped.process.isRunning = false
stopped.cancellation = .init()
stopped.end()
precondition(stopped.cancellation?.released === stopped.process && !stopped.process.terminated)
precondition(stopped.output.readabilityHandler == nil && stopped.input.closed && DispatchQueue.delayed.count == 0)
let stubborn = Conversation()
stubborn.cancellation = .init()
stubborn.end()
precondition(stubborn.process.terminated && !stubborn.process.isRunning)
precondition(stubborn.cancellation?.released === stubborn.process && stubborn.output.readabilityHandler == nil)
print("Profile reset and shutdown checks passed")
