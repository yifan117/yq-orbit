// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20 for deterministic service boundaries.

struct Desktop {
    enum SpaceWindowBridge {
        static var canResolveSpaces = false
        static var lookedUp: [CGWindowID] = []
        static func isWindowOrderedIn(_ id: CGWindowID) -> Bool? { id == 2 ? false : nil }
        static func spaces(of id: CGWindowID) -> [UInt64] {
            lookedUp.append(id)
            return id == 1 ? [7] : [1]
        }
        struct Topology { let visibleSpaces: Set<UInt64> = [1] }
        static func topology() -> Topology? { Topology() }
    }
    var windows: [[String: Any]]?
    func CGWindowListCopyWindowInfo(_ options: CGWindowListOption, _ id: CGWindowID) -> Any? {
        precondition(options == [.optionAll, .excludeDesktopElements] && id == kCGNullWindowID)
        return windows
    }
    mutating func check(_ t: TestSuite) {
        func window(_ id: Any, pid: Int = 37, layer: Int = 0) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: id, kCGWindowLayer as String: layer]
        }
        t.expect(!handbackWouldSwitchDesktop(to: 37), "disabled bridge permits handback")
        SpaceWindowBridge.canResolveSpaces = true
        t.expect(!handbackWouldSwitchDesktop(to: 37), "missing window list permits handback")
        windows = [window(1), window(2), window(3, pid: 28), window("4"), window(5, layer: 1), [:]]
        t.expect(handbackWouldSwitchDesktop(to: 37) && SpaceWindowBridge.lookedUp == [1],
                 "only the normal window with unknown ordering counts")
        windows?.append(window(6))
        t.expect(!handbackWouldSwitchDesktop(to: 37), "a second window on this Space allows activation")
    }
}

enum Notifications {
    static let log = Logger(.disabled)
    enum Status: Int { case authorized, provisional, denied, ephemeral, notDetermined }
    struct Settings { let authorizationStatus: Status }
    final class UNMutableNotificationContent {
        var title = "", body = "", categoryIdentifier = ""
        var userInfo: [AnyHashable: Any] = [:]
    }
    struct UNNotificationRequest {
        let identifier: String, content: UNMutableNotificationContent, trigger: Int?
    }
    final class UNUserNotificationCenter {
        static let shared = UNUserNotificationCenter()
        static func current() -> UNUserNotificationCenter { shared }
        var status = Status.denied
        var requests: [UNNotificationRequest] = []
        var reply: ((Error?) -> Void)?
        func getNotificationSettings(_ f: (Settings) -> Void) { f(Settings(authorizationStatus: status)) }
        func add(_ request: UNNotificationRequest, withCompletionHandler done: @escaping (Error?) -> Void) {
            requests.append(request)
            reply = done
        }
    }
    @MainActor static func check(_ t: TestSuite) async {
        let center = UNUserNotificationCenter.shared
        for status: Status in [.denied, .ephemeral, .notDetermined, .provisional, .authorized] {
            center.status = status
            center.reply = nil
            let before = center.requests.count
            let allowed = status == .authorized || status == .provisional
            var results: [Bool] = []
            post(title: "A", body: "B", categoryIdentifier: "undo", userInfo: ["id": 12]) { accepted in
                dispatchPrecondition(condition: .onQueue(.main))
                results.append(accepted)
            }
            t.expect(center.requests.count == before + (allowed ? 1 : 0), "authorization gate for \(status)")
            center.reply?(status == .provisional ? FeedbackError.rejected : nil)
            t.expect(results.isEmpty, "notification completion is asynchronous")
            // Drain queued callbacks even if the implementation omitted one.
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            t.expect(results == [status == .authorized], "one delivery outcome for \(status)")
        }
        t.expect(Set(center.requests.map(\.identifier)).count == 2 && center.requests.allSatisfy {
            $0.content.title == "A" && $0.content.body == "B" && $0.content.categoryIdentifier == "undo"
                && $0.content.userInfo["id"] as? Int == 12 && $0.trigger == nil
        }, "each immediate request preserves undo metadata and has a distinct ID")
    }
}

