// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

import Foundation

/// The app's Application Support container and the only way its contents are
/// created.
///
/// Everything kept there is the user's own material: clipboard history, shelf
/// files, recordings and the deletion tokens for temporary share links. A plain
/// `createDirectory` and `Data.write` take whatever the process umask gives,
/// typically 0755 and 0644, which leaves that material readable by every other
/// account on the Mac. Directories are created owner-only, files are written
/// owner-only, and both are set again on every write, so a container an earlier
/// version left readable heals itself.
enum PrivateFileStore {
    private static let directoryPermissions = 0o700
    private static let filePermissions = 0o600

    /// `~/Library/Application Support/<bundle id>`, nil outside a real bundle.
    /// Building the URL touches no disk; `createDirectory(at:)` does that.
    static var containerURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier
        else { return nil }
        return base.appendingPathComponent(bundleID, isDirectory: true)
    }

    /// Creates `url` and its parents owner-only. `container` bounds how far up
    /// the tightening walks and exists so tests can name their own root.
    @discardableResult
    static func createDirectory(at url: URL, container: URL? = containerURL) -> Bool {
        let manager = FileManager.default
        guard (try? manager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: directoryPermissions])) != nil
        else { return false }
        for directory in directoriesToTighten(from: url, container: container) {
            try? manager.setAttributes([.posixPermissions: directoryPermissions],
                                       ofItemAtPath: directory.path)
        }
        return true
    }

    /// Atomic, owner-only write. `.atomic` swaps in a freshly created file, so
    /// the mode belongs after every write rather than once at creation.
    @discardableResult
    static func write(_ data: Data, to url: URL) -> Bool {
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: filePermissions],
                                               ofItemAtPath: url.path)
        return true
    }

    /// `url` plus every directory between it and `container`, the container
    /// included. `createDirectory` leaves directories that already exist with
    /// the mode they were created with, so a container from a version that made
    /// it world readable is only fixed by setting the whole chain. Nothing above
    /// the container is ever touched: that part belongs to macOS, not to us.
    static func directoriesToTighten(from url: URL, container: URL?) -> [URL] {
        let leaf = url.standardizedFileURL
        guard let root = container?.standardizedFileURL, root.path != "/" else { return [leaf] }
        let components = leaf.pathComponents
        let boundary = root.pathComponents
        guard components.starts(with: boundary) else { return [leaf] }

        // The component count bounds traversal even when an ancestor URL
        // changes its trailing slash. Never cross into a sibling container.
        var path = [leaf]
        var directory = leaf
        for _ in components.dropFirst(boundary.count) {
            directory.deleteLastPathComponent()
            path.append(directory)
        }
        return path
    }
}
