// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import CoreGraphics
import Darwin
import Foundation

struct NotchDownloadItem: Identifiable, Equatable {
    let id: String
    let url: URL
    let name: String
    let receivedBytes: Int64?
    let fraction: Double?
    let completed: Bool
    var active = true
    var date: Date = .distantPast
}

struct NotchPartialDownload: Equatable {
    let url: URL
    let expectedURL: URL
    let bytes: Int64
    let resourceID: String?
    let modified: Date
    var contentURL: URL? = nil
    var source: NotchDownloadSource? = nil
}

/// The original partial itself, including Safari's wrapper directory. The
/// payload can move or be extracted without changing which transfer ended.
struct NotchDownloadSource: Hashable {
    let url: URL
    let identity: String
}

/// Capture native progress values once before validating paths on the file queue.
struct NotchDownloadProgressSnapshot {
    let fileURL: URL?
    let fileOperationKind: Progress.FileOperationKind?
    let isFile: Bool
    let isFinished: Bool
    let isPaused: Bool
    let isCancelled: Bool
    let completedUnitCount: Int64
    let totalUnitCount: Int64
    let fractionCompleted: Double
    let isIndeterminate: Bool

    init(_ progress: Progress) {
        fileURL = progress.fileURL
        fileOperationKind = progress.fileOperationKind
        isFile = progress.kind == .file
        isFinished = progress.isFinished
        isPaused = progress.isPaused
        isCancelled = progress.isCancelled
        completedUnitCount = progress.completedUnitCount
        totalUnitCount = progress.totalUnitCount
        fractionCompleted = progress.fractionCompleted
        isIndeterminate = progress.isIndeterminate
    }
}

/// Each change of destination starts a new comparison, unless the previous
/// file actually moved. Keep the last identity across a missing-file callback.
struct NotchDownloadPublication {
    private struct Destination {
        let url: URL
        let baseline: NotchDownloadSupport.FileSnapshot?
        var lastIdentity: String?

        init(_ url: URL, file: NotchDownloadSupport.FileSnapshot?, previous: Destination? = nil) {
            self.url = url
            lastIdentity = file?.identity
            if let previous, let file, previous.lastIdentity == file.identity,
               !FileManager.default.fileExists(atPath: previous.url.path) {
                // A hard link with the original still present cannot prove a move.
                baseline = nil
            } else {
                baseline = file
            }
        }

        mutating func observe(_ path: URL, file: NotchDownloadSupport.FileSnapshot?) {
            if path != url {
                self = Destination(path, file: file, previous: self)
            } else if let file {
                lastIdentity = file.identity
            }
        }
    }

    private var destination: Destination
    private let date = Date()

    init?(_ progress: NotchDownloadProgressSnapshot, folder: URL) {
        guard !progress.isFinished,
              let url = NotchDownloadSupport.publishedURL(progress, folder: folder) else { return nil }
        destination = Destination(url, file: NotchDownloadSupport.fileSnapshot(at: url))
    }

    mutating func item(_ progress: NotchDownloadProgressSnapshot, folder: URL) -> NotchDownloadItem? {
        guard let url = NotchDownloadSupport.publishedURL(progress, folder: folder) else { return nil }
        let file = NotchDownloadSupport.fileSnapshot(at: url)
        destination.observe(url, file: file)
        let expected = NotchDownloadSupport.expectedURL(for: url)
        if progress.isFinished, expected == nil, let file, file != destination.baseline {
            return NotchDownloadItem(id: url.path, url: url, name: url.lastPathComponent,
                                     receivedBytes: file.bytes, fraction: 1, completed: true,
                                     active: false, date: date)
        }

        // After the counter finishes, wait for the file without displaying 100%.
        let fraction = progress.isFinished ? nil : NotchDownloadSupport.fraction(
            completed: progress.completedUnitCount, total: progress.totalUnitCount,
            reportedFraction: progress.fractionCompleted, indeterminate: progress.isIndeterminate)
        return NotchDownloadItem(id: url.path, url: url, name: (expected ?? url).lastPathComponent,
                                 receivedBytes: progress.isFile ? max(0, progress.completedUnitCount) : nil,
                                 fraction: fraction, completed: false,
                                 active: !progress.isFinished && !progress.isPaused, date: date)
    }
}

enum NotchDownloadSupport {
    struct FolderSnapshot {
        let partials: [URL: NotchPartialDownload]
        let files: [NotchDownloadItem]
    }