@MainActor
final class Feedback {
    struct Strings { let rateLimitError = "limit", unavailableError = "offline", genericError = "other" }
    let strings = Strings(), kind = "bug", diagnostics = "fixture"
    var includeDiagnostics = false, isSending = false, wasSent = false
    var message = "", errorMessage: String?
    var count: Int { message.utf16.count }
    final class FeedbackService {
        static let shared = FeedbackService()
        var failure: Error?, sent: String?, report: String?
        var attempts = 0
        func submit(kind: String, message: String, diagnostics: String?) async throws {
            attempts += 1
            sent = message
            report = diagnostics
            if let failure { throw failure }
        }
    }
    func check(_ t: TestSuite) async {
        message = "   short   "
        send()
        t.expect(!isSending, "short trimmed messages stay local")
        let service = FeedbackService.shared
        message = " 1234567890 "
        for (failure, text) in [(FeedbackError.rateLimited, "limit"), (.unavailable, "offline"), (.rejected, "other")] {
            service.failure = failure
            send()
            send()
            t.expect(isSending && errorMessage == nil, "one in-flight submission clears the previous error")
            while isSending { await Task.yield() }
            t.expect(!isSending && !wasSent && errorMessage == text && message == " 1234567890 "
                     && service.report == nil, "failed submission retains the private draft")
        }
        service.failure = nil
        includeDiagnostics = true
        send()
        while isSending { await Task.yield() }
        t.expect(service.attempts == 4 && wasSent && message.isEmpty && !isSending && service.report == diagnostics
                 && service.sent == " 1234567890 ", "successful retry sends opted-in diagnostics then clears the draft")
    }
}

final class Gallery {
    struct URL {
        let path: String
        let bytes: String
        var standardizedFileURL: URL { self }
        enum Option { case withSecurityScope }
        func bookmarkData(options: Option, includingResourceValuesForKeys: Int?, relativeTo: URL?) throws -> Data {
            guard !bytes.isEmpty else { throw CocoaError(.fileReadUnknown) }
            return Data(bytes.utf8)
        }
    }
    struct FileManager {
        static let `default` = FileManager()
        func fileExists(atPath path: String, isDirectory: inout ObjCBool) -> Bool {
            isDirectory = ObjCBool(path == "/art")
            return path != "/missing"
        }
    }
    enum WallpaperSupport { static func isStillImageURL(_ url: URL) -> Bool { url.path.hasSuffix(".png") } }
    var ownBookmarks = [Data("old".utf8), Data("stale".utf8)]
    var excludedOwnPaths: Set<String> = ["/art", "/art/a", "/artist", "/a.png", "/a.png/b", "/b.png", "/missing"]
    var calls: [String] = []
    func resolveBookmark(_ data: Data) -> URL? {
        data == Data("old".utf8) ? URL(path: "/a.png", bytes: "old") : nil
    }
    func persistBookmarks() { calls.append("bookmarks") }
    func persistExclusions() { calls.append("exclusions") }
    func rebuildOwnSources() { calls.append("sources") }
    func refresh(forceAppleRescan: Bool) { calls.append(forceAppleRescan ? "rescan" : "refresh") }
    func check(_ t: TestSuite) {
        remember(urls: [URL(path: "/art", bytes: "folder"), URL(path: "/no.txt", bytes: "bad"),
                        URL(path: "/a.png", bytes: "new"), URL(path: "/b.png", bytes: ""),
                        URL(path: "/missing", bytes: "offline")])
        t.expect(ownBookmarks.map { String(decoding: $0, as: UTF8.self) } == ["stale", "folder", "new", "offline"],
                 "replace resolvable duplicates in selection order and keep stale bookmarks")
        t.expect(excludedOwnPaths == ["/artist", "/a.png/b", "/b.png"], "only folders reveal descendants")
        let flush = ["bookmarks", "exclusions", "sources", "refresh"]
        remember(urls: [])
        t.expect(calls == flush + flush, "flush once per batch in order, even for an empty batch")
    }
}

enum Backup {
    static let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!, isDirectory: true)
    static let backupURL = root.appendingPathComponent("private/index")
    static let legacySystemBackupURL = root.appendingPathComponent("legacy")
    enum PrivateFileStore {
        static func createDirectory(at url: URL) -> Bool {
            (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)) != nil
        }
    }
    static func check(_ t: TestSuite) throws {
        let files = FileManager.default, parent = backupURL.deletingLastPathComponent()
        let saved = Data([1, 2])
        try saved.write(to: legacySystemBackupURL)
        try Data().write(to: parent)
        migrateLegacyBackupIfNeeded()
        t.expect((try? Data(contentsOf: legacySystemBackupURL)) == saved, "copy failure leaves the legacy file")
        try files.removeItem(at: parent)
        migrateLegacyBackupIfNeeded()
        t.expect((try? Data(contentsOf: backupURL)) == saved && !files.fileExists(atPath: legacySystemBackupURL.path),
                 "a retry cleans up only after copying")
        try Data([3]).write(to: legacySystemBackupURL)
        migrateLegacyBackupIfNeeded()
        t.expect((try? Data(contentsOf: backupURL)) == saved && files.fileExists(atPath: legacySystemBackupURL.path),
                 "never replace an existing private backup")
    }
}
