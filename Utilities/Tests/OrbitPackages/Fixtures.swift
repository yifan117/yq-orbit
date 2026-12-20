// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import SwiftUI
import Darwin

// Suite
// Models

enum DefaultsKey {
    static let appUpdatesRules = "rules", appUpdatesIncludeHomebrewApps = "packages"
    static let appUpdatesIncludeAppStore = "store", appUpdatesIncludeOnlineCatalog = "online"
    static let sleepDisabledFlag = "sleep"
}

enum InstalledApps {
    struct InstalledApp { let id: String, url: URL, isSystem: Bool }
    static func installedApplications() -> [InstalledApp] { fatalError("unexpected enumeration") }
    static func isSystemApplication(at url: URL) -> Bool { false }
}

let suite = TestSuite()
let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
let files = FileManager.default
@discardableResult
func directory(_ relative: String) throws -> URL {
    let url = home.appendingPathComponent(relative, isDirectory: true)
    try files.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

enum Inventory {
    static func NSHomeDirectory() -> String { home.path }
    static let systemLibrary = home.path + "/System/Library"
    static func hasLivingOwner(_ owner: String, installed: Set<String>) -> Bool { owner == "registered" }
    static func scanRoots(home: String) -> [URL] { [URL(fileURLWithPath: home + "/Library", isDirectory: true)] }

    // Redirect the system root, retaining the real package-aware enumerator.
    struct FileManager {
        static let `default` = Self()
        func local(_ url: URL) -> URL {
            url.path == "/Applications" ? home.appendingPathComponent("System/Applications") : url
        }
        func fileExists(atPath path: String) -> Bool {
            files.fileExists(atPath: local(URL(fileURLWithPath: path, isDirectory: true)).path)
        }
        func enumerator(at root: URL, includingPropertiesForKeys keys: [URLResourceKey],
                        options: Foundation.FileManager.DirectoryEnumerationOptions) -> Foundation.FileManager.DirectoryEnumerator? {
            files.enumerator(at: local(root), includingPropertiesForKeys: keys, options: options)
        }
    }
    // Discovery
    // Cleaner
    // Removal

    static func run() throws {
        let app = try directory("Applications/Vendor/Test.app")
        try directory("Applications/Vendor/Test.app/Contents/Helper.app")
        try directory("Applications/Excluded.APP")
        suite.expect(folderApplicationPaths() == [app.path], "skip missing roots, package descendants and uppercase extensions")
        let system = try directory("System/Applications/System.app")
        suite.expect(folderApplicationPaths() == [system.path, app.path], "system apps precede user apps")

        func retained(_ url: URL) -> Bool {
            hasLivingLeftoverOwner("unregistered", at: url, installed: ["io.artist.ink"])
        }
        let folder = try directory("Library/Application Support/Artist.io")
        let nested = try directory("Library/Application Support/Vendor/Artist.io")
        let domain = try directory("System/Library/Application Support").appendingPathComponent("Artist.io")
        suite.expect(retained(folder) && retained(domain) && !retained(nested), "protect direct shared folders and unreadable types")
        try Data().write(to: domain)
        suite.expect(!retained(domain) && hasLivingLeftoverOwner("registered", at: domain, installed: []),
                     "a file needs actual ownership, not domain resemblance")

        let root = home.appendingPathComponent("Library")
        let outside = try directory("Library-extra/Item")
        let link = root.appendingPathComponent("Link")
        try files.createSymbolicLink(at: link, withDestinationURL: folder)
        let through = link.appendingPathComponent("Child")
        try directory("Library/Application Support/Artist.io/Child")
        func safe(_ item: URL, target: URL? = app, allowed: Bool = true, observed: URL? = nil) -> Bool {
            removalIsStillSafe(item, expectedIdentity: UninstallerSupport.fileIdentity(at: observed ?? item)!,
                               allowedPaths: allowed ? [item.path] : [], targetURL: target)
        }
        suite.expect(safe(folder) && safe(app) && !safe(outside) && !safe(root), "only the app and strict root descendants qualify")
        suite.expect(!safe(folder, target: nil) && !safe(folder, allowed: false) && !safe(folder, observed: app),
                     "require an active selection, allowlist and matching identity")
        suite.expect(!safe(link, target: link) && !safe(link) && !safe(through)
                     && !UninstallerSupport.removalPathIsSafe(through, within: link)
                     && !UninstallerSupport.removalPathIsSafe(root.appendingPathComponent("gone"), within: root),
                     "reject symlinks at every level and disappeared entries")
        let wrapped = app.appendingPathComponent("WrappedBundle")
        for target in ["Wrapper/Foo.app", "Wrapper/Sub/Foo.app", "WrapperFake/Foo.app", "Wrapper/../Foo.app",
                       "Wrapper/Foo.APP", "Wrapper/Foo.app/", "/Wrapper/Foo.app"] {
            try files.createSymbolicLink(atPath: wrapped.path, withDestinationPath: target)
            let result = UninstallerSupport.wrappedBundleURL(in: app)
            let expected = ["Wrapper/Foo.app", "Wrapper/Sub/Foo.app"].contains(target) ? app.appendingPathComponent(target).path : nil
            suite.expect(result?.path == expected, "wrapper target \(target)")
            try files.removeItem(at: wrapped)
        }
        try checkMove()
    }

    static func checkMove() throws {
        let source = try directory("Applications/Ink.app")
        let plist = try directory("Applications/Ink.app/Contents").appendingPathComponent("Info.plist")
        try PropertyListEncoder().encode(["CFBundleIdentifier": "org.example.ink", "CFBundlePackageType": "APPL"]).write(to: plist)
        let inode = UninstallerSupport.fileIdentity(at: source)!.inode
        let trash = try directory(".Trash").appendingPathComponent("Ink 2.app", isDirectory: true)
        try files.moveItem(at: source, to: trash)
        func moved(_ path: String, as id: UInt64? = nil) -> Bool {
            UninstallerSupport.TrashMove(from: home.appendingPathComponent(path), to: trash,
                                         inode: id ?? inode, home: home) != nil
        }
        suite.expect(moved("Applications/Ink.app") && !moved("Applications/Ink.app", as: inode &+ 1),
                     "a renamed app must match the witnessed inode")
        try directory("Applications/.hidden")
        suite.expect(!moved("Applications/.hidden/Ink.app") && !moved("Applications/Excluded.APP/Ink.app")
                     && !moved("Library/Ink.app"), "hidden, nested and non-installation origins are ineligible")
        try directory("Applications/Ink.app")
        suite.expect(!moved("Applications/Ink.app"), "a replacement invalidates the witnessed move")
    }
}

enum ProcessIdentity {
    static var reads = 0
    static func proc_pidinfo(_ pid: pid_t, _ flavor: Int32, _ arg: UInt64, _ info: inout proc_bsdinfo,
                             _ size: Int32) -> Int32 {
        info.pbi_ppid = 7
        info.pbi_start_tvsec = 3
        info.pbi_start_tvusec = 42
        return pid == 1 ? size - 1 : size
    }
    static func proc_pidpath(_ pid: pid_t, _ buffer: UnsafeMutableRawPointer, _ count: UInt32) -> Int32 {
        reads += 1
        guard pid != 2 else { return 0 }
        return "/Ink".withCString { Int32(strlcpy(buffer.assumingMemoryBound(to: CChar.self), $0, Int(count))) }
    }
    // Identity
    static func run() {
        suite.expect(currentStartTime(pid: 1, expectedPath: "/Ink") == nil
                     && currentStartTime(pid: 3, expectedParent: 8, expectedPath: "/Ink") == nil
                     && currentStartTime(pid: 2, expectedPath: "Ink") == 3_000_042 && reads == 0,
                     "short reads and changed parents fail before path lookup, bare names skip it")
        suite.expect(currentStartTime(pid: 2, expectedPath: "/Ink") == nil
                     && currentStartTime(pid: 3, expectedPath: "/INK") == nil
                     && currentStartTime(pid: 3, expectedParent: 7, expectedPath: "/Ink") == 3_000_042
                     && reads == 3, "require a readable, exact executable path")
    }
}

enum Recovery {
    static var actions = [String]()
    static var flagged = true, direct = false, admin = false
    static var reports = [Int]()
    struct UserDefaults {
        static let standard = Self()
        func bool(forKey key: String) -> Bool { flagged }
    }
    struct L10n {
        static let shared = Self()
        var s: Self { self }
        let adminPromptRecover = "recover"
    }
    enum Shell {
        static func run(_ path: String, _ arguments: [String]) -> (status: Int, output: String) {
            precondition(path == "/usr/bin/pmset" && arguments == ["-g"])
            actions.append("probe")
            let value = reports.removeFirst()
            return (value < 0 ? 1 : 0, "SleepDisabled \(value)")
        }
    }
    enum Sudoers {
        static func pmsetDisableSleep(_ disable: Bool) -> Bool {
            precondition(!disable)
            actions.append("direct")
            return direct
        }
    }
    enum AdminShell {
        static func runSync(_ command: String, prompt: String) -> Bool {
            precondition(command == "pmset disablesleep 0" && prompt == "recover")
            actions.append("admin")
            return admin
        }
    }
    // Sleep
    static func run() {
        func check(_ values: [Int], _ expected: Bool, _ steps: [String]) {
            reports = values
            actions = []
            suite.expect(restoreSleepBeforeRemoval() == expected && actions == steps && reports.isEmpty,
                         "sleep reports \(values) expected \(steps), got \(actions)")
        }
        flagged = false
        check([], true, [])
        flagged = true
        check([0], true, ["probe"])
        direct = true
        check([-1], true, ["probe", "direct"])
        direct = false
        check([1], false, ["probe", "direct", "admin"])
        admin = true
        let all = ["probe", "direct", "admin", "probe"]
        check([-1, 0], true, all)
        check([1, -1], false, all)
        check([1, 1], false, all)
    }
}

final class Installer {
    typealias Candidate = String
    typealias DiskImageInstallerStrings = String
    final class DispatchQueue {
        static let main = DispatchQueue()
        var pending: (() -> Void)?
        func async(_ action: @escaping () -> Void) { precondition(pending == nil); pending = action }
        func drain() { let action = pending; pending = nil; action!() }
    }
    struct NSWorkspace {
        static let shared = Self()
        func activateFileViewerSelecting(_ urls: [URL]) {
            precondition(urls == [home])
            events.append("reveal")
        }
    }
    static var events = [String]()
    let workQueue = DispatchQueue()
    var dismiss: (() -> Void)?
    private var outcome = InstallOutcome.installedKeepingDownload
    private var destination: URL? = home
    private func showProgress(for candidate: Candidate, strings: String) { Self.events.append("show") }
    private func hideProgress() { Self.events.append("hide") }
    private func install(_ candidate: Candidate, trashingDownload: Bool, useUserApplications: Bool) -> InstallResult {
        precondition(candidate == "Ink" && trashingDownload && !useUserApplications)
        Self.events.append("copy")
        return InstallResult(outcome: outcome, destinationURL: destination)
    }
    private func present(result: InstallResult, candidate: Candidate, completion: @escaping () -> Void) {
        Self.events.append("present")
        dismiss = completion
    }
    private func finishCurrentCandidate() { Self.events.append("finish") }
    // Install
    static func run() {
        func check(_ outcome: InstallOutcome, reveal: Bool = true, destination: URL? = home, opens: Bool) {
            let installer = Installer()
            installer.outcome = outcome
            installer.destination = destination
            events = []
            installer.beginInstall("Ink", strings: "", trashingDownload: true, revealingApp: reveal, useUserApplications: false)
            suite.expect(events == ["show"], "progress before worker dispatch")
            installer.workQueue.drain()
            suite.expect(events == ["show", "copy"], "result waits for main queue")
            DispatchQueue.main.drain()
            let shown = ["show", "copy", "hide", "present"]
            suite.expect(events == shown, "presentation waits for dismissal")
            installer.dismiss?()
            suite.expect(events == shown + (opens ? ["reveal", "finish"] : ["finish"]), "reveal eligible results before advancing")
        }
        check(.installedKeepingMount, opens: true)
        check(.failed(.copy), opens: false)
        check(.installed(downloadTrashed: true), reveal: false, opens: false)
        check(.installedKeepingDownload, destination: nil, opens: false)
    }
}

@dynamicMemberLookup
final class Strings {
    var s: Strings { self }
    var labels = [String]()
    subscript(dynamicMember name: String) -> String { labels.append(name); return name }
}

struct Screen {
    enum Frequency { case off, daily }
    struct Cleaner { func scan(attended: Bool, host: UUID?) { fatalError("unexpected scan") } }
    struct Permissions { var fullDiskAccess = true }
    struct Scheduler { var nextFire: Date? }
    struct NSWorkspace {
        static let shared = Self()
        func open(_ url: URL) { fatalError("unexpected settings launch") }
    }
    let l10n = Strings(), cleaner = Cleaner(), scanHost: UUID? = nil
    var compact = false, whatsAppEnabled = false, notificationsDenied = true
    var permissions = Permissions(), scheduler = Scheduler()
    var scheduleFrequency = Frequency.off
    @Binding var scheduleNotify: Bool
    var lastAutoRun = 0.0
    static let nextRunFormatter = DateFormatter()
    var lastRunLine: String { l10n.previous }
    func SparkleGlyph(size: CGFloat) -> Text { Text(l10n.glyph) }
    func FullDiskAccessNote(compact: Bool) -> Text { Text(l10n.access) }
    var scheduleCard: Text { Text(l10n.schedule) }
    var screenshotsCard: Text { Text(l10n.screenshots) }
    var whatsAppCard: Text { Text(l10n.downloads) }
    var whatsAppOptInCard: Text { Text(l10n.optIn) }
    var weekdayPicker: Text { Text("weekday") }
    var timePickers: Text { Text("time") }
    // CleanerView

    static func run() {
        var screen = Screen(scheduleNotify: .constant(true))
        let intro = ["glyph", "cleanerIntroTitle", "cleanerIntroCaption", "cleanerScan", "schedule", "screenshots"]
        for compact in [false, true] {
            for enabled in [false, true] {
                screen.compact = compact
                screen.whatsAppEnabled = enabled
                screen.permissions.fullDiskAccess = enabled
                screen.l10n.labels = []
                _ = screen.idleState
                let cards = compact ? (enabled ? ["downloads"] : []) : (enabled ? [] : ["optIn"])
                suite.expect(screen.l10n.labels == intro + cards + (enabled ? [] : ["access"]),
                             "idle content for compact=\(compact), enabled=\(enabled)")
            }
        }
        func check(_ labels: [String]) {
            screen.l10n.labels = []
            _ = screen.scheduleDetails
            suite.expect(screen.l10n.labels == labels, "schedule expected \(labels), got \(screen.l10n.labels)")
        }
        check([])
        screen.scheduleFrequency = .daily
        let toggle = ["cleanerScheduleNotifyToggle"]
        check(toggle + ["cleanerNotifDenied", "cleanerNotifOpenSettings"])
        screen.notificationsDenied = false
        screen.scheduler.nextFire = Date(timeIntervalSince1970: 123)
        screen.lastAutoRun = 1
        check(toggle + ["cleanerScheduleNextFormat", "previous"])
        screen = Screen(scheduleFrequency: .daily, scheduleNotify: .constant(false))
        check(toggle)
    }
}

OrbitPackagesRegressionTests.run(suite)
try Inventory.run()
ProcessIdentity.run()
Recovery.run()
Installer.run()
Screen.run()
suite.finish()
