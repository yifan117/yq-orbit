// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions for Orbit Utilities.

import AppKit
import UniformTypeIdentifiers

@main enum SharingChecks {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let suite = TestSuite()
        OrbitSharingRegressionTests.run(suite)
        Bitmap.check(suite)
        Downloads().check(suite)
        try Drop().check(suite, root)
        try await Links().check(suite, root)
        let dock = Dock()
        dock.check(suite)
        try await Shelf(root: root).check(suite)
        suite.finish()
    }
}

enum Bitmap {
    static let backingScale: CGFloat = 2
    static let defaultPointSize: CGFloat = 20

    static func check(_ suite: TestSuite) {
        let source = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let original = NSGraphicsContext.current
        for (points, pixels) in [(10.25, 21), (4.0, 16)] {
            let result = thumbnail(for: source, pointSize: points)
            let bitmap = result?.representations.first as? NSBitmapImageRep
            suite.expect(result?.size == CGSize(width: points, height: points)
                         && bitmap?.pixelsWide == pixels && bitmap?.pixelsHigh == pixels,
                         "logical size stays independent of rounded and minimum pixel sizes")
            suite.expect(bitmap?.colorAt(x: pixels - 2, y: pixels - 2)?.alphaComponent == 1,
                         "drawing reaches the far corner of the high-resolution bitmap")
            suite.expect(NSGraphicsContext.current === original, "the caller's graphics context is restored")
        }
    }
}

final class Downloads {
    final class Watch {
        var stops = 0
        func cancel() { stops += 1 }
        func stop() { stops += 1 }
        func stopAccessingSecurityScopedResource() { stops += 1 }
    }
    enum Progress { static func removeSubscriber(_ watch: Watch) { watch.stop() } }
    struct DistributedNotificationCenter {
        static func `default`() -> Self { Self() }
        func removeObserver(_ watch: Watch) { watch.stop() }
    }
    final class Queue {
        var pending: [() -> Void] = []
        func async(_ work: @escaping () -> Void) { pending.append(work) }
    }
    let queue = Queue()
    var generation = UUID(), choosing = true
    var scanning = true, rescan = true, securityScope = true
    var scanWork: DispatchWorkItem?, expiry: DispatchWorkItem?, inactivityExpiry: DispatchWorkItem?
    var directorySource: Watch?, progressObserver: Watch?, subscriber: Watch?, announcements: Watch?, folder: Watch?
    var fileSources = [1: Watch(), 2: Watch()]
    var progressItems = [1], folderItems = [2], partials = [3], finished = [4], items = [5]
    func cancelFolderChoice() { choosing = false }

    func check(_ suite: TestSuite) {
        let old = generation, grant = Watch()
        let jobs = (0..<3).map { _ in DispatchWorkItem {} }
        (scanWork, expiry, inactivityExpiry) = (jobs[0], jobs[1], jobs[2])
        let watches = (0..<4).map { _ in Watch() } + Array(fileSources.values)
        (directorySource, progressObserver, subscriber, announcements) = (watches[0], watches[1], watches[2], watches[3])
        folder = grant
        stop()
        suite.expect(!choosing && old != generation && !scanning && !rescan && !securityScope && folder == nil,
                     "stop invalidates outstanding scans and the folder choice")
        suite.expect(jobs.allSatisfy(\.isCancelled) && scanWork == nil && expiry == nil && inactivityExpiry == nil
                     && fileSources.isEmpty && directorySource == nil && progressObserver == nil
                     && subscriber == nil && announcements == nil, "stop cancels and releases every registration")
        suite.expect((progressItems + folderItems + partials + finished + items).isEmpty, "no stale downloads remain")
        stop()
        suite.expect(watches.allSatisfy { $0.stops == 1 } && grant.stops == 0 && queue.pending.count == 1,
                     "a second stop does not double-cancel or release a grant ahead of queued reads")
        folder = Watch()
        queue.pending.forEach { $0() }
        suite.expect(grant.stops == 1 && folder?.stops == 0, "queued cleanup targets the previous folder")
    }
}

