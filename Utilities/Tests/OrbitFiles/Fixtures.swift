// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Simulate installation, organisation and undo without using a volume.

import Foundation

enum DefaultsKey { static let whatsAppDownloadsEnabled = "fixture" }

private func folder(_ name: String) -> URL {
    URL(fileURLWithPath: "/fixture/" + name, isDirectory: true)
}

private final class Files {
    static let `default` = Files()
    enum Directory { case applicationDirectory, itemReplacementDirectory }
    enum Domain { case userDomainMask }
    var events = [String]()
    var existing = Set<String>()
    var ejectFails = false

    func url(for kind: Directory, in domain: Domain, appropriateFor: URL?, create: Bool) throws -> URL {
        folder(kind == .applicationDirectory ? "apps" : "stage")
    }
    func fileExists(atPath path: String) -> Bool { existing.contains(path) }
    func removeItem(at url: URL) throws { events.append("cleanup") }
    func createDirectory(at url: URL, withIntermediateDirectories: Bool) throws {}
    func moveItem(at url: URL, to target: URL) throws { events.append("move " + url.lastPathComponent) }
    func trashItem(at url: URL, resultingItemURL: NSURL?) throws { events.append("trash") }
    func unmountAndEjectDevice(at url: URL) throws {
        events.append("eject")
        if ejectFails { throw CocoaError(.fileWriteUnknown) }
    }
}

private struct Installer {
    private typealias FileManager = Files
    private enum NSWorkspace { static let shared = Files.default }
    private enum DiskImageInstallerSupport {
        static func applicationsDomain(useUserApplications: Bool) -> Files.Domain { .userDomainMask }
        static func destinationURL(for app: URL, applicationsURL: URL) -> URL? { folder("apps/Sample.app") }
        static func collisionURLs(for app: URL, useUserApplications: Bool, fileManager: Files) -> [URL]? {
            [folder("apps/Sample.app"), folder("alternate/Sample.app")]
        }
    }
    // INSTALL
    private static var scenario = ""
    private static func run(_ command: String, arguments: [String]) -> CommandResult {
        precondition(command == "/usr/bin/ditto" && arguments.contains("--noqtn"))
        Files.default.events.append("copy")
        return CommandResult(status: scenario == "copy" ? 1 : 0, output: Data())
    }
    private static func validBundle(at app: URL) -> Bool { scenario != "invalid" }
    private static func gatekeeperAccepts(_ app: URL) -> Bool {
        Files.default.events.append("check")
        if scenario == "late" { Files.default.existing.insert(folder("alternate/Sample.app").path) }
        return scenario != "verification"
    }
    private static func fileIdentity(at url: URL) -> FileIdentity? {
        scenario == "replaced" ? nil : FileIdentity(device: 1, inode: 2)
    }

    static func check() {
        let files = Files.default
        let candidate = Candidate(mountURL: folder("mount"), appURL: folder("mount/Sample.app"),
                                  imageURL: folder("image"), imageIdentity: FileIdentity(device: 1, inode: 2),
                                  hasDownloadOrigin: true, displayName: "Sample")
        for mode in ["exists", "copy", "invalid", "verification", "late", "eject", "replaced", "keep", "discard"] {
            scenario = mode
            files.events = []
            files.existing = mode == "exists" ? [folder("apps/Sample.app").path] : []
            files.ejectFails = mode == "eject"
            let result = Installer().install(candidate, trashingDownload: mode != "keep", useUserApplications: false)
            let installed = ["copy", "check", "move Sample.app", "eject"]
            let expected: [String]
            switch (mode, result.outcome) {
            case ("exists", .failed(.alreadyInstalled)): expected = []
            case ("copy", .failed(.copy)), ("invalid", .failed(.copy)): expected = ["copy", "cleanup"]
            case ("verification", .failed(.verification)), ("late", .failed(.alreadyInstalled)):
                expected = ["copy", "check", "cleanup"]
            case ("replaced", .installedKeepingDownload), ("keep", .installed(false)), ("eject", .installedKeepingMount):
                expected = installed + ["cleanup"]
            case ("discard", .installed(true)): expected = installed + ["trash", "cleanup"]
            default: fatalError("Unexpected outcome in \(mode)")
            }
            precondition(files.events == expected && result.destinationURL == folder("apps/Sample.app"), mode)
        }
    }
}

