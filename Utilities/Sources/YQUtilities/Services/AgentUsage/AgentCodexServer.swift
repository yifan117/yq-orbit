// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Share CLI conversation lifetime and preserve the post-redemption summary on errors.
// YQ Software Solutions modification 2026-12-20 — Distinguish unsupported resets from empty balances and order usable credits.

import Darwin
import Foundation

/// A banked reset: one renewal of the Codex session and weekly limits at
/// once, kept on the account until it is used or expires.
struct AgentCodexReset: Equatable, Identifiable {
    let id: String
    let expiresAt: Date?
}

/// The account's banked resets, as Codex reads them.
struct AgentCodexResetSummary: Equatable {
    let available: Int
    /// Soonest to expire first. The account can list fewer than it has, or
    /// none when only the count is known.
    let resets: [AgentCodexReset]
    /// The limits read in the same request, newer than any log.
    let limits: AgentLimits?
    let checkedAt: Date

    var nextExpiry: Date? { resets.lazy.compactMap(\.expiresAt).min() }
}

/// Codex's own server, started for one short conversation at a time, answers
/// for the account. It signs in with Codex's credentials, which YQUtilities
/// never reads, and hears only the questions asked here.
enum AgentCodexServer {
    enum Failure: Error, Equatable {
        /// Neither the Codex app nor its command-line tool is on this Mac.
        case missing
        /// Codex is signed out, or signed in with a key or a cloud account,
        /// which have no plan and so no resets.
        case needsSignIn
        /// A Codex from before resets could be read from outside it.
        case outdated
        /// No answer that says what happened: it stopped, ran out of time or
        /// answered in words this version does not know.
        case unreachable
        /// It answered with an error of its own. For a use, that includes its
        /// request to the account timing out, which may still have spent one.
        case refused
    }

    /// What using a reset did, in the server's words.
    enum Outcome: String, Equatable {
        case reset, nothingToReset, noCredit, alreadyRedeemed
    }

    /// The maker's desktop apps, which carry the tool inside and keep it current.
    static let appIdentifiers = ["com.openai.codex", "com.openai.chat"]
    static let checkTimeout: TimeInterval = 20
    static let redeemTimeout: TimeInterval = 30

