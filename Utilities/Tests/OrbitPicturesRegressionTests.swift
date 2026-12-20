// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitPicturesRegressionTests {
    static func run(_ suite: TestSuite) {
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appendingPathComponent("orbit-pictures-\(UUID())", isDirectory: true)
        defer { try? manager.removeItem(at: scratch) }
        func mode(_ url: URL) throws -> Int? {
            try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        do {
            let cache = scratch.appendingPathComponent("history", isDirectory: true)
            try manager.createDirectory(at: cache, withIntermediateDirectories: true)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cache.path)
            let alias = scratch.appendingPathComponent("alias")
            try manager.createSymbolicLink(at: alias, withDestinationURL: cache)
            let linked = RecentCaptureStore(directoryURL: alias)
            suite.expect(!linked.loadIfNeeded() && !linked.persist() && (try? mode(cache)) == 0o755,
                         "a linked cache cannot change the target's permissions or create an index")
            let store = RecentCaptureStore(directoryURL: cache)
            suite.expect(store.loadIfNeeded() && (try? mode(cache)) == 0o700,
                         "opening an existing directory restores owner-only access")

            let destination = cache.appendingPathComponent("image.png")
            let original = cache.appendingPathComponent("original.png")
            try Data([1]).write(to: original)
            try manager.createSymbolicLink(at: destination, withDestinationURL: original)
            do {
                try RecentCaptureStore.write(Data([2]), to: destination)
                suite.expect(false, "an existing symbolic link must refuse replacement")
            } catch let error as CocoaError {
                suite.expect(error.code == .fileWriteInvalidFileName && (try? Data(contentsOf: original)) == Data([1]),
                             "refused writes preserve the linked file and report an invalid destination")
            }

            let replacement = cache.appendingPathComponent("new.png")
            try manager.linkItem(at: original, to: replacement)
            try RecentCaptureStore.write(Data([3]), to: replacement)
            suite.expect((try? mode(replacement)) == 0o600 && (try? Data(contentsOf: replacement)) == Data([3])
                         && (try? Data(contentsOf: original)) == Data([1]),
                         "atomic replacement creates a private file without rewriting the other hard link")
        } catch {
            suite.expect(false, "capture storage fixture failed with \(error)")
        }
    }
}