private typealias Policy = WhatsAppDownloadSupport

private enum Organizer {
    private typealias FileManager = Files
    private typealias SourceFile = Policy.Download
    // ORGANIZE
    private static var inputs = [SourceFile]()
    private static var before = [Record]()
    private enum WhatsAppDownloadSupport {
        static func contents(of root: URL) throws -> [URL] { inputs.map(\.url) }
        static func download(at url: URL, in root: URL) -> SourceFile? { inputs.first { $0.url == url } }
        static func fingerprint(for url: URL) -> String? { "fixture" }
        static func isStableForOrganization(downloadedAt: Date, modifiedAt: Date, now: Date, delayMinutes: Int) -> Bool {
            Policy.isStableForOrganization(downloadedAt: downloadedAt, modifiedAt: modifiedAt,
                                           now: now, delayMinutes: delayMinutes)
        }
        static func organizerRelativeComponents(layout: WhatsAppOrganizerLayout,
                                                category: WhatsAppDownloadCategory, date: Date) -> [String] {
            Policy.organizerRelativeComponents(layout: layout, category: category, date: date)
        }
    }
    private static func loadRecords() -> [Record] { before }
    private static func sourceStillMatches(_ file: SourceFile) -> Bool { file.url.lastPathComponent != "changed" }
    private static func sha256(of url: URL) throws -> String { url.lastPathComponent == "stale" ? "other" : "same" }
    private static func uniqueDestination(in folder: URL, preferredName: String) -> URL {
        folder.appendingPathComponent(preferredName, isDirectory: false)
    }
    private static func moveVerified(source: URL, destination: URL, digest: String) throws -> [UndoTransaction.Action] {
        [.init(kind: .move, currentPath: destination.path, restorePath: source.path)]
    }
    private static func replaceVerified(source: URL, existing: URL, digest: String) throws -> [UndoTransaction.Action] {
        try moveVerified(source: source, destination: existing, digest: digest)
            + [.init(kind: .move, currentPath: "/fixture/backup", restorePath: existing.path)]
    }
    private static func trash(_ url: URL) throws -> URL? { folder("discarded") }

    static func check() {
        let root = folder("incoming")
        let files = Files.default
        files.existing = ["/fixture/stale", "/fixture/good"]
        before = ["/fixture/stale", "/fixture/good"].map {
            Record(digest: "same", destinationPath: $0, originalName: "A", size: 1, organizedAt: .distantPast)
        }
        inputs = ["one", "two", "changed", "recent"].map {
            SourceFile(url: root.appendingPathComponent($0, isDirectory: false), fingerprint: "fixture",
                       size: 1, downloadedAt: .distantPast,
                       modifiedAt: $0 == "recent" ? .distantFuture : .distantPast, category: .image)
        }
        for mode in WhatsAppDuplicateAction.allCases {
            let settings = Settings(destination: folder("out"), delayMinutes: 5,
                                    categories: [.image], layout: .flat, duplicateAction: mode)
            let result = organize(root: root, settings: settings)
            precondition(result.failed == 1 && result.nextEligible == Date.distantFuture.addingTimeInterval(301))
            precondition(result.moved == (mode == .trashNew ? 0 : 2))
            precondition(result.duplicates == (mode == .keepBoth ? 0 : 2))
            precondition(!result.records.contains { $0.destinationPath == "/fixture/stale" })
            let paths = result.undo!.actions.compactMap(\.restorePath).map { ($0 as NSString).lastPathComponent }
            let expected = mode == .replaceExisting ? ["two", "good", "one", "good"] : ["two", "one"]
            precondition(paths == expected && result.undo?.recordsBefore == before)
        }
        files.existing = ["/fixture/good", "/fixture/busy"]
        files.events = []
        let undo = UndoTransaction(id: UUID(), actions: [
            .init(kind: .move, currentPath: "/fixture/good", restorePath: "/fixture/busy"),
            .init(kind: .move, currentPath: "/fixture/missing", restorePath: "/fixture/free"),
            .init(kind: .move, currentPath: "/fixture/good", restorePath: "/fixture/free")
        ], recordsBefore: [], recordsAfter: [], createdAt: .distantPast)
        precondition(performUndo(undo) == 2 && files.events == ["move good"])
    }
}

