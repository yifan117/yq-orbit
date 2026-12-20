// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Verify stored redactions and expiry of private takes.

import Foundation

enum OrbitVideoRegressionTests {
    static func run(_ suite: TestSuite) {
        do {
            try storedRegions(suite)
        } catch {
            suite.expect(false, "blur fixture failed with \(error)")
        }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            do {
                try await expiry(suite)
            } catch {
                suite.expect(false, "take fixture failed with \(error)")
            }
        }
        suite.expect(done.wait(timeout: .now() + 10) == .success, "take sweep completes")
    }

    private static func storedRegions(_ suite: TestSuite) throws {
        let id = UUID()
        var fields: [String: Any] = ["id": id.uuidString, "start": 1, "end": 4,
                                     "x": 0.2, "y": 0.1, "width": 0.5, "height": 0.3]
        func decode() throws -> RecorderBlurRegion {
            let data = try JSONSerialization.data(withJSONObject: fields)
            return try JSONDecoder().decode(RecorderBlurRegion.self, from: data)
        }
        let legacy = RecorderBlurRegion(id: id, start: 1, end: 4,
                                        rect: CGRect(x: 0.2, y: 0.1, width: 0.5, height: 0.3))
        suite.expect(try decode() == legacy, "legacy blur keeps its area, interval and original strength")
        fields["strength"] = NSNull()
        suite.expect(try decode() == legacy, "null strength uses the legacy default")
        fields["strength"] = 8
        fields["width"] = -0.5
        let raw = try decode()
        suite.expect(raw.width == -0.5 && raw.strength == 8, "decoding leaves validation to sanitization")
        fields["strength"] = "5"
        suite.expect((try? decode()) == nil, "a mistyped strength is not an absent strength")
        fields["strength"] = 4
        fields.removeValue(forKey: "end")
        suite.expect((try? decode()) == nil, "interval fields remain mandatory")
    }

    private static func expiry(_ suite: TestSuite) async throws {
        let files = FileManager.default
        let tmp = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0) }
            ?? files.temporaryDirectory
        let sandbox = tmp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: sandbox, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: sandbox) }
        let root = sandbox.appendingPathComponent("Recordings", isDirectory: true)
        let store = RecorderTakeStore(root: root)
        guard let expired = store.makeTake(), let owned = store.makeTake(), let empty = store.makeTake(),
              let recording = store.makeTake(audioContainer: .mov),
              let ready = store.makeTake(audioContainer: .m4a) else {
            suite.expect(false, "creates synthetic takes")
            return
        }
        for take in [expired, owned, recording] { try Data().write(to: take.videoURL) }
        try Data([1]).write(to: ready.videoURL)
        store.finishAudioCapture(ready, written: true)
        guard let finished = store.finishedAt(expired) else { throw CocoaError(.fileReadUnknown) }
        let cutoff = finished.addingTimeInterval(RecorderSupport.orphanMaxAge)
        let sweep = RecorderTakeStore(root: root)
        await sweep.sweep(keeping: [owned.id], now: cutoff)
        suite.expect(files.fileExists(atPath: expired.folder.path), "exact age boundary is inclusive for retention")
        suite.expect(!files.fileExists(atPath: empty.folder.path), "unwritten takes have a shorter lifetime")
        let later = cutoff.addingTimeInterval(600)
        await sweep.sweep(keeping: [owned.id], now: later)
        suite.expect(Set(sweep.takes().map(\.id)) == [owned.id, recording.id, ready.id],
                     "only the expired unowned and unleased empty master is removed")
        store.finishAudioCapture(recording, written: false)
        await sweep.sweep(now: later)
        suite.expect(sweep.takes() == [ready], "released takes expire while marked audio is recoverable")
    }
}