    static let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey,
    ]

    /// The folder reader and browser notifications accept the same types of entries.
    private static func entryValues(_ url: URL) -> URLResourceValues? {
        guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true,
              values.isDirectory == true || values.isRegularFile == true else { return nil }
        return values
    }

    private static func savedItem(_ url: URL, values: URLResourceValues, date: Date) -> NotchDownloadItem {
        NotchDownloadItem(id: url.path, url: url, name: url.lastPathComponent,
                          receivedBytes: values.fileSize.map(Int64.init), fraction: 1,
                          completed: true, active: false, date: date)
    }

    private static func partialItem(_ url: URL, expected: URL, values: URLResourceValues) -> NotchPartialDownload {
        // Track the wrapper separately. Only its same-named regular payload can
        // supply file identity, size and time in place of the directory.
        var payload: URL?
        var metadata = values
        if values.isDirectory == true {
            let candidate = url.appendingPathComponent(expected.lastPathComponent)
            if let contents = entryValues(candidate), contents.isRegularFile == true {
                payload = candidate
                metadata = contents
            }
        }
        let bytes = metadata.isRegularFile == true ? Int64(metadata.fileSize ?? 0) : 0
        let original = FileInfo(url)
        let identity: String?
        if let payload {
            identity = fileIdentity(at: payload)
        } else {
            identity = original?.fileIdentity
        }
        return NotchPartialDownload(url: url, expectedURL: expected, bytes: bytes, resourceID: identity,
                                    modified: metadata.contentModificationDate ?? .distantPast,
                                    contentURL: payload, source: original?.source(at: url))
    }

    private static func newestFirst(_ lhs: NotchDownloadItem, _ rhs: NotchDownloadItem) -> Bool {
        if lhs.date == rhs.date { return lhs.url.path < rhs.url.path }
        return lhs.date > rhs.date
    }

    static func scanFolder(_ folder: URL) -> FolderSnapshot? {
        var readFailed = false
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants],
            errorHandler: { _, _ in readFailed = true; return false }) else { return nil }

        var partials: [URL: NotchPartialDownload] = [:]
        var files: [NotchDownloadItem] = []
        func keepNewest() {
            guard files.count > maximumListedFiles else { return }
            files.sort(by: newestFirst)
            files.removeSubrange(maximumListedFiles...)
        }

        for case let entry as URL in entries {
            guard let values = entryValues(entry) else { continue }
            let url = entry.standardizedFileURL
            if let expected = expectedURL(for: url) {
                if partials.count < maximumObservedFiles {
                    partials[url] = partialItem(url, expected: expected, values: values)
                }
                continue
            }
            let date = values.addedToDirectoryDate ?? values.creationDate ?? values.contentModificationDate
            files.append(savedItem(url, values: values, date: date ?? .distantPast))
            // Once a row falls outside the newest page, later entries cannot
            // bring it back. Limit scratch storage to two pages during a scan.
            if files.count == 2 * maximumListedFiles { keepNewest() }
        }
        guard !readFailed else { return nil }
        keepNewest()
        return FolderSnapshot(partials: partials, files: files)
    }

    static func mergedItems(active: [NotchDownloadItem], files: [NotchDownloadItem],
                            finished: [NotchDownloadItem]) -> [NotchDownloadItem] {
        var claimed = Set<URL>()
        var rows: [NotchDownloadItem] = []
        func appendUnique(_ items: [NotchDownloadItem]) {
            for item in items where claimed.insert(item.url.standardizedFileURL).inserted {
                rows.append(item)
            }
        }

        // Preserve distinct publishers even if one points at another's eventual
        // destination. Only suppress disk rows and notices under that name.
        appendUnique(active)
        for item in active {
            if let output = expectedURL(for: item.url) { claimed.insert(output.standardizedFileURL) }
        }
        appendUnique(files)
        appendUnique(finished)
        rows.sort(by: newestFirst)
        return rows
    }

    static let maximumObservedFiles = 32
    /// Folder entries the page lists, newest first.
    static let maximumListedFiles = 200
    static let percentSize: CGFloat = 10
    static let compactNameWingThreshold: CGFloat = 94
    private static let compactNameMinimumWing: CGFloat = 64
    private static let compactNameMaximumWing: CGFloat = 160
    /// Progress rounds up to a full hundred near the end, and four of the
    /// languages part the number from its sign, so the narrowest wing cannot
    /// hold the widest reading at full size. It shrinks rather than wrap or
    /// lose a digit.
    static let percentMinimumScale: CGFloat = 0.75

    static func percentFormat(_ language: AppLanguage) -> FloatingPointFormatStyle<Double>.Percent {
        .percent.precision(.fractionLength(0)).locale(Locale(identifier: language.rawValue))
    }

    /// Digits carry no descenders, so their ink is about the cap height.
    static func percentInset(in geometry: NotchGeometry) -> CGFloat {
        geometry.compactActivityEdgeInset(boxHeight: percentSize * 0.72, radius: 0)
    }

    /// Restore the file name only when menus leave a readable wing. Otherwise
    /// the arrow and percent keep their short strip beside the camera.
    static func compactWing(for name: String?, in geometry: NotchGeometry) -> CGFloat {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              let room = geometry.compactSideRoom, room.isFinite,
              room >= compactNameWingThreshold else { return 56 }
        let provisional = geometry.compactDownloadGeometry(wing: compactNameWingThreshold)
        let icon = min(17, provisional.compactActivityContentHeight - NotchLayout.compactEdgeGap * 2)
        let inset = provisional.compactActivityEdgeInset(boxHeight: icon, radius: icon / 2)
        return min(compactNameMaximumWing,
                   max(compactNameMinimumWing, (inset + compactNameContentWidth(name, icon: icon) + 4).rounded(.up)))
    }

    /// The island asks for its geometry on every layout and progress tick, so
    /// the one name on show is measured once rather than each time.
    private static var measuredCompactName: (name: String, icon: CGFloat, width: CGFloat)?

    private static func compactNameContentWidth(_ name: String, icon: CGFloat) -> CGFloat {
        if let measured = measuredCompactName, measured.name == name, measured.icon == icon {
            return measured.width
        }
        // The symbol draws wider than its point size; measuring the size alone
        // left every name a few points short and cut it in the middle.
        let symbol = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: icon, weight: .regular))?
            .size.width ?? icon + 3
        let title = (name as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium)
        ]).width.rounded(.up)
        let width = max(icon, symbol) + 6 + title
        measuredCompactName = (name, icon, width)
        return width
    }

    static func showsCompactName(in geometry: NotchGeometry) -> Bool {
        geometry.compactActivityWingWidth >= compactNameMinimumWing
    }

    struct FileSnapshot: Equatable {
        let identity: String
        let bytes: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
    }

    static func publishedURL(_ progress: NotchDownloadProgressSnapshot, folder: URL) -> URL? {
        guard !progress.isCancelled, let candidate = progress.fileURL else { return nil }
        switch progress.fileOperationKind {
        case .downloading, .receiving:
            guard isDirectChild(candidate, of: folder),
                  isDirectChild(candidate.resolvingSymlinksInPath(), of: folder.resolvingSymlinksInPath())
            else { return nil }
            return candidate.standardizedFileURL
        default:
            return nil
        }
    }

    static func fraction(completed: Int64, total: Int64, reportedFraction: Double,
                         indeterminate: Bool) -> Double? {
        // Counts tell us whether a percentage is meaningful. The publisher
        // supplies the percentage itself, which may reflect weighted work.
        guard total > 0, completed >= 0, !indeterminate, reportedFraction.isFinite else { return nil }
        if reportedFraction <= 0 { return 0 }
        if reportedFraction >= 1 { return 1 }
        return reportedFraction
    }

    static func expectedURL(for partialURL: URL) -> URL? {
        guard partialURL.isFileURL else { return nil }
        switch partialURL.pathExtension.lowercased() {
        case "part", "crdownload", "download":
            let target = partialURL.deletingPathExtension()
            return target.lastPathComponent.isEmpty ? nil : target
        default:
            return nil
        }
    }

    static func isDirectChild(_ url: URL, of folder: URL) -> Bool {
        guard url.isFileURL, folder.isFileURL else { return false }
        // The folder URL may have been created before the directory existed.
        let directory = folder.hasDirectoryPath ? folder : folder.appendingPathComponent("", isDirectory: true)
        return url.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL
    }

    private struct FileInfo {
        let identity: String
        let status: stat

        init?(_ url: URL) {
            guard url.isFileURL else { return nil }
            var value = stat()
            let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                return lstat(path, &value)
            }
            guard result == 0 else { return nil }
            status = value
            identity = "\(value.st_dev):\(value.st_ino)"
        }

        var fileIdentity: String? { status.st_mode & S_IFMT == S_IFREG ? identity : nil }

        func source(at url: URL) -> NotchDownloadSource? {
            guard fileIdentity != nil || status.st_mode & S_IFMT == S_IFDIR else { return nil }
            return NotchDownloadSource(url: url.standardizedFileURL, identity: identity)
        }
    }

    static func fileIdentity(at url: URL) -> String? {
        FileInfo(url)?.fileIdentity
    }

    static func partialSource(at url: URL) -> NotchDownloadSource? {
        guard expectedURL(for: url) != nil else { return nil }
        return FileInfo(url)?.source(at: url)
    }

    static func fileSnapshot(at url: URL) -> FileSnapshot? {
        guard let info = FileInfo(url), let identity = info.fileIdentity else { return nil }
        let modified = info.status.st_mtimespec
        return FileSnapshot(identity: identity, bytes: info.status.st_size,
                            modifiedSeconds: modified.tv_sec, modifiedNanoseconds: modified.tv_nsec)
    }

    /// Browsers tell the Dock about each finished download with its final
    /// path. Safari moves the file out of its .download folder just before,
    /// often too quickly for a folder scan to see the folder at all, and an
    /// archive it opens arrives as the folder it held.
    static let finishedNotification = Notification.Name("com.apple.DownloadFileFinished")

    static func announcedItem(atPath path: String, folder: URL) -> NotchDownloadItem? {
        guard path.hasPrefix("/") else { return nil }
        let announced = URL(fileURLWithPath: path)
        guard isDirectChild(announced.resolvingSymlinksInPath(), of: folder.resolvingSymlinksInPath())
        else { return nil }
        let url = folder.appendingPathComponent(announced.lastPathComponent).standardizedFileURL
        guard expectedURL(for: url) == nil, let values = entryValues(url) else { return nil }
        return savedItem(url, values: values, date: Date())
    }

    static func didFinish(_ partial: NotchPartialDownload, at finalURL: URL,
                          resourceID: String?) -> Bool {
        guard let resourceID, partial.resourceID == resourceID else { return false }
        return finalURL.standardizedFileURL == partial.expectedURL.standardizedFileURL
    }
}
