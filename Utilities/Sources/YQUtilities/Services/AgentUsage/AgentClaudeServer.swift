// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Pair window identifiers with scopes and validate cached usage after CLI shutdown.
// YQ Software Solutions modification 2026-12-20 — Parse version components once and separate control replies from protocol traffic.

import Foundation

/// Reads the same account-wide data as /usage through Claude Code's structured
/// control protocol. Claude handles authentication itself, including refreshing
/// its sign-in. No user message, model request, MCP server or tool is run, and
/// no hook but those an organization manages, which our `disableAllHooks`
/// cannot turn off.
enum AgentClaudeServer {
    enum Failure: Error, Equatable {
        case missing, needsSignIn, outdated, unreachable
    }
    struct Summary: Equatable {
        let limits: AgentLimits
        let identity: ClaudeAccountProfile.Identity?
    }
    static let timeout: TimeInterval = 25
    /// While the AI page is on screen a reading this old is asked again.
    static let freshness: TimeInterval = 60
    /// Otherwise Claude Code starts at most this often, as the Codex check does.
    static let backgroundFreshness: TimeInterval = 5 * 60
    static let retryAfter: TimeInterval = 5 * 60
    /// Only the person can install, update or sign in to Claude Code.
    static let settledRetry: TimeInterval = 30 * 60
    /// Claude Code answers from the copy it saved, without asking the
    /// account, while that copy is younger than this.
    static let reuse: TimeInterval = 60
    /// The opt-outs a person may keep in Claude Code's user settings, which
    /// `--setting-sources ""` leaves out of a check.
    static let optOuts = ["DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"]
    /// The proxy and certificates a network may need, which can be kept
    /// there too.
    static let networkSettings = ["HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "NODE_EXTRA_CA_CERTS"]

    /// How long after the last check Claude Code is asked again. Each check
    /// in a row without an answer doubles the wait, up to the one for what
    /// only the person can fix, so a setup that never answers, as a Claude
    /// Code too old for the check's options, is rarely started.
    static func interval(after failure: Failure?, repeated: Int = 1, pageVisible: Bool) -> TimeInterval {
        switch failure {
        case nil: return pageVisible ? freshness : backgroundFreshness
        case .unreachable?: return min(settledRetry, retryAfter * Double(1 << min(3, max(0, repeated - 1))))
        case .missing?, .needsSignIn?, .outdated?: return settledRetry
        }
    }

    /// Where Claude Code can be: where its installer, Homebrew and npm put
    /// it, along the app's PATH, then where Node version managers, Bun and
    /// pnpm keep global tools. The Claude app's own copy is left out: it has
    /// no sign-in of its own to check with.
    static func candidates(home: URL, searchPath: String? = nil) -> [URL] {
        // One list per line: Swift 6.0.3 cannot type-check them as one sum in time.
        var folders: [String] = [home.appending(path: ".local/bin").path,
                                 home.appending(path: ".claude/local").path, "/opt/homebrew/bin", "/usr/local/bin"]
        folders += (searchPath ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        folders += toolFolders(home: home)
        return folders.map { URL(fileURLWithPath: $0, isDirectory: true).appending(path: "claude") }
    }

    /// The folders that keep npm's global tools beside the Node that runs
    /// them, each manager's newest Node first, and Volta's, Bun's and pnpm's
    /// own. A Claude Code that needs Node finds it on this list too.
    static func toolFolders(home: URL) -> [String] {
        func directory(_ name: String) -> String { home.appending(path: name).path }
        let fnm = ["Library/Application Support/fnm", ".local/share/fnm", ".fnm"]
        var paths = [directory(".volta/bin")]
        for location in fnm { paths.append(directory(location) + "/aliases/default/bin") }

        var installs = [(root: ".nvm/versions/node", suffix: "/bin")]
        for location in fnm { installs.append((location + "/node-versions", "/installation/bin")) }
        installs.append((".asdf/installs/nodejs", "/bin"))
        installs.append((".local/share/mise/installs/node", "/bin"))
        for install in installs {
            for version in newest(in: directory(install.root)) {
                paths.append(version + install.suffix)
            }
        }
        let standalone = [".bun/bin", "Library/pnpm", ".local/share/pnpm", ".npm-global/bin"]
        return paths + standalone.map(directory)
    }

    /// The folders in `folder` named for a version, as `v22.11.0` or
    /// `22.11.0`, newest first.
    private static func newest(in folder: String) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return [] }
        func version(of name: String) -> [Int]? {
            let number = name.dropFirst(name.hasPrefix("v") ? 1 : 0)
            var components = [Int]()
            for field in number.split(separator: ".") {
                guard let value = Int(field) else { return nil }
                components.append(value)
            }
            return components.isEmpty ? nil : components
        }

        var installs: [(version: [Int], path: String)] = []
        for name in names {
            if let parts = version(of: name) { installs.append((parts, folder + "/" + name)) }
        }
        return installs.sorted { $1.version.lexicographicallyPrecedes($0.version) }.map(\.path)
    }

