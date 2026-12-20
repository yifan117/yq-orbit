// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

struct CursorTranscriptFiles { let flat, nested: URL }
struct CursorTranscriptPrefix { var needsVerification = false }

if CommandLine.arguments[1] == "fixture" {
    guard FileManager.default.currentDirectoryPath == "/", let line = readLine(),
          try JSONDecoder().decode([String: Int].self, from: Data(line.utf8)) == ["ping": 1] else { exit(1) }
    print(#"{"reply":"\#(ProcessInfo.processInfo.environment["ORBIT_TEST"] ?? "")"}"#)
    exit(0)
}

let suite = TestSuite()
let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
let now = Date(timeIntervalSince1970: 100_000)

func transcriptsAndHomes() throws {
    let files = FileManager.default
    let slug = home.path.split(separator: "/").joined(separator: "-")
    let base = home.appending(path: ".cursor/projects")
    func project(_ name: String) -> String {
        AgentLogParser.cursorProject(from: base.appending(path: name + "/agent-transcripts/run/run.jsonl").path)
    }
    suite.expect(project(slug) == home.lastPathComponent && project(slug + "X-else") == slug + "X-else",
                 "only a complete encoded home is stripped")
    let name = slug + "-team-red-new-app"
    suite.expect(project(name) == "team-red-new-app", "a missing project keeps its entire relative slug")
    try files.createDirectory(at: home.appending(path: "team-red/new-app"), withIntermediateDirectories: true)
    suite.expect(project(name) == "new-app", "nested transcript slugs resolve literal hyphens")
    suite.expect(AgentLogParser.cursorProject(from: home.appending(path: "wrong/log.jsonl").path).isEmpty,
                 "a non-transcript does not supply a project")

    let personal = home.appending(path: ".codex")
    for folder in [personal, home.appending(path: ".codex-team"), home.appending(path: ".codexOther")] {
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try Data().write(to: folder.appending(path: "config.toml"))
    }
    try files.createSymbolicLink(at: home.appending(path: ".codex-alias"), withDestinationURL: personal)
    try files.createDirectory(at: home.appending(path: ".codex-empty"), withIntermediateDirectories: false)
    let found = CodexAccountProfile.discover(home: home, defaultName: "Main")
    suite.expect(found.map(\.name) == ["Main", "Team"] && found.first?.directory == personal.path,
                 "discovery keeps the first alias and rejects empty or similarly named folders")
    suite.expect(CodexAccountProfile.discover(home: base, defaultName: "Main").isEmpty,
                 "a missing home has no candidates")
}

func conversations() {
    let ticket = BoundedProcessCancellation()
    let executable = URL(fileURLWithPath: CommandLine.arguments[0])
    func launch(_ cancellation: BoundedProcessCancellation?) -> AgentCLIConversation? {
        AgentCLIConversation(executable, arguments: ["fixture"], environment: ["ORBIT_TEST": "child",
            "HOME": home.path, "TMPDIR": home.path, "CFFIXED_USER_HOME": home.path], timeout: 5, cancellation: cancellation)
    }
    for token in [ticket, ticket, nil] {
        guard let conversation = launch(token) else { suite.expect(false, "fixture process started"); return }
        suite.expect(conversation.send(["ping": 1]) && conversation.next()?["reply"] as? String == "child",
                     "the server receives arguments, environment and stdin at the neutral working directory")
        conversation.end()
        suite.expect(conversation.waitForExit(timeout: 5), "the exit handler fires and cancellation ownership is released")
    }
    ticket.cancel()
    suite.expect(launch(ticket) == nil, "a cancelled request never starts")
    suite.expect(AgentCLIConversation(home.appending(path: "missing"), arguments: [], environment: [:], timeout: 1) == nil,
                 "failed launch returns no conversation")
}

final class Profiles {
    var isEnabled = true, visible = true
    var states: [CodexProfileLimitsState] = []
    var waiting: [(id: String, asked: Bool)] = []
    var dispatches = [[String]]()
    func startNext() { dispatches.append(waiting.map(\.id)) }
    func syncTimer() {}
}

struct NotchAgentTile { let provider: AgentProvider, accountID: String? }
struct CodexAccountStrings {
    let signIn = "sign in", update = "update", failed = "failed", folderProblem = "folder"
    let refreshHint = "refresh", check = "check"
}
enum FeatureStrings { static func codexAccounts(_ language: String) -> CodexAccountStrings { .init() } }
struct Cards {
    struct Text {
        let resetsNeedCodex = "install"
        func claudeCode(_ issue: String) -> String { "Claude " + issue }
    }
    final class Usage {
        struct Plan { let name: String }
        var limits: [AgentProvider: AgentLimits] = [:]
        var plans: [AgentProvider: Plan] = [.claude: Plan(name: "Pro")]
        var snapshot: Usage { self }
        var claudeAccountChecking = true
        var claudeAccountFailure: String? = "offline"
        var checked = false
        func checkClaudeAccount() { checked = true }
    }
    let accounts: Profiles
    var codexAccounts: [CodexProfileLimitsState] { accounts.states }
    let text = Text(), usage = Usage(), claudeAccountName = "Claude"
    let l10n = LocaleFixture()
    struct LocaleFixture { let language = "en" }
}

func cardsAndQueue() {
    let accounts = Profiles()
    accounts.states = ["a", "b", "c"].map {
        CodexProfileLimitsState(profile: CodexAccountProfile(id: $0, name: $0, directory: home.path))
    }
    accounts.states[2].attempted = now
    accounts.refresh(now: now)
    suite.expect(accounts.dispatches == [["a", "b"]] && accounts.states.map(\.checking) == [true, true, false],
                 "the page queues due checks in saved order")
    let cards = Cards(accounts: accounts)
    let tile = NotchAgentTile(provider: .codex, accountID: "b")
    let expired = AgentLimitWindow(id: "usage", kind: .session, minutes: nil, scope: nil, usedPercent: 7, resetsAt: now)
    accounts.states[1].limits = AgentLimits(provider: .codex, windows: [expired], observedAt: now, source: .account)
    suite.expect(cards.account(tile, now: now)?.limits == nil
                 && cards.account(tile, now: now.addingTimeInterval(-1))?.limits?.windows == [expired],
                 "account windows disappear exactly at renewal")
    let errors: [(CodexAccountUsageError, String)] = [(.missingCLI, "install"), (.invalidProfile, "folder"),
        (.needsSignIn, "sign in"), (.outdated, "update"), (.unavailable, "failed"), (.cancelled, "failed")]
    for (error, message) in errors {
        accounts.states[1].failure = error
        suite.expect(cards.account(tile, now: now)?.failure == message, "account action for \(error)")
    }
    cards.account(tile, now: now)?.refresh()
    suite.expect(accounts.waiting.map(\.id) == ["a", "b"] && accounts.waiting.map(\.asked) == [false, true],
                 "a card promotes only its waiting check in place")
    accounts.pageDidDisappear()
    accounts.refresh(now: now)
    suite.expect(accounts.waiting.map(\.id) == ["b"] && !accounts.states[0].checking,
                 "only explicit requests survive dismissal and hidden pages do not requeue")
    accounts.refresh(id: "c", force: true)
    accounts.isEnabled = false
    accounts.refresh(force: true)
    suite.expect(accounts.waiting.map(\.id) == ["b", "c"], "manual checks bypass freshness and visibility but obey enablement")
    let claude = cards.account(.init(provider: .claude, accountID: "b"), now: now)
    claude?.refresh()
    suite.expect(claude?.plan == "Pro" && claude?.failure == "Claude offline" && cards.usage.checked,
                 "Claude uses its own reading and refresh callback even for a colliding ID")
    suite.expect(cards.account(.init(provider: .claude, accountID: nil), now: now) == nil
                 && cards.account(.init(provider: .codex, accountID: "unknown"), now: now) == nil,
                 "provider-only and missing cards do not borrow another account")
}

enum NotchAgentSupport {
    static var enabled = true
    static func isEnabled() -> Bool { enabled }
    static func providers() -> [AgentProvider] { [.claude, .cursor] }
}
final class CodexProfileLimitsService {
    static let shared = CodexProfileLimitsService()
    var syncs = 0
    func synchronize() { syncs += 1 }
}
struct ClaudeAccountProfile: Equatable {
    struct Reading: Equatable { var identity: String?, rejected = false, version = 0 }
    var next = Reading()
    static func selected() -> Self { .init() }
    func read(home: URL, reusing: Reading) -> Reading { next }
}
struct AgentLogRoot { let provider: AgentProvider, url: URL, exists: Bool }
final class AgentLogWatcher {
    let handler: ([String], Bool) -> Void
    var paths = [String]()
    init(queue: DispatchQueue, handler: @escaping ([String], Bool) -> Void) { self.handler = handler }
    func stop() { paths = [] }
    func start(_ paths: [String]) { self.paths = paths }
}
final class Service {
    final class Cancellation {}
    struct Log { let provider: AgentProvider, cursorAccess: Access? }
    struct Access { let root: URL }
    struct Warning { let provider: AgentProvider }
    final class Store {
        var cleared = [AgentProvider](), forgotten = [Set<String>]()
        func forget(files: Set<String>) { forgotten.append(files) }
        func clearLimits(_ provider: AgentProvider) { cleared.append(provider) }
    }
    var providers = [AgentProvider](), enabled: Set<AgentProvider> = [.claude]
    var running = false, paused = false, pageVisible = true, session = 0
    var cancellation = Cancellation(), claudeProfile = ClaudeAccountProfile()
    var events = [String]()
    func start(session: Int, providers: Set<AgentProvider>, cancellation: Cancellation, claudeProfile: ClaudeAccountProfile) {
        events.append("start")
    }
    func stop(keepingProgress: Bool = true, pausingAccounts: Bool = true) {
        running = false
        pageVisible = false
        events.append("stop \(keepingProgress) \(pausingAccounts)")
    }
    func resume() { paused = false; events.append("resume") }
    func syncPrices() { events.append("prices") }
    func refreshClaudeLimits() { events.append("limits") }
    let store = Store(), queue = DispatchQueue.main
    var watchedRoots = [AgentLogRoot](), lastRootCheck = Date.distantPast, watcher: AgentLogWatcher?
    var cursors = [String: Log]()
    func filesChanged(_ paths: [String], rescan: Bool) { events += paths }
    var readerClaudeProfile = ClaudeAccountProfile(), claudeProfileReading = ClaudeAccountProfile.Reading()
    var claudeAppHistory: Int? = 1, claudeAccountLimits: Int? = 2
    var previousLimits: [AgentProvider: Int] = [.claude: 1, .codex: 2]
    var warned = ["c": Warning(provider: .claude), "x": Warning(provider: .codex)]
}

func serviceTransitions() {
    let polling = AgentUsagePollingTests.Host()
    polling.cursors["rewritten"] = .init(modified: .distantPast, cursorPrefix: .init(needsVerification: true))
    polling.syncPolling(now: now)
    suite.expect(polling.polling, "an unfinished transcript verification keeps an old log polling")

    let service = Service()
    service.syncWithPreferences()
    service.paused = true
    service.syncWithPreferences()
    suite.expect(service.events == ["start", "prices", "limits", "resume", "prices", "limits"] && service.session == 1,
                 "a paused selection resumes without starting a second session")
    let first = service.cancellation
    service.events = []
    service.providers.reverse()
    service.syncWithPreferences()
    suite.expect(service.events == ["stop false false", "start", "prices", "limits"] && service.pageVisible
                 && service.session == 2 && first !== service.cancellation,
                 "a changed log order restarts reading without losing visibility or pausing accounts")
    NotchAgentSupport.enabled = false
    service.syncWithPreferences()
    suite.expect(service.events.last == "stop true true" && CodexProfileLimitsService.shared.syncs == 4,
                 "account preferences still synchronize when agents turn off")

    let old = home.appending(path: "old"), live = home.appending(path: "live")
    service.cursors = ["a": .init(provider: .cursor, cursorAccess: .init(root: old)),
                       "b": .init(provider: .cursor, cursorAccess: .init(root: old)),
                       "c": .init(provider: .cursor, cursorAccess: .init(root: live)),
                       "d": .init(provider: .codex, cursorAccess: nil)]
    service.watch([.init(provider: .cursor, url: old, exists: false), .init(provider: .cursor, url: live, exists: true)])
    let watcher = service.watcher
    suite.expect(watcher?.paths == [live.path] && service.store.forgotten == [["a", "b"]]
                 && service.cursors.keys.sorted() == ["c", "d"], "a moved root retires stale copies together")
    watcher?.handler(["changed"], true)
    service.watch([])
    suite.expect(service.events.last == "changed" && watcher === service.watcher && watcher?.paths == []
                 && service.cursors.keys.sorted() == ["d"], "the same watcher forwards changes and parks with no roots")

    service.readerClaudeProfile.next.version = 1
    service.enabled = []
    service.readClaudePlan()
    suite.expect(service.claudeProfileReading.version == 0 && service.store.cleared.isEmpty,
                 "disabled Claude ignores profile changes")
    service.enabled = [.claude]
    service.readClaudePlan()
    suite.expect(service.claudeAppHistory != nil && service.claudeAccountLimits == nil,
                 "anonymous history survives a version change but cannot authorize account data")
    service.readerClaudeProfile.next.rejected = true
    service.readClaudePlan()
    suite.expect(service.claudeAppHistory == nil && service.warned.keys.sorted() == ["x"]
                 && service.previousLimits == [.codex: 2], "a rejected profile clears only Claude warnings and history")
    service.readerClaudeProfile.next = .init(identity: "A")
    service.readClaudePlan()
    service.claudeAccountLimits = 7
    service.readerClaudeProfile.next.version = 2
    service.readClaudePlan()
    suite.expect(service.claudeAccountLimits == 7, "the same identified account keeps its reading")
    service.readerClaudeProfile.next.identity = "B"
    service.readClaudePlan()
    suite.expect(service.claudeAccountLimits == nil && service.store.cleared == Array(repeating: .claude, count: 4),
                 "a different identity clears the previous account before reuse")
}

try transcriptsAndHomes()
conversations()
cardsAndQueue()
serviceTransitions()
AgentUsagePollingTests.run(suite)
OrbitProvidersRegressionTests.run(suite)
suite.finish()
