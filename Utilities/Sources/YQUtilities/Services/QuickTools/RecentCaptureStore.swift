// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Modelled index recovery and commit state explicitly.
// Modified by YQ Software Solutions on 2026-12-20. Scoped file version checks and reads to a single descriptor owner.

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

    // Every path component must be real. Keep the descriptor open across
    // both identity checks and the read, with a single close on every exit.
    private static func withFile<Result>(_ url: URL, mode: Int32,
                                         perform: (Int32, Self) -> Result?) -> Result? {
        let descriptor = open(url.path, mode | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard let version = Self(descriptor) else { return nil }
        return perform(descriptor, version)
    }

    static func at(_ url: URL) -> Self? {
        withFile(url, mode: O_EVTONLY) { _, version in version }
    }

    func read(_ url: URL) -> Data? {
        Self.withFile(url, mode: O_RDONLY | O_NONBLOCK) { descriptor, before in
            guard before == self else { return nil }
            let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
            let bytes = try? reader.readToEnd()
            return Self(descriptor) == before ? bytes : nil
        }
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

    private enum CacheDestination {
        case directory, file

        var attributes: [FileAttributeKey: Any] {
            [.posixPermissions: self == .directory ? 0o700 : 0o600]
        }

        func validate(_ url: URL) throws {
            let keys: Set<URLResourceKey> = self == .directory
                ? [.isDirectoryKey, .isSymbolicLinkKey] : [.isSymbolicLinkKey]
            let metadata = try url.resourceValues(forKeys: keys)
            guard metadata.isSymbolicLink != true,
                  self == .file || metadata.isDirectory == true else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
    }

    private func prepareRoot(_ root: URL) throws {
        let directory = CacheDestination.directory
        try manager.createDirectory(at: root, withIntermediateDirectories: true, attributes: directory.attributes)
        // Creation can succeed for an existing directory without applying its mode.
        try directory.validate(root)
        try manager.setAttributes(directory.attributes, ofItemAtPath: root.path)
    }

    static func write(_ data: Data, to url: URL) throws {
        let file = CacheDestination.file
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) { try file.validate(url) }
        try data.write(to: url, options: .atomic)
        try manager.setAttributes(file.attributes, ofItemAtPath: url.path)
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