enum MediaSupport {}
enum NotchFileToolsSupport {}
final class Drop {
    struct NSPasteboard {
        var urls: [URL]
        var pasteboardItems: [Int]?
        var promised = false
        func canReadObject(forClasses classes: [AnyClass], options: [String: Any]?) -> Bool {
            promised && classes.first == NSFilePromiseReceiver.self
        }
    }
    final class ShelfService {
        static let shared = ShelfService()
        var reads = 0
        func fileURLs(from board: NSPasteboard) -> [URL] { reads += 1; return board.urls }
    }
    var offersMediaDrop = false

    func check(_ suite: TestSuite, _ root: URL) throws {
        let folder = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let files = ["b.png", "a.jpg"].map { folder.appendingPathComponent($0) }
        for file in files { try Data([1]).write(to: file) }
        var board = NSPasteboard(urls: files, pasteboardItems: [1, 2])
        suite.expect(mediaDropContent(for: board) == nil, "disabled drops bypass resolution")
        offersMediaDrop = true
        board.promised = true
        suite.expect(mediaDropContent(for: board) == nil && ShelfService.shared.reads == 0,
                     "promised files bypass URL resolution too")
        board.promised = false
        board.pasteboardItems = [1, 2, 3]
        suite.expect(mediaDropContent(for: board) == nil, "mixed companions stay on the shelf")
        board.pasteboardItems = [1]
        suite.expect(mediaDropContent(for: board)?.inputs == files, "multiple URLs from one provider preserve order")
        board.pasteboardItems = nil
        suite.expect(mediaDropContent(for: board)?.tool == .imageCompressor, "absent item metadata permits images")
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let nested = alias.appendingPathComponent("new.zip")
        let outside = root.appendingPathComponent("Pictures.zip")
        let safe = NotchFileToolsSupport.destinationIsOutsideInputs
        suite.expect(!safe(nested, [files[0], folder]), "a symlinked parent counts even for a later input")
        suite.expect(!safe(files[1], [files[0], folder]) && !safe(alias, [folder]),
                     "existing children and the source directory itself fail containment")
        suite.expect(safe(folder.appendingPathComponent("beside.zip"), files),
                     "regular files permit a new archive beside them")
        suite.expect(safe(outside, [folder]), "a sibling with a common prefix is outside the folder")
        suite.expect(!safe(outside, []) && !safe(URL(string: "https://example.invalid")!, files),
                     "empty sources and remote destinations fail closed")
    }
}

enum RecordingSharingSupport {}
@MainActor final class Links {
    var records: [RecordingShareRecord] = []
    var removedRecordIDs = Set<String>()
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    var storageDirectory: URL?
    var requests: [String] = [], scheduled: [[String]] = []
    var reject = true
    func deleteRemote(_ record: RecordingShareRecord) async throws {
        requests.append(record.id)
        if reject { throw RecordingShareError.unavailable }
    }
    func scheduleExpiryRefresh(now: Date = Date()) { scheduled.append(records.map(\.id)) }

    func check(_ suite: TestSuite, _ root: URL) async throws {
        func link(_ id: String, _ seconds: Double) -> RecordingShareRecord {
            .init(id: id, endpoint: URL(string: "https://example.invalid")!,
                  expiresAt: Date(timeIntervalSinceNow: seconds), deleteToken: "fixture")
        }
        let old = link("old", -60), live = link("live", 1000), disk = link("disk", 2000)
        let directory = root.appendingPathComponent("Links")
        storageDirectory = directory
        try saveRecords([disk, live])
        records = [live, old]
        do {
            try await delete(live)
            suite.expect(false, "remote rejection must throw")
        } catch RecordingShareError.unavailable {}
        suite.expect(records == [live, old] && removedRecordIDs.isEmpty && scheduled.isEmpty,
                     "a rejected delete leaves all local state intact")
        try await delete(old)
        let saved = try loadRecords()
        suite.expect(requests == ["live"] && saved == [live, disk] && scheduled == [["live", "disk"]],
                     "an expired entry needs no remote call and keeps disk-only links")
        let index = directory.appendingPathComponent("records.json")
        let broken = Data([0xff])
        try broken.write(to: index)
        reject = false
        try await delete(live)
        let untouched = try Data(contentsOf: index)
        suite.expect(requests == ["live", "live"] && records == [disk] && untouched == broken
                     && removedRecordIDs == ["live"], "an unreadable index retains its bytes and a deletion marker")
        try saveRecords(saved)
        refresh()
        let recovered = try loadRecords()
        suite.expect(recovered == [disk] && removedRecordIDs.isEmpty, "recovery cannot resurrect a removed link")
        do {
            try saveRecords([link("invalid", .infinity)])
            suite.expect(false, "an unencodable date must fail")
        } catch RecordingShareError.localStorage {}
        let preserved = try loadRecords()
        suite.expect(preserved == [disk], "encoding failure leaves a readable index")
        removedRecordIDs.insert("other")
        records.append(live)
        try await delete(live)
        let committed = try loadRecords()
        suite.expect(removedRecordIDs == ["other"] && committed == [disk] && records == [disk],
                     "a durable deletion clears only its own marker")
        removedRecordIDs.removeAll()
        storageDirectory = index
        try await delete(disk)
        suite.expect(records.isEmpty && removedRecordIDs == ["disk"], "failed directory creation keeps the marker")
    }
}

