// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation
import SwiftUI

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
enum DefaultsKey {
    static let appUpdatesRules = "rules", appUpdatesIncludeHomebrewApps = "brew"
    static let appUpdatesIncludeAppStore = "store", appUpdatesIncludeOnlineCatalog = "catalog"
    static let updateLastInstallFailure = "failed"
}
enum AppUpdateFeedSupport { struct Feed: Hashable {} }
// insert records

typealias Support = AppUpdatesSupport
func checkCatalog() {
    for (offered, installed, build, expected) in [
        ("1.2-009", "1.2.0", "", "1.2"), ("1.2-09", "1.2", "", "1.2-09"),
        ("1.2-123", "1.2.1", "", "1.2-123"), ("1.2-123", "1.2-0", "", "1.2-123"),
        ("1.2+123", "v1.2", "01.02.0122 ", "1.2-123"), ("1.2-123", "1.2", "1.3.122", "1.2"),
        ("1.2-123", "1.2", "99", "1.2"), ("1.2-123", "1.2", "124", "1.2"),
        ("1.2-１２３", "1.2", "", "1.2-１２３"), ("1..2-123", "1", "", "1..2-123"),
        ("1.2-123456789012345678901", "1.2", "123456789012345678900", "1.2-123456789012345678901")
    ] {
        precondition(Support.catalogRelease(offered, installedVersion: installed, installedBuild: build) == expected)
    }
    let data = Data(#"""
    [{"token":"test","version":"1","artifacts":[{"uninstall":[
      {"quit":"one","delete":["/Applications/A.app","~/Applications/B.app","/Applications/A?.app",
        "/Applications/[AB].app","/Applications/Sub/C.app","/Applications/*.app","/tmp/D.app"]},
      {"quit":["two","one"],"delete":"/Applications/Other.app"},
      {"quit":false,"delete":["/Applications/Bad.app",42]}]}]}]
    """#.utf8)
    let row = Support.parseOnlineCatalog(data)?.first
    precondition(row?.appNames == ["A.app", "B.app", "Other.app"] && row?.bundleIDs == ["one", "two"])
}

final class Store {
    // insert store
    var items: [Support.Item] = []
    var events: [String] = []
    func startUpgrade(_ tokens: [String]) { events += tokens }
    func handOff(_ url: URL) { events.append(url.absoluteString) }
    func storeEntries(for apps: [Support.InstalledApp], country: String?, preferStoreIDs: Bool,
                      mayQuery: () -> Bool, completion: @escaping ([String: Support.StoreEntry]) -> Void) {
        precondition(country == "AU")
        events.append(apps.map(\.name).joined())
        guard mayQuery() else { return completion([:]) }
        func entry(_ id: String, _ version: String) -> Support.StoreEntry {
            .init(bundleID: id, version: version, minimumOSVersion: nil, page: nil)
        }
        completion(preferStoreIDs ? ["A": entry("A", "2")] : ["B": entry("B", "3"), "A": entry("A", "9")])
    }

    func run() {
        let apps = ["A", "B", "C"].map {
            Support.InstalledApp(name: $0, bundleID: $0, path: $0, version: "1",
                                 isFromAppStore: true, storeID: $0 == "C" ? nil : "42")
        }
        for allowRetry in [true, false] {
            events = []
            var queries = 0
            storeFindings(for: apps, country: "AU", mayQuery: { queries += 1; return queries == 1 || allowRetry },
                          operatingSystemVersion: "14") { result in
                precondition(!result.available && result.uncheckedApps.map(\.name) == (allowRetry ? ["C"] : ["B", "C"]))
                precondition(result.items.map(\.latestVersion) == (allowRetry ? ["2", "3"] : ["2"]))
                self.events.append("done")
            }
            precondition(events == ["ABC", "B", "done"] && queries == 2)
        }
        events = []
        storeFindings(for: [apps[0]], country: "AU", mayQuery: { true }, operatingSystemVersion: "14") {
            precondition($0.available && $0.uncheckedApps.isEmpty)
            self.events.append("done")
        }
        precondition(events == ["A", "done"])
        events = []
        func item(_ source: Support.Source, token: String? = nil, path: String? = nil,
                  page: String? = nil) -> Support.Item {
            .init(id: "row", source: source, name: "Fixture", installedVersion: "1", latestVersion: "2",
                  token: token, bundlePath: path, storePage: page)
        }
        items = [item(.packageManager), item(.packageManager, token: "brew"), item(.onlineCatalog),
                 item(.onlineCatalog, path: "/Test App.app"), item(.appStore), item(.appStore, page: "store://app")]
        update(item(.packageManager, token: "stale"))
        items.forEach(update)
        precondition(events == ["brew", "file:///Test%20App.app", "macappstore://showUpdatesPage", "store://app"])
    }
}

func checkSession() {
    let result = BoundedProcessRunner.runInNewSession("/bin/sh",
        ["-c", #"read input && exit 1; printf "%s" "$1"; printf "%s" "$VALUE" >&2; exit 7"#, "fixture", "a b"],
        timeout: 5, maxOutputBytes: 64, environment: ["VALUE": "=c"])
    precondition(!result.timedOut && result.status == 7 && String(decoding: result.output, as: UTF8.self) == "a b=c")
    let missing = BoundedProcessRunner.runInNewSession(root.appendingPathComponent("missing").path, [],
                                                     timeout: 5, maxOutputBytes: 64, environment: [:])
    precondition(missing.status == -1 && !missing.timedOut)
}

enum Termination {
    // insert kill
    static var matches = [Bool]()
    static var calls = [String]()
    static var errno: Int32 = 0
    private static func identityMatches(_ target: KillTarget) -> Bool { matches.removeFirst() }
    static func recordSignal(_ pid: pid_t, _ signal: Int32) -> Int32 {
        calls.append(String(signal))
        return errno == 0 ? 0 : -1
    }
    struct NSRunningApplication {
        enum Policy { case regular, accessory }
        static var policy: Policy = .regular
        var activationPolicy: Policy { Self.policy }
        var isTerminated = false
        init?(processIdentifier: pid_t) { calls.append("lookup") }
        func terminate() -> Bool { calls.append("quit"); return false }
        func forceTerminate() -> Bool { calls.append("force"); return true }
    }
    static func run() {
        func attempt(_ checks: [Bool], _ force: Bool, _ expected: DirectKillResult, _ actions: [String]) {
            matches = checks
            calls = []
            let outcome = attemptDirectKill(target: KillTarget(pid: 42, startedAt: 1), force: force)
            precondition(outcome == expected && calls == actions && matches.isEmpty)
        }
        attempt([false], false, .stale, [])
        attempt([true, false], true, .stale, ["lookup"])
        attempt([true, true], false, .failed, ["lookup", "quit"])
        attempt([true, true], true, .killed, ["lookup", "force"])
        NSRunningApplication.policy = .accessory
        attempt([true, false], false, .stale, ["lookup"])
        attempt([true, true], true, .killed, ["lookup", String(SIGKILL)])
        for (error, expected) in [(EPERM, DirectKillResult.needsAdmin), (ESRCH, .alreadyGone), (EINVAL, .failed)] {
            errno = error
            attempt([true, true], false, expected, ["lookup", String(SIGTERM)])
        }
    }
}

// Deterministically pause between the worker and main callbacks.
final class Queue {
    static let main = Queue(), worker = Queue()
    enum QoS { case utility }
    static func global(qos: QoS) -> Queue { worker }
    var jobs: [() -> Void] = []
    func async(_ job: @escaping () -> Void) { jobs.append(job) }
    func step() { jobs.removeFirst()() }
    func asyncAfter(deadline: DispatchTime, execute: @escaping () -> Void) { async(execute) }
}

final class Mount {
    typealias DispatchQueue = Queue
    // insert mount
    typealias Candidate = URL
    var mountObserver: Bool? = true
    var processingMounts = Set<String>()
    var pending = [URL]()
    var prompts = 0
    let workQueue = Queue.worker
    var valid = false
    func candidate(mountedAt url: URL) -> Candidate? { valid ? url : nil }
    func presentNextCandidate() { prompts += 1 }

    func run() {
        for state in ["invalid", "stopped", "valid"] {
            valid = state != "invalid"
            mountObserver = true
            inspect(mountURL: root)
            workQueue.step()
            inspect(mountURL: root.appendingPathComponent(".", isDirectory: true))
            precondition(workQueue.jobs.isEmpty && processingMounts.count == 1)
            if state == "stopped" { mountObserver = nil }
            Queue.main.step()
            precondition(processingMounts.isEmpty && prompts == (state == "valid" ? 1 : 0))
        }
        precondition(pending == [root])
    }
}

enum Removal {
    // insert preferences
    typealias DispatchQueue = Queue
    // insert cleanup
    static let bundleID = "test.app"
    static var events = [String]()
    static func NSHomeDirectory() -> String { "/fixture" }
    struct UserDefaults {
        static let standard = Self()
        func removePersistentDomain(forName id: String) { events.append(id) }
    }
    enum FinderNewFileExchange { static func removeSnapshot() { events.append("snapshot") } }
    struct FileManager {
        static let `default` = Self()
        func removeItem(atPath path: String) throws {
            events.append(path)
            throw CocoaError(.fileNoSuchFile)
        }
    }
    enum UninstallerSupport {
        static var absent = true
        static func isConfirmedAbsent(at url: URL) -> Bool { absent }
    }
    struct CommandBarService {
        static let shared = Self()
        static func spotlightApplicationPaths() -> [String] { ["copy"] }
        func hasStoredApplicationState(bundleID: String) -> Bool { bundleID == Removal.bundleID }
        func removeApplicationState(bundleIDs: Set<String>, urls: [URL], remainingBundleIDs: Set<String>) {
            precondition(urls == [root] && bundleIDs == remainingBundleIDs)
            events.append(bundleIDs.isEmpty ? "path" : "shared")
        }
    }
    struct InstalledApps {
        let bundleID: String?
        static func installedApplications(includeSystemApplications: Bool, spotlightPaths: [String]) -> [Self] {
            precondition(includeSystemApplications && spotlightPaths == ["copy"])
            events.append("scan")
            return [Self(bundleID: Removal.bundleID)]
        }
    }
    static func run() {
        removePreferences()
        precondition(events == [bundleID, "snapshot"] + ["Preferences/test.app.plist",
            "Saved Application State/test.app.savedState", "Application Support/test.app", "Caches/test.app",
            "HTTPStorages/test.app", "HTTPStorages/test.app.binarycookies"].map { "/fixture/Library/" + $0 })
        events = []
        for id in ["unknown", bundleID, bundleID] {
            removeCommandBarState(ofRemovedAppAt: root, bundleID: id)
            Queue.worker.step()
            if events.contains("shared") { UninstallerSupport.absent = false }
            Queue.main.step()
        }
        precondition(events == ["path", "scan", "shared", "scan"])
    }
}

final class Terminal {
    typealias DispatchQueue = Queue
    // insert terminal
    static let script = root.appendingPathComponent("fixture.command")
    var errorMessage: String?
    enum HomebrewTerminalScript {
        static func write(command: String) throws -> URL {
            if command.isEmpty { throw CocoaError(.fileWriteUnknown) }
            try Data(command.utf8).write(to: script)
            return script
        }
    }
    final class NSWorkspace {
        static let shared = NSWorkspace()
        struct OpenConfiguration {}
        var error: Error?
        func open(_ url: URL, configuration: OpenConfiguration, completion: (Bool, Error?) -> Void) {
            precondition(url == script)
            completion(false, error)
        }
    }
    func run() {
        var opens = 0
        openTerminal(command: "") { opens += 1 }
        precondition(errorMessage != nil && Queue.main.jobs.isEmpty)
        errorMessage = nil
        NSWorkspace.shared.error = CocoaError(.fileReadUnknown)
        openTerminal(command: "fixture") { opens += 1 }
        precondition(errorMessage == nil && FileManager.default.fileExists(atPath: Self.script.path))
        Queue.main.step()
        precondition(errorMessage != nil && opens == 0 && !FileManager.default.fileExists(atPath: Self.script.path))
        var temporary: Terminal? = Terminal()
        temporary?.openTerminal(command: "fixture")
        let released = { [weak temporary] in temporary == nil }
        temporary = nil
        precondition(released())
        Queue.main.step()
        precondition(!FileManager.default.fileExists(atPath: Self.script.path))
        NSWorkspace.shared.error = nil
        openTerminal(command: "fixture") { opens += 1 }
        precondition(opens == 0)
        Queue.main.step()
        precondition(opens == 1 && FileManager.default.fileExists(atPath: Self.script.path))
    }
}

enum UpdateInstallerSupport {
    // insert markers
}
final class Installer {
    typealias DispatchQueue = Queue
    // insert installer
    static var installResultURL: URL? = root.appendingPathComponent("verdict")
    final class Files: Foundation.FileManager, @unchecked Sendable {
        var writable = true
        override func isWritableFile(atPath path: String) -> Bool { writable }
    }
    enum FileManager { static let `default` = Files() }
    struct Bundle { static let main = Self(); let bundlePath = root.appendingPathComponent("App.app").path }
    final class UserDefaults {
        static let standard = UserDefaults()
        var code: String?
        func string(forKey key: String) -> String? { code }
        func set(_ value: String, forKey key: String) { code = value }
        func removeObject(forKey key: String) { code = nil }
    }
    enum AppInfo { static var isDeveloperBuild = false }
    struct L10n {
        static let shared = Self()
        var s: Self { self }
        let updateNotifyTitle = "Update", updateInstallFailedBody = "Failed"
    }
    enum Notifier {
        static var notices = [String]()
        static func post(title: String, body: String) { notices.append(body) }
    }
    var calls = [String]()
    func abortInstall(dmgPath: String, offered: String?) { calls.append("abort") }
    func check(manual: Bool) { precondition(!manual); calls.append("check") }
    func launchUserInstaller(_ app: String, _ dmg: String, _ pid: Int32, _ path: String, _ version: String) {
        calls.append("user-" + version)
    }
    func launchAdminInstaller(_ app: String, _ dmg: String, _ pid: Int32, _ path: String, _ version: String) {
        precondition(app == Bundle.main.bundlePath && dmg == "disk" && pid == ProcessInfo.processInfo.processIdentifier)
        precondition(path == Self.installResultURL?.path && !FileManager.default.fileExists(atPath: path))
        calls.append("admin-" + version)
    }
    func run() throws {
        let result = Self.installResultURL!, progress = result.appendingPathExtension("progress")
        let defaults = UserDefaults.standard
        defaults.code = "fail-copy"
        try Data("fail-swap".utf8).write(to: progress)
        consumeInstallResult()
        precondition(defaults.code == "fail-copy" && !FileManager.default.fileExists(atPath: progress.path))
        try Data(" fail-swap\n".utf8).write(to: result)
        consumeInstallResult()
        precondition(defaults.code == "fail-swap" && Notifier.notices == ["Failed (fail-swap)"] && calls.isEmpty)
        Queue.main.step()
        try Data().write(to: result)
        try Data().write(to: progress)
        launchInstaller(dmgPath: "disk", offered: nil)
        precondition(FileManager.default.fileExists(atPath: result.path))
        launchInstaller(dmgPath: "disk", offered: "2")
        precondition(!FileManager.default.fileExists(atPath: progress.path))
        AppInfo.isDeveloperBuild = true
        try Data("fail-verify".utf8).write(to: result)
        consumeInstallResult()
        precondition(defaults.code == "fail-verify" && Queue.main.jobs.isEmpty)
        launchInstaller(dmgPath: "disk", offered: "3")
        FileManager.default.writable = false
        launchInstaller(dmgPath: "disk", offered: "3")
        try Data([0xff]).write(to: result)
        consumeInstallResult()
        precondition(defaults.code == "fail-verify" && FileManager.default.fileExists(atPath: result.path))
        try Data("ok".utf8).write(to: result)
        consumeInstallResult()
        precondition(defaults.code == nil && Notifier.notices.count == 2)
        Self.installResultURL = nil
        launchInstaller(dmgPath: "disk", offered: "4")
        precondition(calls == ["check", "abort", "admin-2", "user-3", "admin-3", "abort"])
    }
}

// Type-check both view builders with inert controls and test their shared
// selection logic without creating windows or running an application.
struct Package { let id: String, displayName: String }
struct HomebrewOperationStatus {
    enum Action { case uninstall, install }
    let action: Action, package: Package?
}
final class AppUninstaller {
    var homebrewCheckFailed = false
    var selectedHomebrewPackage: Package?
    func retryHomebrewCheck() {}
    func retryHomebrewCheck(host: UUID) {}
}
final class HomebrewManager {
    var operationStatus: HomebrewOperationStatus?
    var untrustedTap: String?, errorMessage: String?
}
struct Copy {
    var s: Self { self }
    let uninstallerHomebrewPackageFormat = "%@"
}
struct HomebrewOperationOutputView: View {
    enum Output { case status(HomebrewOperationStatus) }
    let homebrew: HomebrewManager, output: Output, compact: Bool
    var body: some View { EmptyView() }
}
struct UninstallerHomebrewFailureNote: View {
    let onRetry: () -> Void
    var body: some View { EmptyView() }
}
struct HomebrewTrustCard: View {
    let tap: String
    var compact = false
    var body: some View { EmptyView() }
}
struct Panel {
    let uninstaller = AppUninstaller(), homebrew = HomebrewManager(), l10n = Copy(), scanHost = UUID()
    // insert panel
}
struct UninstallerView {
    let uninstaller = AppUninstaller(), homebrew = HomebrewManager(), l10n = Copy()
    // insert settings
    func run() {
        let package = Package(id: "a", displayName: "App")
        func state() -> HomebrewStatus { HomebrewStatus(uninstaller: uninstaller, homebrew: homebrew) }
        guard case .hidden = state() else { fatalError() }
        uninstaller.selectedHomebrewPackage = package
        homebrew.operationStatus = .init(action: .install, package: package)
        guard case .package("App") = state() else { fatalError() }
        homebrew.operationStatus = .init(action: .uninstall, package: .init(id: "b", displayName: "App"))
        guard case .package("App") = state() else { fatalError() }
        homebrew.operationStatus = .init(action: .uninstall, package: package)
        guard case .operation = state() else { fatalError() }
        uninstaller.homebrewCheckFailed = true
        guard case .failed = state() else { fatalError() }
    }
}

checkCatalog()
Store().run()
checkSession()
Termination.run()
let mount = Mount(), terminal = Terminal(), installer = Installer()
mount.run()
Removal.run()
terminal.run()
try installer.run()
UninstallerView().run()
precondition(Queue.worker.jobs.isEmpty && Queue.main.jobs.isEmpty)
print("Orbit tools checks passed")
