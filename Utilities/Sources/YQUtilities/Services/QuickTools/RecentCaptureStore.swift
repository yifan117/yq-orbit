// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Modelled index recovery and commit state explicitly.

import Darwin
import Foundation

struct RecentCaptureEntry: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case screenshot
        case recording
    }

    let id: UUID
    let kind: Kind
    let createdAt: Date
    let screenshotName: String?
    let recordingPath: String?
    let thumbnailName: String?
    let scale: Double?
    let anchorX: Double?
    let anchorY: Double?
    let anchorWidth: Double?
    let anchorHeight: Double?

    var audioOnly: Bool? = nil
    var screenshotDigest: Data?

    func screenshotURL(in root: URL?) -> URL? {
        guard kind == .screenshot, let screenshotName,
              screenshotName == "\(id.uuidString).png" else { return nil }
        return root?.appendingPathComponent(screenshotName)
    }

    var recordingURL: URL? {
        guard let recordingPath else { return nil }
        return URL(fileURLWithPath: recordingPath)
    }
}

/// Private capture files are immutable. A rename, replacement or in-place
/// edit must not turn a thumbnail into a copy of a different image.
struct RecentCaptureFileVersion: Equatable {
    private let device: dev_t
    private let inode: ino_t
    private let seconds: Int
    private let nanoseconds: Int

    private init?(_ descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        seconds = info.st_ctimespec.tv_sec
        nanoseconds = info.st_ctimespec.tv_nsec
    }

    static func at(_ url: URL) -> Self? {
        let fd = open(url.path, O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        return Self(fd)
    }

    func read(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard Self(fd) == self, let bytes = try? file.readToEnd(),
              Self(fd) == self else { return nil }
        return bytes
    }
}

/// Queue-confined history storage. Only a readable index permits writes, and
/// only a committed index permits cleanup of the files it no longer references.
final class RecentCaptureStore {
    let directoryURL: URL?
    var entries: [RecentCaptureEntry] = []
    private enum Index {
        case unread
        case absent
        case saved([RecentCaptureEntry])
    }

    private var index = Index.unread
    private let manager = FileManager.default

    init(directoryURL: URL?) {
        self.directoryURL = directoryURL
    }

    func loadIfNeeded() -> Bool {
        guard case .unread = index else { return true }
        guard let root = directoryURL else { return false }
        do {
            try prepareRoot(root)
            if let snapshot = try readIndex(in: root) {
                index = .saved(snapshot)
                entries = snapshot.sorted { $0.createdAt > $1.createdAt }
            } else {
                index = .absent
                entries = []
            }
            return true
        } catch {
            return false
        }
    }

    // Only a new, empty cache can start without an index. All other
    // failures leave the store unread, allowing a later load to retry.
    private func readIndex(in root: URL) throws -> [RecentCaptureEntry]? {
        let file = root.appendingPathComponent("history.json")
        do {
            let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard metadata.isRegularFile == true, metadata.isSymbolicLink != true else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try JSONDecoder().decode([RecentCaptureEntry].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let names = try manager.contentsOfDirectory(atPath: root.path)
            if names.contains(where: ScreenshotSupport.isRecentCaptureCacheFileName) { throw error }
            return nil
        }
    }

    @discardableResult
    func persist() -> Bool {
        guard let root = directoryURL else { return false }
        switch index {
        case .unread:
            return false
        case .saved(let snapshot) where snapshot == entries:
            break
        case .absent, .saved:
            do {
                try prepareRoot(root)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let bytes = try encoder.encode(entries)
                try Self.write(bytes, to: root.appendingPathComponent("history.json"))
                index = .saved(entries)
            } catch {
                return false
            }
        }
        removeOrphanedCacheFiles(in: root)
        return true
    }

    private func prepareRoot(_ root: URL) throws {
        try manager.createDirectory(at: root, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }

    static func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path),
           (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try data.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func removeOrphanedCacheFiles(in root: URL) {
        var retained = Set<String>()
        for entry in entries {
            if let name = entry.screenshotName { retained.insert(name) }
            if let name = entry.thumbnailName { retained.insert(name) }
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let files = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys,
                                                          options: .skipsHiddenFiles) else { return }
        for file in files {
            let name = file.lastPathComponent
            guard !retained.contains(name), ScreenshotSupport.isRecentCaptureCacheFileName(name),
                  Self.isRegularFile(file) else { continue }
            try? manager.removeItem(at: file)
        }
    }

    static func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }
}