final class Dock {
    struct NSEvent { let timestamp: TimeInterval }
    enum Gesture { case idle, dragging }
    enum CGEventSource {
        static var pressed = true
        static func buttonState(_ state: CGEventSourceStateID, button: CGMouseButton) -> Bool { pressed }
    }
    final class Timer {
        var tolerance: TimeInterval = 0
        var invalid = false
        var tick: ((Timer) -> Void)?
        static func scheduledTimer(withTimeInterval interval: TimeInterval, repeats: Bool,
                                   block: @escaping (Timer) -> Void) -> Timer {
            precondition(repeats && interval == min(ShelfDockDragSupport.dwell, ShelfEdgeDragSupport.dwell))
            let timer = Timer()
            timer.tick = block
            return timer
        }
        func fire() { tick?(self) }
        func invalidate() { invalid = true }
    }
    var dockedFeatureOn = true, automaticOpenAllowed = true, isVisible = false, isInternalDragActive = true
    var dockedDragActive = false, proximityChanged = false
    var dockedEndWork: DispatchWorkItem?, dockedWatchdog: Timer?, dragGesture = Gesture.idle
    var samples: [TimeInterval] = [], edges: [TimeInterval] = [], events: [String] = []
    func isContentDragActive() -> Bool { true }
    func updateDockedProximity(at time: TimeInterval) -> Bool { samples.append(time); return proximityChanged }
    func scheduleDockedSync() { events.append("sync") }
    func handleDragForEdge(at time: TimeInterval) { edges.append(time) }
    func closeDragGesture() { events.append("close") }
    func endDockedDrag() { events.append("dock") }
    func endEdgePeekDrag() { events.append("edge") }

    func check(_ suite: TestSuite) {
        let pending = DispatchWorkItem {}
        dockedEndWork = pending
        handleDragForDock(.init(timestamp: 1))
        suite.expect(!pending.isCancelled && dockedWatchdog == nil, "internal drags do not disturb pending closure")
        isInternalDragActive = false
        handleDragForDock(.init(timestamp: 2))
        guard let timer = dockedWatchdog else { return suite.expect(false, "expected a drag timer") }
        handleDragForDock(.init(timestamp: 3))
        suite.expect(pending.isCancelled && dockedEndWork == nil && dockedDragActive && samples == [2, 3]
                     && dockedWatchdog === timer && events == ["sync"], "first event starts dwell, repeated events reuse it")
        proximityChanged = true
        timer.fire()
        suite.expect(events == ["sync", "sync"] && edges.count == 1 && samples.last == edges.last,
                     "stationary drags sample both targets with one timestamp")
        dockedDragActive = false
        dragGesture = .dragging
        timer.fire()
        suite.expect(edges.count == 2 && samples.count == 3, "an edge-only drag keeps ticking")
        CGEventSource.pressed = false
        timer.fire()
        suite.expect(events.suffix(3) == ["close", "dock", "edge"], "release closes both targets in order")
        dragGesture = .idle
        timer.fire()
        suite.expect(dockedWatchdog == nil && timer.invalid && events.count == 5, "idle tick retires the timer")
    }
}