    /// Where the tool can be: inside the desktop app, in its current layout
    /// and its earlier one, then where the official installer, Homebrew and
    /// npm put it, then along a shell's PATH when one was asked for.
    static func candidates(apps: [URL], home: URL, searchPath: String? = nil) -> [URL] {
        let bundled = apps.flatMap { app in
            ["Contents/Resources/codex-cli/bin/codex", "Contents/Resources/codex"].map {
                app.appending(path: $0, directoryHint: .notDirectory)
            }
        }
        let folders = [home.appending(path: ".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
            + (searchPath ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        return bundled + folders.map { URL(fileURLWithPath: $0, isDirectory: true).appending(path: "codex") }
    }

    static func executable(apps: [URL], home: URL, searchPath: String? = nil) -> URL? {
        candidates(apps: apps, home: home, searchPath: searchPath).first { url in
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
                && FileManager.default.isExecutableFile(atPath: url.path)
        }
    }

    /// A Terminal window's PATH, which runs the person's shell startup files:
    /// asked only when they look again for a Codex that was not found.
    static func loginShellPath() -> String? {
        HomebrewEnvironment.loginShellExports(shellPath: HomebrewCommandBuilder.currentShellPath)["PATH"]
    }

    /// An app opened from Finder has only the system folders on its PATH,
    /// and a tool installed with npm needs `node`, which sits beside it or
    /// on the shell's PATH.
    static func environment(for executable: URL, searchPath: String?,
                            base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        let folders = [executable.deletingLastPathComponent().path]
            + (searchPath.map { [$0] } ?? ["/opt/homebrew/bin", "/usr/local/bin"])
            + [base["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]
        environment["PATH"] = folders.joined(separator: ":")
        return environment
    }

    // MARK: Conversations

    /// The account's resets and limits. An account without a plan has no
    /// resets, so its limits are not asked for either.
    static func check(_ executable: URL, environment: [String: String]) -> Result<AgentCodexResetSummary, Failure> {
        withConversation(executable, environment: environment, timeout: checkTimeout, unavailable: .failure(.unreachable)) { server in
            let login = server.start().flatMap { server.ask("account/read") }
            switch login {
            case .failure(let failure): return .failure(failure)
            case .success(let account):
                if let reason = signInFailure(account) { return .failure(reason) }
                return server.summary()
            }
        }
    }

    private static func withConversation<T>(_ tool: URL, environment: [String: String], timeout: TimeInterval,
                                            unavailable: T, perform: (AgentCodexConversation) -> T) -> T {
        guard let server = AgentCodexConversation(tool, environment: environment, timeout: timeout) else { return unavailable }
        defer { server.end() }
        return perform(server)
    }

    /// Uses one reset, the one `credit` names or else the account's next,
    /// and reads the account again, which a lost reply may have changed too.
    /// The same `key` for a second try of one use never spends two.
    static func redeem(_ executable: URL, environment: [String: String], credit: String?,
                       key: String) -> (outcome: Result<Outcome, Failure>, summary: AgentCodexResetSummary?) {
        withConversation(executable, environment: environment, timeout: redeemTimeout, unavailable: (.failure(.unreachable), nil)) { server in
            var parameters: [String: Any] = ["idempotencyKey": key]
            if let credit { parameters["creditId"] = credit }
            let reply = server.start().flatMap { server.ask("account/rateLimitResetCredit/consume", parameters) }
            let status: Result<Outcome, Failure>
            switch reply {
            case .failure(let reason): status = .failure(reason)
            case .success(let payload):
                status = outcome(payload).map { .success($0) } ?? .failure(.unreachable)
            }
            // A failed reply does not establish whether the server consumed the credit.
            return (status, try? server.summary().get())
        }
    }

    // MARK: Answers

    /// Nil while the account has a plan.
    static func signInFailure(_ result: [String: Any]) -> Failure? {
        (result["account"] as? [String: Any])?["type"] as? String == "chatgpt" ? nil : .needsSignIn
    }

    /// Nil for a Codex that does not report resets at all; one that reports
    /// none leaves the count at zero.
    static func summary(_ result: [String: Any], now: Date) -> AgentCodexResetSummary? {
        guard let payload = result["rateLimitResetCredits"] else { return nil }
        let balance = payload as? [String: Any] ?? [:]
        var resets = [AgentCodexReset]()
        for credit in balance["credits"] as? [[String: Any]] ?? [] {
            if let status = credit["status"] as? String, status != "available" { continue }
            guard let id = credit["id"] as? String, !id.isEmpty else { continue }
            let expiry = AgentLogParser.seconds(credit["expiresAt"])
            if let expiry, expiry <= now { continue }
            resets.append(AgentCodexReset(id: id, expiresAt: expiry))
        }
        resets.sort { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }

        // A count can include additional credits that the server did not enumerate.
        let reported = AgentLogParser.int(balance["availableCount"])
        return AgentCodexResetSummary(available: max(reported, resets.count), resets: resets,
                                      limits: limits(result, observed: now), checkedAt: now)
    }

    /// The main allowance's windows, as a log names them.
    static func limits(_ result: [String: Any], observed: Date) -> AgentLimits? {
        var snapshot = (result["rateLimitsByLimitId"] as? [String: Any])?["codex"] as? [String: Any]
        if snapshot == nil, let single = result["rateLimits"] as? [String: Any],
           AgentLogParser.isMainBucket(["limit_id": single["limitId"] as? String ?? ""]) {
            snapshot = single
        }
        guard let snapshot,
              let windows = AgentLogParser.codexWindows(snapshot, observed: observed,
                                                        keys: ("usedPercent", "windowDurationMins", "resetsAt",
                                                               "individualLimit", "remainingPercent")),
              !windows.isEmpty else { return nil }
        return AgentLimits(provider: .codex, windows: windows, observedAt: observed, source: .account)
    }

    static func outcome(_ result: [String: Any]) -> Outcome? {
        (result["outcome"] as? String).flatMap(Outcome.init(rawValue:))
    }

    /// The server words its refusals: a question it does not know is an
    /// unknown variant to it, and a signed-out account needs authentication.
    static func failure(_ error: Any?) -> Failure {
        let error = error as? [String: Any]
        let message = (error?["message"] as? String ?? "").lowercased()
        if (error?["code"] as? NSNumber)?.intValue == -32601 || message.contains("unknown variant")
            || message.contains("method not found") { return .outdated }
        if message.contains("authentication") || message.contains("not logged in") { return .needsSignIn }
        return .refused
    }
}

/// Codex's JSON-RPC protocol on the shared bounded CLI transport.
final class AgentCodexConversation: AgentCLIConversation {
    private var lastID = 0
    init?(_ executable: URL, environment: [String: String], timeout: TimeInterval,
          cancellation: BoundedProcessCancellation? = nil) {
        // Account metadata does not need plugins or marketplace updates.
        super.init(executable, arguments: ["-c", "features.plugins=false", "app-server"],
                   environment: environment, timeout: timeout, cancellation: cancellation)
    }

    /// Introduces the app, as every conversation must begin.
    func start() -> Result<Void, AgentCodexServer.Failure> {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let client: [String: Any] = ["name": "yqutilities", "title": AppInfo.name, "version": version]
        return ask("initialize", ["clientInfo": client, "capabilities": NSNull()])
            .flatMap { _ -> Result<Void, AgentCodexServer.Failure> in
                send(["method": "initialized"]) ? .success(()) : .failure(.unreachable)
            }
    }

    func ask(_ method: String, _ params: [String: Any] = [:]) -> Result<[String: Any], AgentCodexServer.Failure> {
        lastID += 1
        let id = lastID
        guard send(["id": id, "method": method, "params": params]) else { return .failure(.unreachable) }
        while let message = next() {
            // Notifications and the server's own requests are not the answer.
            guard message["method"] == nil, (message["id"] as? NSNumber)?.intValue == id else { continue }
            if let result = message["result"] as? [String: Any] { return .success(result) }
            return .failure(AgentCodexServer.failure(message["error"]))
        }
        return .failure(.unreachable)
    }

    func summary(now: Date = Date()) -> Result<AgentCodexResetSummary, AgentCodexServer.Failure> {
        ask("account/rateLimits/read").flatMap { result -> Result<AgentCodexResetSummary, AgentCodexServer.Failure> in
            guard let summary = AgentCodexServer.summary(result, now: now) else { return .failure(.outdated) }
            return .success(summary)
        }
    }

}
