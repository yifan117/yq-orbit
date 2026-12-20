// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Check local account selection and isolated transcript access.

import Combine
import Foundation

enum OrbitProfilesRegressionTests {
    static func run(_ suite: TestSuite) {
        let manager = FileManager.default
        let scratch = ProcessInfo.processInfo.environment["TMPDIR"] ?? manager.temporaryDirectory.path
        let root = AgentLogRoot.canonical(URL(fileURLWithPath: scratch, isDirectory: true))
        let home = root.appending(path: "profiles-\(UUID())")
        do {
            try manager.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: home) }
            codex(suite, home: home)
            try history(suite, home: home)
            try selection(suite, home: home)
            try transcripts(suite, home: home)
        } catch {
            suite.expect(false, "Creating profile fixtures failed with \(error)")
        }
        let watcher = AgentLogWatcher(queue: .main) { _, _ in suite.expect(false, "empty watch delivered an event") }
        suite.expect(!watcher.start([]), "an empty watch has no active stream")
    }

    // Keep edits in memory. Synchronisation while hidden must never launch a check.
    private final class SavedProfiles: UserDefaults {
        var profiles = ""
        override func string(forKey key: String) -> String? {
            key == DefaultsKey.notchAgentsCodexProfiles ? profiles : nil
        }
    }

    private static func codex(_ suite: TestSuite, home: URL) {
        let defaults = SavedProfiles()
        let service = CodexProfileLimitsService(defaults: defaults, reader: { _, _, _ in
            suite.expect(false, "a hidden account list started a check")
            return .failure(.cancelled)
        }, loginShellPath: { nil })
        var a = CodexAccountProfile(id: UUID().uuidString, name: "One", directory: home.appending(path: "a").path)
        let b = CodexAccountProfile(id: UUID().uuidString, name: "Two", directory: home.appending(path: "b").path)
        var publications = 0
        let subscription = service.$states.sink { _ in publications += 1 }
        defer { subscription.cancel() }
        defaults.profiles = CodexAccountProfile.encode([a, b])
        service.synchronize()
        service.synchronize()
        suite.expect(publications == 2, "unchanged profiles do not republish the initial list")
        a.name = "Renamed"
        defaults.profiles = CodexAccountProfile.encode([b, a])
        service.synchronize()
        suite.expect(service.states.map(\.profile) == [b, a] && service.timer == nil,
                     "a rename and reorder publish the saved order without scheduling work")
        defaults.profiles = "invalid"
        service.synchronize()
        suite.expect(service.states.isEmpty, "invalid saved profiles clear prior cards")
    }

    private static func history(_ suite: TestSuite, home: URL) throws {
        let url = AgentClaudeAppUsage.historyURL(home: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let mixed = #"{"version":1,"samples":[{"t":3000,"org":"b","fh":3},{"t":2000,"org":"a","fh":2},{"t":1000,"fh":1}]}"#
        try Data(mixed.utf8).write(to: url)
        var login = ClaudeAccountProfile.Reading()
        login.identity = .init(account: "fixture", email: nil, organization: "a")
        let first = AgentClaudeAppUsage.history(home: home, profile: login)
        suite.expect(first?.samples.compactMap { $0.used["fh"] } == [1, 2], "history admits untagged and matching samples")
        try Data("malformed".utf8).write(to: url, options: .atomic)
        let invalid = AgentClaudeAppUsage.history(home: home, profile: login, reusing: first)
        suite.expect(invalid?.samples.isEmpty == true, "a malformed replacement displaces a cached version")
        try Data(mixed.utf8).write(to: url, options: .atomic)
        login.identity = .init(account: "fixture", email: nil, organization: nil)
        suite.expect(AgentClaudeAppUsage.history(home: home, profile: login)?.samples.isEmpty == true,
                     "a partial login cannot select the untagged subset of mixed history")
        login.identity = nil
        let desktop = AgentClaudeAppUsage.history(home: home, profile: login)
        suite.expect(desktop?.samples.count == 3, "a desktop-only login can read the whole file")
        login.rejected = true
        suite.expect(AgentClaudeAppUsage.history(home: home, profile: login, reusing: desktop) == nil,
                     "a rejected login cannot reuse the same history version")
        let original = home.appending(path: "original")
        try FileManager.default.moveItem(at: url, to: original)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: original)
        login.rejected = false
        suite.expect(AgentClaudeAppUsage.history(home: home, profile: login, reusing: desktop) == nil,
                     "a link to the cached file cannot authorise a read")
    }

    private static func selection(_ suite: TestSuite, home: URL) throws {
        let manager = FileManager.default
        let group = home.appending(path: ".claude-team")
        let child = group.appending(path: "work")
        try manager.createDirectory(at: child, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data("{}".utf8).write(to: child.appending(path: ".claude.json"))
        let profile = ClaudeAccountProfile(directory: child.path)
        suite.expect(profile.isAvailable(home: home), "a private group can supply a saved profile")
        let settings = #"{"env":{"HTTPS_PROXY":"proxy","HTTP_PROXY":[],"DISABLE_TELEMETRY":false,"DISABLE_ERROR_REPORTING":2,"PATH":"ignored","ANTHROPIC_API_KEY":"ignored"}}"#
        try Data(settings.utf8).write(to: child.appending(path: "settings.json"))
        let base = ["PATH": "/fixture", "HTTP_PROXY": "keep", "CLAUDECODE": "1", "CLAUDE_CONFIG_DIR": "wrong",
                    "ANTHROPIC_API_KEY": "wrong", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"]
        let result = AgentClaudeServer.environment(base, home: home, profile: profile)
        suite.expect(result == ["PATH": "/fixture", "HTTP_PROXY": "keep", "HTTPS_PROXY": "proxy",
                                "CLAUDE_CONFIG_DIR": child.path, "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
                                "DISABLE_AUTOUPDATER": "1", "DISABLE_TELEMETRY": "false", "DISABLE_ERROR_REPORTING": "2"],
                     "only supported scalar settings override the sanitised environment")
        let moved = home.appending(path: "moved")
        try manager.moveItem(at: group, to: moved)
        try manager.createSymbolicLink(at: group, withDestinationURL: moved)
        suite.expect(!profile.isAvailable(home: home) && profile.read(home: home).rejected,
                     "a replaced group cannot redirect a saved profile to the original metadata")
    }

    private static func transcripts(_ suite: TestSuite, home: URL) throws {
        let manager = FileManager.default
        let folder = home.appending(path: "project/log")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in ["visible", ".private", "会話"] { try Data().write(to: folder.appending(path: file)) }
        try manager.createSymbolicLink(at: home.appending(path: "alias"), withDestinationURL: folder)
        let access = CursorTranscriptAccess(root: home)
        suite.expect(access.entries(at: ["project", "log"]).sorted() == ["visible", "会話"],
                     "directory enumeration preserves valid non-ASCII names and drops hidden entries")
        for path in [["project/log"], ["alias"], ["project", ".."], ["project", "log\0tail"], ["", "project"]] {
            suite.expect(access.entries(at: path).isEmpty, "reject invalid transcript components \(path)")
        }
    }
}