enum ShelfPersistenceSupport { static let maxLeaves = 2 }
enum ShelfFilePromiseTransfer {}
@MainActor final class Shelf {
    enum AppFeature { case shelf; var isAvailable: Bool { true } }
    enum DefaultsKey { case shelfEnabled }
    struct UserDefaults {
        static var standard = UserDefaults()
        var enabled = true
        func bool(forKey key: DefaultsKey) -> Bool { enabled }
    }
    struct Candidate { let shelving: URL }
    struct Item {
        let id: UUID, payload: URL, title: String, icon: NSImage, isImage: Bool, hasContentThumbnail: Bool, bookmark: Data?
    }
    static var storeDirectory: URL?
    let tempDir: URL
    init(root: URL) { tempDir = root.appendingPathComponent("Shelf", isDirectory: true) }
    var itemCount = 0, accept = false
    var tile: Item?
    var replacements: [Item] = []
    func fileItem(for file: Candidate, deferImageThumbnail: Bool) -> Item {
        precondition(deferImageThumbnail)
        return Item(id: UUID(), payload: file.shelving, title: "tile", icon: NSImage(), isImage: true,
                    hasContentThumbnail: false, bookmark: nil)
    }
    func append(_ item: Item) -> Bool { tile = item; return accept }
    func item(withID id: UUID) -> Item? { tile?.id == id ? tile : nil }
    func replaceItem(_ item: Item) { replacements.append(item) }

    static let contentThumbnailPointSize: CGFloat = 64
    @MainActor enum ImageThumbnailer {
        static let frame = NSImage()
        static func thumbnail(for url: URL, pointSize: CGFloat) async -> NSImage? {
            precondition(pointSize == 64)
            return frame
        }
    }
    @MainActor enum VideoThumbnailer {
        static var calls = 0
        static func thumbnail(for url: URL, pointSize: CGFloat) async -> NSImage? {
            calls += 1
            return nil
        }
    }

    func check(_ suite: TestSuite) async throws {
        let manager = FileManager.default
        let bytes = Data([1, 2, 3])
        UserDefaults.standard.enabled = false
        suite.expect(shelveGeneratedFile(bytes, named: "a.png") == nil && !manager.fileExists(atPath: tempDir.path),
                     "disabled shelf does not stage a file")
        UserDefaults.standard.enabled = true
        itemCount = ShelfPersistenceSupport.maxLeaves
        suite.expect(shelveGeneratedFile(bytes, named: "a.png") == nil && !manager.fileExists(atPath: tempDir.path),
                     "full shelf refuses a write before creating the store")
        itemCount -= 1
        let rejected = shelveGeneratedFile(bytes, named: "a.png")
        let leftovers = try manager.contentsOfDirectory(atPath: tempDir.path)
        suite.expect(rejected == nil && tile != nil && leftovers.isEmpty, "append failure rolls back its private directory")
        accept = true
        guard let id = shelveGeneratedFile(bytes, named: "a.png"), let original = tile else {
            return suite.expect(false, "expected generated file")
        }
        let stored = try Data(contentsOf: original.payload)
        suite.expect(original.id == id && stored == bytes, "the accepted file keeps its bytes and removal identity")
        let stale = tempDir.appendingPathComponent("stale"), boundary = tempDir.appendingPathComponent("boundary")
        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        for file in [stale, boundary] { try bytes.write(to: file) }
        for file in [stale, original.payload.deletingLastPathComponent(), boundary] {
            let date = file == boundary ? cutoff : cutoff.addingTimeInterval(-1)
            try manager.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        cleanTemporaryFiles(keeping: [original.payload.standardizedFileURL.path], writtenBefore: cutoff)
        suite.expect(!manager.fileExists(atPath: stale.path) && manager.fileExists(atPath: boundary.path)
                     && manager.fileExists(atPath: original.payload.path), "cleanup spares exact cutoff and kept descendants")

        patchContentThumbnail(for: original.payload, id: id, kind: .image)
        tile = Item(id: id, payload: boundary, title: "moved", icon: original.icon, isImage: true,
                    hasContentThumbnail: false, bookmark: bytes)
        patchContentThumbnail(for: original.payload, id: UUID(), kind: .image)
        patchContentThumbnail(for: boundary, id: id, kind: .video)
        // All three tasks are queued on this actor before it yields to the main queue.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        let result = replacements.first
        suite.expect(VideoThumbnailer.calls == 1 && replacements.count == 1 && result?.icon === ImageThumbnailer.frame
                     && result?.hasContentThumbnail == true && result?.payload == boundary
                     && result?.title == "moved" && result?.bookmark == bytes,
                     "late frames preserve healed metadata and ignore a missing tile or failed decode")
    }
}
