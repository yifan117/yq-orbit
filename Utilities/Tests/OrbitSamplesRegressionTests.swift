// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitSamplesRegressionTests {
    static func run(_ suite: TestSuite) {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            do {
                try await checkDestinations(suite)
            } catch {
                suite.expect(false, "audio save fixture failed: \(error)")
            }
        }
        suite.expect(done.wait(timeout: .now() + 10) == .success, "audio save checks complete")
    }

    private static func checkDestinations(_ suite: TestSuite) async throws {
        let files = FileManager.default
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? files.temporaryDirectory
        let sandbox = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: sandbox) }
        let recordings = sandbox.appendingPathComponent("Recordings", isDirectory: true)
        let store = RecorderTakeStore(root: recordings)
        guard let take = store.makeTake(audioContainer: .m4a) else {
            suite.expect(false, "the store creates a private audio take")
            return
        }
        let payload = Data([1, 3, 5, 7])
        try payload.write(to: take.videoURL)
        store.finishAudioCapture(take, written: true)

        let alias = sandbox.appendingPathComponent("linked", isDirectory: true)
        try files.createSymbolicLink(at: alias, withDestinationURL: take.folder)
        for url in [recordings.appendingPathComponent("root.m4a"),
                    alias.appendingPathComponent("nested.m4a"),
                    sandbox.appendingPathComponent("wrong.mov")] {
            do {
                try await store.saveAudio(take, to: url)
                suite.expect(false, "reject unsafe audio destination \(url.lastPathComponent)")
            } catch let error as CocoaError where error.code == .fileWriteInvalidFileName {
                suite.expect(store.owns(take) && !files.fileExists(atPath: url.path),
                             "an invalid destination leaves the original available for retry")
            }
        }

        let sibling = sandbox.appendingPathComponent("Recordings Backup", isDirectory: true)
        try files.createDirectory(at: sibling, withIntermediateDirectories: false)
        let occupied = sibling.appendingPathComponent("existing.m4a")
        let original = Data([8, 6, 4, 2])
        try original.write(to: occupied)
        do {
            try await store.saveAudio(take, to: occupied)
            suite.expect(false, "audio publication refuses an existing file")
        } catch {
            let failure = error as NSError
            suite.expect(failure.domain == NSPOSIXErrorDomain && failure.code == Int(EEXIST),
                         "exclusive publication reports a destination collision")
        }
        let existing = try Data(contentsOf: occupied)
        let entries = try files.contentsOfDirectory(atPath: sibling.path)
        suite.expect(existing == original && entries == [occupied.lastPathComponent] && store.owns(take),
                     "a collision preserves both files and removes the staging directory")

        let destination = sibling.appendingPathComponent("saved.M4A")
        try await store.saveAudio(take, to: destination)
        let saved = try Data(contentsOf: destination)
        let finalEntries = try files.contentsOfDirectory(atPath: sibling.path)
        suite.expect(saved == payload && !files.fileExists(atPath: take.folder.path),
                     "a sibling sharing the root prefix accepts an uppercase extension on retry")
        suite.expect(Set(finalEntries) == [occupied.lastPathComponent, destination.lastPathComponent],
                     "successful publication leaves only the requested files")
    }
}
