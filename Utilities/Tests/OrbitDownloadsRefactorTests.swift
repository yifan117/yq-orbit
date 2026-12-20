// SPDX-License-Identifier: GPL-3.0-or-later
// Added by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitDownloadsRefactorTests {
    static func run(_ suite: TestSuite) {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: folder) }
            try publisherUpdates(suite, folder: folder)
            try packageContents(suite, folder: folder)
            duplicates(suite, folder: folder)
            try watchedFolder(suite, folder: folder)
        } catch {
            suite.expect(false, "Download fixture failed: \(error)")
        }
    }

    private static func watchedFolder(_ suite: TestSuite, folder: URL) throws {
        let watched = folder.appendingPathComponent("watched", isDirectory: false)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: false)
        let child = watched.appendingPathComponent("file")
        suite.expect(NotchDownloadSupport.isDirectChild(child, of: watched)
                     && !NotchDownloadSupport.isDirectChild(child.appendingPathComponent("deeper"), of: watched),
                     "A folder URL without a trailing slash still selects only its direct children")
    }

    private static func publisherUpdates(_ suite: TestSuite, folder: URL) throws {
        let partial = folder.appendingPathComponent("report.csv.CrDownload")
        let final = partial.deletingPathExtension()
        let progress = Progress(totalUnitCount: -1)
        progress.kind = .file
        progress.fileURL = partial
        progress.fileOperationKind = .receiving
        progress.completedUnitCount = 3
        guard var transfer = NotchDownloadPublication(NotchDownloadProgressSnapshot(progress), folder: folder) else {
            suite.expect(false, "An unknown total still permits a transfer")
            return
        }
        func read() -> NotchDownloadItem? {
            transfer.item(NotchDownloadProgressSnapshot(progress), folder: folder)
        }
        let initial = read()
        suite.expect(initial?.active == true && initial?.name == "report.csv"
                     && initial?.receivedBytes == 3 && initial?.fraction == nil,
                     "A mixed-case partial shows bytes without inventing a percentage")
        try Data([1, 2, 3, 4]).write(to: partial)
        progress.totalUnitCount = 8
        progress.completedUnitCount = 4
        progress.pause()
        let paused = read()
        suite.expect(paused?.active == false && paused?.fraction == 0.5 && paused?.date == initial?.date,
                     "A paused transfer keeps its original date and latest known fraction")
        progress.resume()
        suite.expect(read()?.active == true, "Resuming the same publisher restores activity")
        progress.completedUnitCount = 8
        let pending = read()
        suite.expect(pending?.completed == false && pending?.fraction == nil && pending?.active == false,
                     "A finished count cannot complete a remaining partial")
        try FileManager.default.moveItem(at: partial, to: final)
        progress.fileURL = final
        let delivered = read()
        suite.expect(delivered?.completed == true && delivered?.receivedBytes == 4
                     && delivered?.date == initial?.date && delivered?.fraction == 1,
                     "Delivery uses actual on-disk bytes even when published units differ")
        progress.cancel()
        suite.expect(read() == nil, "Cancellation supersedes an earlier successful read")
    }

    private static func packageContents(_ suite: TestSuite, folder: URL) throws {
        let manager = FileManager.default
        let wrapper = folder.appendingPathComponent("notes.txt.download", isDirectory: true)
        let payload = wrapper.appendingPathComponent("notes.txt")
        try manager.createDirectory(at: wrapper, withIntermediateDirectories: false)
        let decoy = wrapper.appendingPathComponent("resume.data")
        try Data([1, 2, 3]).write(to: decoy)
        try manager.createSymbolicLink(at: payload, withDestinationURL: decoy)
        func scan() -> NotchPartialDownload? {
            NotchDownloadSupport.scanFolder(folder)?.partials[wrapper.standardizedFileURL]
        }
        let empty = scan()
        suite.expect(empty?.bytes == 0 && empty?.resourceID == nil && empty?.contentURL == nil,
                     "Neither resume data nor a linked payload counts as package content")
        try manager.removeItem(at: payload)
        try Data([4, 5]).write(to: payload)
        guard let partial = scan(), let identity = partial.resourceID else {
            suite.expect(false, "A regular payload has a file identity")
            return
        }
        suite.expect(partial.bytes == 2 && partial.contentURL == payload.standardizedFileURL
                     && partial.source != nil && partial.source == empty?.source,
                     "A late payload updates bytes without replacing the wrapper identity")
        suite.expect(!NotchDownloadSupport.didFinish(partial, at: decoy, resourceID: identity),
                     "The payload identity alone cannot confirm a different destination")
    }

    private static func duplicates(_ suite: TestSuite, folder: URL) {
        func row(_ name: String, _ time: TimeInterval, live: Bool = false) -> NotchDownloadItem {
            let url = folder.appendingPathComponent(name)
            return NotchDownloadItem(id: url.path, url: url, name: name, receivedBytes: nil,
                                     fraction: live ? nil : 1, completed: !live, active: live,
                                     date: Date(timeIntervalSince1970: time))
        }
        let partial = row("z.part", 2, live: true)
        let duplicate = row("z.part", 7, live: true)
        let final = row("z", 5)
        let saved = row("b", 2)
        let notice = row("a", 3)
        let merged = NotchDownloadSupport.mergedItems(active: [partial, duplicate], files: [final, saved],
                                                       finished: [final, row("b", 9), notice, notice])
        suite.expect(merged == [notice, saved, partial],
                     "Source priority and first occurrence decide duplicates before sorting by date and path")
        let liveFinal = row("z", 1, live: true)
        suite.expect(NotchDownloadSupport.mergedItems(active: [partial, liveFinal], files: [final], finished: [])
                     == [partial, liveFinal], "Destination reservations only suppress lower-priority sources")
        suite.expect(NotchDownloadSupport.mergedItems(active: [], files: [final], finished: [final]) == [final],
                     "The saved destination reappears once progress clears")
    }
}