    /// The PATH a check gives Claude Code: `path`, the one the app gives
    /// Codex, then the version managers' folders. A Claude Code that runs on
    /// Node, as one in `~/.claude/local` does, finds one there, while the
    /// tools the system has still come from the system.
    static func searchPath(after path: String, home: URL) -> String {
        ([path] + toolFolders(home: home)).joined(separator: ":")
    }

    static func executable(home: URL, searchPath: String? = nil) -> URL? {
        candidates(home: home, searchPath: searchPath).first {
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.path, isDirectory: &directory) && !directory.boolValue
                && FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    /// The app's environment for a check: Claude Code never updates itself
    /// from one, and the opt-outs and the proxy the person keeps in its user
    /// settings apply as in their own sessions. The profile owns the sign-in.
    static func environment(_ base: [String: String], home: URL,
                            profile: ClaudeAccountProfile = ClaudeAccountProfile()) -> [String: String] {
        // Keep ordinary process settings, but never inherit a different login or routing.
        var environment = base
        for key in base.keys where key == "CLAUDECODE" || key.hasPrefix("CLAUDE_") || key.hasPrefix("ANTHROPIC_") {
            if !optOuts.contains(key) { environment[key] = nil }
        }
        environment["CLAUDE_CONFIG_DIR"] = profile.isDefault ? nil : profile.directory
        environment["DISABLE_AUTOUPDATER"] = "1"

        func overrides() -> [String: Any] {
            let file = profile.configurationURL(home: home).appending(path: "settings.json")
            guard let data = try? Data(contentsOf: file),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return root["env"] as? [String: Any] ?? [:]
        }
        let settings = overrides()
        for key in optOuts + networkSettings {
            switch settings[key] {
            case let text as String: environment[key] = text
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID():
                environment[key] = String(value.boolValue)
            case let value as NSNumber: environment[key] = value.stringValue
            default: continue
            }
        }
        return environment
    }

    static func limits(_ result: [String: Any], observed: Date) -> AgentLimits? {
        guard result["rate_limits_available"] as? Bool == true,
              let limits = result["rate_limits"] as? [String: Any] else { return nil }
        let periods: [(key: String, id: String, scope: String?)] = [
            ("five_hour", "fh", nil), ("seven_day", "sd", nil),
            ("seven_day_opus", "so", "Opus"), ("seven_day_sonnet", "sn", "Sonnet")
        ]
        let windows = periods.compactMap { period -> AgentLimitWindow? in
            guard let data = limits[period.key] as? [String: Any],
                  let percent = data["utilization"] as? NSNumber,
                  CFGetTypeID(percent) != CFBooleanGetTypeID(), percent.doubleValue.isFinite else { return nil }
            let resets = data["resets_at"].flatMap { $0 is NSNull ? nil : $0 }
            let end = (resets as? String).flatMap(AgentTimestamp.parse)
            guard resets == nil || end.map({ $0 > observed }) == true else { return nil }
            let session = period.key == "five_hour"
            return AgentLimitWindow(id: "claude." + period.id, kind: session ? .session : .weekly,
                                    minutes: session ? 300 : 10_080, scope: period.scope,
                                    usedPercent: min(100, max(0, percent.doubleValue)), resetsAt: end)
        }
        guard !windows.isEmpty else { return nil }
        return AgentLimits(provider: .claude, windows: windows, observedAt: observed, source: .account)
    }

    /// Expires each window without inventing zero usage after a reset. Remote
    /// work may already have spent part of the next window before we ask again.
    /// A window without a renewal lasts as it would in the Claude app's
    /// history: a session's length, or a day.
    static func current(_ reading: AgentLimits?, now: Date) -> AgentLimits? {
        guard var reading else { return nil }
        let age = now.timeIntervalSince(reading.observedAt)
        reading.windows.removeAll { window in
            if let resets = window.resetsAt { return resets <= now }
            return age >= (window.kind == .session ? TimeInterval(window.minutes ?? 300) * 60 : 86_400)
        }
        return reading.windows.isEmpty ? nil : reading
    }

    /// A cancellable, short-lived CLI invocation; pause/disable closes it too.
    final class Request {
        private let lock = NSLock()
        private var cancelled = false
        private var conversation: AgentCLIConversation?

        func cancel() {
            let active = lock.withLock { () -> AgentCLIConversation? in
                cancelled = true
                return conversation
            }
            active?.end()
        }

        func run(_ executable: URL, home: URL, environment: [String: String],
                 profile: ClaudeAccountProfile = ClaudeAccountProfile(),
                 timeout: TimeInterval = AgentClaudeServer.timeout) -> Result<Summary, Failure> {
            guard !lock.withLock({ cancelled }) else { return .failure(.unreachable) }
            guard profile.isAvailable(home: home) else { return .failure(.needsSignIn) }
            let started = Date()
            let identity = profile.read(home: home).identity
            let environment = AgentClaudeServer.environment(environment, home: home, profile: profile)
            let arguments = ["--print", "--input-format", "stream-json", "--output-format", "stream-json",
                "--verbose", "--no-session-persistence", "--tools", "", "--strict-mcp-config", "--mcp-config",
                "{\"mcpServers\":{}}", "--setting-sources", "", "--settings", "{\"disableAllHooks\":true}"]
            guard let channel = AgentCLIConversation(executable, arguments: arguments,
                                                     environment: environment, timeout: timeout) else { return .failure(.unreachable) }
            let accepted = lock.withLock { () -> Bool in
                guard !cancelled else { return false }
                conversation = channel
                return true
            }
            defer {
                channel.end()
                lock.withLock { conversation = nil }
            }
            guard accepted else { return .failure(.unreachable) }
            let handshake = ask(channel, id: "initialize", request: ["subtype": "initialize"])
            let usage = handshake.flatMap { _ in
                ask(channel, id: "usage", request: ["subtype": "get_usage", "skip_behaviors": true])
            }
            switch usage {
            case .failure(let reason): return .failure(reason)
            case .success(let result):
                guard !lock.withLock({ cancelled }) else { return .failure(.unreachable) }
                guard result["rate_limits_available"] as? Bool == true else { return .failure(.needsSignIn) }
                // The CLI persists its cache during shutdown.
                channel.end()
                channel.waitForExit(timeout: 3)
                return validate(result, profile: profile, home: home, identity: identity, started: started)
            }
        }

        private func validate(_ result: [String: Any], profile: ClaudeAccountProfile, home: URL,
                              identity: ClaudeAccountProfile.Identity?, started: Date) -> Result<Summary, Failure> {
            let saved = profile.read(home: home)
            guard !lock.withLock({ cancelled }), saved.identity == identity, profile.isAvailable(home: home) else {
                return .failure(.unreachable)
            }
            if let fetched = saved.usageFetched, started.timeIntervalSince(fetched) > AgentClaudeServer.reuse {
                return .failure(.unreachable)
            }
            guard let reading = AgentClaudeServer.limits(result, observed: min(Date(), saved.usageFetched ?? Date()))
            else { return .failure(.unreachable) }
            return .success(Summary(limits: reading, identity: identity))
        }

        private func ask(_ channel: AgentCLIConversation, id: String,
                         request: [String: Any]) -> Result<[String: Any], Failure> {
            let envelope: [String: Any] = ["type": "control_request", "request_id": id, "request": request]
            guard channel.send(envelope) else { return .failure(.unreachable) }

            // Other traffic, including replies to earlier requests, can precede our answer.
            func matchingReply() -> [String: Any]? {
                while let message = channel.next() {
                    guard message["type"] as? String == "control_response",
                          let reply = message["response"] as? [String: Any],
                          reply["request_id"] as? String == id else { continue }
                    return reply
                }
                return nil
            }

            guard let reply = matchingReply() else { return .failure(.unreachable) }
            if reply["subtype"] as? String == "success" {
                return .success(reply["response"] as? [String: Any] ?? [:])
            }
            let error = (reply["error"] as? String ?? "").lowercased()
            // Older versions report "Unsupported control request subtype".
            if error.contains("supported") || error.contains("unknown") { return .failure(.outdated) }
            let requiresLogin = ["auth", "login", "sign in"].contains { error.contains($0) }
            return .failure(requiresLogin ? .needsSignIn : .unreachable)
        }
    }
}
