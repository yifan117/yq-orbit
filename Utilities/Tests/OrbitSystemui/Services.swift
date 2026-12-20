// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

final class Awake {
    enum Sudoers {
        static var probes = 0
        static func isConfigured() -> Bool { probes += 1; return true }
    }
    enum DefaultsKey { case sleepDisabledFlag }
    final class UserDefaults {
        static let standard = UserDefaults()
        var recovery = true
        func set(_ value: Bool, forKey: DefaultsKey) { recovery = value }
    }
    var isTerminating = false, clamshellRestorePending = false, passwordlessClamshell = false
    var clamshellOperationGeneration = 2
    var isActive = true, clamshellPreferred = true, sessionPausedForScreenLock = false
    var enabled = false, sleep: Bool?
    func enableClamshell() { enabled = true }
    func sleepIfLidAlreadyClosed(synchronous: Bool) { sleep = synchronous }

    func check(_ suite: TestSuite) {
        refreshPasswordlessStatus()
        suite.expect(Sudoers.probes == 0, "probe is asynchronous")
        DispatchQueue.background.drain()
        suite.expect(Sudoers.probes == 1 && !passwordlessClamshell, "publish on main queue only")
        clamshellOperationGeneration += 1
        DispatchQueue.main.drain()
        suite.expect(!passwordlessClamshell, "expired probe ignored")
        refreshPasswordlessStatus()
        DispatchQueue.background.drain()
        DispatchQueue.main.drain()
        suite.expect(passwordlessClamshell, "current probe published")
        passwordlessClamshell = false
        refreshPasswordlessStatus()
        DispatchQueue.background.drain()
        clamshellRestorePending = true
        DispatchQueue.main.drain()
        suite.expect(!passwordlessClamshell, "restore started while probe in flight")
        passwordlessClamshell = true
        refreshPasswordlessStatus()
        suite.expect(DispatchQueue.background.jobs.isEmpty, "no probe during restore")
        let prefs = UserDefaults.standard
        finishClamshellRestore(ok: true, usedPasswordless: false, generation: 2, synchronous: true)
        suite.expect(clamshellRestorePending && passwordlessClamshell && prefs.recovery, "obsolete restore has no effect")
        finishClamshellRestore(ok: false, usedPasswordless: false, generation: 3, synchronous: true)
        suite.expect(!clamshellRestorePending && !passwordlessClamshell && prefs.recovery && sleep == nil && !enabled,
                     "failed authorised restore retains marker and suppresses sleep")
        for state in ["terminating", "inactive", "disabled", "locked", "active"] {
            isTerminating = state == "terminating"
            isActive = state != "inactive"
            clamshellPreferred = state != "disabled"
            sessionPausedForScreenLock = state == "locked"
            prefs.recovery = true
            clamshellRestorePending = true
            passwordlessClamshell = true
            sleep = nil
            enabled = false
            finishClamshellRestore(ok: true, usedPasswordless: true, generation: 3, synchronous: isTerminating)
            let resumes = state == "active"
            suite.expect(!prefs.recovery && !clamshellRestorePending && passwordlessClamshell && enabled == resumes
                         && sleep == (resumes ? nil : isTerminating), "session after restore, \(state)")
        }
    }
}

// Paths, symlinks and trash are all virtual, including /Applications.
enum Migration {
    static let oldName = "Old.app"
    struct URL {
        let path: String
        init(fileURLWithPath path: String) { self.path = path }
        func deletingLastPathComponent() -> URL { URL(fileURLWithPath: (path as NSString).deletingLastPathComponent) }
        func appendingPathComponent(_ leaf: String) -> URL { URL(fileURLWithPath: path + "/" + leaf) }
        func resolvingSymlinksInPath() -> URL { URL(fileURLWithPath: links[path] ?? path) }
        var standardizedFileURL: URL { self }
    }
    static var links: [String: String] = [:]
    struct Bundle {
        static var main = Bundle(url: URL(fileURLWithPath: "running"))!
        static var ids = ["running": "ours"]
        let bundleIdentifier: String?
        init?(url: URL) { bundleIdentifier = Self.ids[url.path] }
    }
    final class FileManager {
        static let `default` = FileManager()
        var trashed: [String] = []
        func fileExists(atPath path: String) -> Bool { Bundle.ids[path] != nil }
        func trashItem(at url: URL, resultingItemURL: URL?) throws { trashed.append(url.path) }
    }
    static func check(_ suite: TestSuite) {
        let app = URL(fileURLWithPath: "/Test/New.app")
        let nearby = "/Test/Old.app", global = "/Applications/Old.app"
        Bundle.ids[nearby] = "ours"
        Bundle.ids[global] = "other"
        links[nearby] = app.path
        retireStrayOldBundle(running: app)
        suite.expect(FileManager.default.trashed.isEmpty, "protect running alias and unrelated app")
        links[nearby] = "/Test/Archive.app"
        retireStrayOldBundle(running: app)
        suite.expect(FileManager.default.trashed == [nearby], "trash entry rather than symlink target")
        Bundle.ids[global] = "ours"
        retireStrayOldBundle(running: URL(fileURLWithPath: "/Applications/New.app"))
        suite.expect(FileManager.default.trashed == [nearby, global], "shared directory checked once")
    }
}

enum Thumbnails {
    struct Pixels { let width = 91, height = 47 }
    final class NSImage {
        let size: NSSize
        init(cgImage: Pixels, size: NSSize) { self.size = size }
    }
    static var currentGeneration = UUID()
    static var cancelled = true, attempts = 0, invalid = false
    static var stored: [String: NSImage] = [:]
    static func image(for url: URL, maxPixel: Int) -> NSImage? { stored[key(url, maxPixel) as String] }
    static func store(_ image: NSImage, for url: URL, maxPixel: Int) { stored[key(url, maxPixel) as String] = image }
    static func decodeCGThumbnail(url: URL, maxPixel: Int) -> Pixels? {
        attempts += 1
        if cancelled { currentGeneration = UUID() }
        return invalid ? nil : Pixels()
    }
    static func check(_ suite: TestSuite) {
        let url = URL(fileURLWithPath: "/fixture.png", isDirectory: false)
        let stale = currentGeneration
        suite.expect(loadSync(url: url, generation: stale) == nil && stored.isEmpty, "discard cancelled decode")
        suite.expect(loadSync(url: url, generation: stale) == nil && attempts == 1, "skip obsolete request")
        let hit = loadSync(url: url)
        suite.expect(hit?.size == NSSize(width: 91, height: 47), "unscoped request uses decoded size")
        suite.expect(loadSync(url: url, generation: stale) === hit && attempts == 2, "cached result precedes generation")
        cancelled = false
        invalid = true
        suite.expect(loadSync(url: url, maxPixel: 80) == nil && stored.count == 1, "distinct size, no negative cache")
        invalid = false
        suite.expect(loadSync(url: url, maxPixel: 80, generation: currentGeneration) != nil && stored.count == 2,
                     "fresh generation may retry failed size")
    }
}