Installer.check()
Organizer.check()
print("OrbitFiles passed 9 installer scenarios, 3 duplicate policies and partial undo")

private final class FinderKeys {
    private enum FinderCutPasteKeySupport { enum Command { case cut, copy, paste } }
    private struct Permissions { static let shared = Self(); let accessibility = true }
    private struct SessionActivity { static let shared = Self(); let isActive = true }
    private struct NSRunningApplication: Equatable {
        let bundleIdentifier = "fixture"
        let processIdentifier = 3
    }
    private struct NSWorkspace {
        static let shared = Self()
        let frontmostApplication: NSRunningApplication? = NSRunningApplication()
    }
    private struct NSPasteboard { static let general = Self(); let changeCount = 2 }
    private static let finderBundleID = "fixture"
    private let tapLifecycleLock = NSLock()
    private var tap: Int? = 1
    private var shouldStopTapThread = false
    private var operationGeneration = 1
    private var cutPasteEnabled = true
    private var marked = [1]
    private var markedChangeCount = 2
    private var moveInProgress = false
    private var pasteImageAsFileEnabled = true
    private var imagePasteInProgress = false
    private var editing = false
    private var actions = [String]()
    private func AXIsProcessTrusted() -> Bool { true }
    private func isEditingText() -> Bool { editing }
    private func pasteAsync() { actions.append("move") }
    private func cutAsync() { actions.append("cut") }
    private func clearMarks() { actions.append("clear") }
    private func pasteImageAsync(finder: NSRunningApplication, expectedChangeCount: Int) {
        actions.append("image \(expectedChangeCount)")
    }
    // KEYS
    func check() {
        func send(_ key: FinderCutPasteKeySupport.Command, shift: Bool = false, accepted: Bool = true,
                  expected: [String]) {
            actions = []
            handle(command: key, shift: shift, target: 3, pending: { true }) { consume in
                self.actions.append(consume ? "consume" : "pass")
                return accepted
            }
            precondition(actions == expected, "\(key) got \(actions)")
        }
        send(.cut, expected: ["consume", "cut"])
        send(.copy, expected: ["pass", "clear"])
        send(.paste, expected: ["consume", "move"])
        moveInProgress = true
        send(.paste, expected: ["consume"])
        moveInProgress = false
        markedChangeCount = 1
        send(.paste, expected: ["consume", "image 2", "clear"])
        send(.paste, shift: true, expected: ["pass", "clear"])
        send(.paste, accepted: false, expected: ["consume"])
        marked = []
        send(.copy, expected: [])
        send(.paste, expected: ["consume", "image 2"])
        imagePasteInProgress = true
        send(.paste, expected: [])
        editing = true
        send(.cut, expected: [])
        editing = false
        shouldStopTapThread = true
        send(.cut, expected: [])
    }
}
FinderKeys().check()

// DOWNLOAD
private func checkStream(limit: Int64, chunks: [Data], expected: [Int64], rejected: Bool) throws {
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    // An unstarted task supplies the callback parameter. No request is sent.
    let task = session.dataTask(with: URL(string: "https://example.invalid/fixture")!)
    var progress = [Int64]()
    var calls = 0
    let receiver = try BoundedUpdateDownloadDelegate(byteLimit: limit, progress: { count, _ in
        progress.append(count)
    }, completion: { location, _, error in
        calls += 1
        if rejected {
            precondition(location == nil && (error as? POSIXError)?.code == .EFBIG)
        } else {
            precondition(error == nil && location.flatMap { try? Data(contentsOf: $0) } == Data([1, 2, 3]))
        }
    })
    for chunk in chunks { receiver.urlSession(session, dataTask: task, didReceive: chunk) }
    receiver.urlSession(session, task: task, didCompleteWithError: rejected ? URLError(.cancelled) : nil)
    receiver.urlSession(session, task: task, didCompleteWithError: nil)
    precondition(calls == 1 && progress == expected)
}

try checkStream(limit: 3, chunks: [Data([1]), Data([2, 3])], expected: [1, 3], rejected: false)
try checkStream(limit: 2, chunks: [Data([1]), Data([2, 3]), Data([4])], expected: [1], rejected: true)
print("OrbitFiles passed 12 Finder key decisions and 2 bounded streams")
