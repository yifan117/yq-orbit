// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Tie exclusive scratch locks to scoped lease objects.

import Darwin
import Foundation

/// Scratch belongs to one export, in the app's private macOS temporary folder.
/// Remove it on every normal exit. A crash releases its file lock, so launch
/// and the next export can sweep it without an age guess or a PID reuse race.
/// Live exports in other processes are protected by their own locks.
final class RecorderGIFWorkspace {
    /// A process without a bundle, such as the test binary, keeps its scratch
    /// under its own name instead of in the app's folder.
    static var root: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName,
                                    isDirectory: true)
            .appendingPathComponent("GIF Exports", isDirectory: true)
    }

    let folder: URL
    var fileURL: URL { folder.appendingPathComponent("animation.gif") }
    private var lease: Lease?

    init(root: URL = RecorderGIFWorkspace.root) throws {
        let manager = FileManager.default
        guard PrivateFileStore.createDirectory(at: root, container: root) else {
            throw CocoaError(.fileWriteUnknown)
        }

        // Hold the root across both mkdir and locking the new folder.
        let destination = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        lease = try Self.exclusively(in: root) {
            try manager.createDirectory(at: destination, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
            guard let ticket = Lease(destination, wait: false) else {
                try? manager.removeItem(at: destination)
                throw CocoaError(.fileWriteUnknown)
            }
            return ticket
        }
        folder = destination
    }

    deinit { discard() }

    func discard() {
        guard lease != nil else { return }
        try? FileManager.default.removeItem(at: folder)
        lease = nil
    }

    static func sweep(root: URL = RecorderGIFWorkspace.root) {
        guard FileManager.default.fileExists(atPath: root.path),
              PrivateFileStore.createDirectory(at: root, container: root) else { return }
        try? exclusively(in: root) {}
    }

    private static func exclusively<T>(in root: URL, afterSweep: () throws -> T) throws -> T {
        guard let gate = Lease(root, wait: true) else { throw CocoaError(.fileWriteUnknown) }
        return try withExtendedLifetime(gate) {
            let manager = FileManager.default
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            let entries = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))
            for url in entries ?? [] where UUID(uuidString: url.lastPathComponent) != nil {
                guard let info = try? url.resourceValues(forKeys: keys),
                      info.isDirectory == true, info.isSymbolicLink != true,
                      let abandoned = Lease(url, wait: false) else { continue }
                withExtendedLifetime(abandoned) { try? manager.removeItem(at: url) }
            }
            return try afterSweep()
        }
    }

    /// Only the root lock blocks. Losing a folder lock means another
    /// export still owns it, and sweeping must leave that folder alone.
    private final class Lease {
        private let descriptor: Int32

        init?(_ directory: URL, wait: Bool) {
            let path = directory.appendingPathComponent(".lease").path
            let fd = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return nil }
            guard flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
                Darwin.close(fd)
                return nil
            }
            descriptor = fd
        }

        deinit { Darwin.close(descriptor) }
    }
}
