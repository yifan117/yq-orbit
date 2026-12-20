// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// 2026-12-20 YQ Software Solutions added Finder creation and I/O regression tests.

import Foundation

enum OrbitFinderRefactorTests {
    static func run(_ suite: TestSuite) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-finder-\(UUID())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: folder) }
            try checkPublication(suite, in: folder)
            try checkTemplates(suite, in: folder)
            checkDrain(suite, in: folder)
        } catch {
            suite.expect(false, "Finder fixture failed: \(error)")
        }
    }

    private static func checkPublication(_ suite: TestSuite, in folder: URL) throws {
        let manager = FileManager.default
        let original = folder.appendingPathComponent("original")
        let missing = folder.appendingPathComponent("missing")
        let keep = Data("keep".utf8)
        try keep.write(to: original)

        for (name, payload) in [("Empty", Data()), ("Full", Data("new".utf8))] {
            let first = folder.appendingPathComponent("\(name).tar.gz")
            let second = folder.appendingPathComponent("\(name) 2.tar.gz")
            try manager.createSymbolicLink(at: first, withDestinationURL: original)
            try manager.createSymbolicLink(at: second, withDestinationURL: missing)
            let file = try FinderNewFileCreator.create(payload, filename: name, suffix: "tar.gz", in: folder)
            suite.expect(file.lastPathComponent == "\(name) 3.tar.gz", "both links reserve their names")
            suite.expect(try Data(contentsOf: file) == payload, "the numbered file contains the requested data")
            suite.expect(try manager.destinationOfSymbolicLink(atPath: first.path) == original.path,
                         "the existing link is preserved")
            suite.expect(try manager.destinationOfSymbolicLink(atPath: second.path) == missing.path,
                         "the dangling link is preserved")
            suite.expect(try Data(contentsOf: original) == keep && !manager.fileExists(atPath: missing.path),
                         "neither link target is written")
        }

        let nested = folder.appendingPathComponent("nested", isDirectory: true)
        try manager.createDirectory(at: nested, withIntermediateDirectories: false)
        do {
            _ = try FinderNewFileCreator.create(keep, filename: "nested/name", suffix: "", in: folder)
            suite.expect(false, "a filename cannot redirect publication into another directory")
        } catch CocoaError.fileWriteInvalidFileName {
            suite.expect(try manager.contentsOfDirectory(atPath: nested.path).isEmpty, "invalid names create nothing")
        }

        let count = 12
        let payloads = (0..<count).map { Data(repeating: UInt8($0), count: 4096) }
        let existing = folder.appendingPathComponent("Draft")
        try keep.write(to: existing)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            do {
                let output = try FinderNewFileCreator.create(payloads[index], filename: "Draft", suffix: "", in: folder)
                suite.expect(try Data(contentsOf: output) == payloads[index], "each writer receives its own data")
            } catch {
                suite.expect(false, "concurrent creation failed: \(error)")
            }
        }
        let copies = try (2...(count + 1)).map { try Data(contentsOf: folder.appendingPathComponent("Draft \($0)")) }
        suite.expect(Set(copies) == Set(payloads), "all concurrent payloads survive under distinct names")
        suite.expect(try Data(contentsOf: existing) == keep, "the original draft survives every writer")
        suite.expect(try !manager.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".yqutilities-") },
                     "no staging directories remain")
    }

    private static func checkTemplates(_ suite: TestSuite, in folder: URL) throws {
        let manager = FileManager.default
        let source = folder.appendingPathComponent("source")
        let link = folder.appendingPathComponent("chosen.txt")
        let root = folder.appendingPathComponent("templates", isDirectory: true)
        let bytes = Data(repeating: 42, count: 1_048_577)
        try bytes.write(to: source)
        try manager.createSymbolicLink(at: link, withDestinationURL: source)
        let template = try FinderNewFileTemplateStore.importFile(link, into: root, container: folder)
        let stored = root.appendingPathComponent(template.id.uuidString)
        try Data().write(to: source)
        suite.expect(template.name == link.lastPathComponent, "import uses the chosen link name")
        suite.expect(try FinderNewFileTemplateStore.read(stored) == bytes, "import snapshots the target bytes")
        let mode = try manager.attributesOfItem(atPath: stored.path)[.posixPermissions] as? NSNumber
        suite.expect(mode?.intValue == 0o600, "private copies are owner-only")
        FinderNewFileTemplateStore.remove(template, from: root)
        try manager.createSymbolicLink(at: stored, withDestinationURL: source)
        do {
            _ = try FinderNewFileTemplateStore.read(stored)
            suite.expect(false, "stored template links must be rejected")
        } catch CocoaError.fileReadUnknown {
            suite.expect(true, "stored template links are rejected")
        }
        FinderNewFileTemplateStore.remove(template, from: root)
        suite.expect(try FinderNewFileTemplateStore.read(source).isEmpty, "removing the link keeps its empty target")
        try manager.createDirectory(at: stored, withIntermediateDirectories: false)
        let child = stored.appendingPathComponent("unrelated")
        try bytes.write(to: child)
        FinderNewFileTemplateStore.remove(template, from: root)
        suite.expect((try? Data(contentsOf: child)) == bytes, "template cleanup never recursively deletes a folder")

        let writer = try FileHandle(forWritingTo: source)
        defer { try? writer.close() }
        try writer.truncate(atOffset: UInt64(FinderNewFileItem.maximumTemplateBytes) + 1)
        do {
            _ = try FinderNewFileTemplateStore.read(source)
            suite.expect(false, "oversized templates must be rejected")
        } catch CocoaError.fileReadTooLarge {
            suite.expect(true, "the size limit includes the last byte")
        }
    }

    private static func checkDrain(_ suite: TestSuite, in folder: URL) {
        let io = FinderNewFileIO()
        guard let old = io.ticket else { return suite.expect(false, "missing initial ticket") }
        let gate = DispatchSemaphore(value: 0)
        io.enqueue { _ = gate.wait(timeout: .now() + 5) }
        io.enqueueCreation(in: folder, ticket: old, isConfigured: {
            suite.expect(false, "cancelled requests skip the configuration check")
            return true
        }) { _ in suite.expect(false, "resume must not revive a queued creation") }
        io.suspend()
        io.resume()
        guard let current = io.ticket else {
            gate.signal()
            return suite.expect(false, "missing resumed ticket")
        }
        io.resume()
        let created = DispatchSemaphore(value: 0)
        io.enqueueCreation(in: folder, ticket: current, isConfigured: { Thread.isMainThread }) { directory in
            if directory == folder && !Thread.isMainThread { created.signal() }
        }
        io.enqueueCreation(in: folder, ticket: current, isConfigured: {
            io.suspend()
            io.resume()
            return true
        }) { _ in suite.expect(false, "a teardown during preflight cancels creation") }
        var events: [String] = []
        io.enqueue({ created.wait(timeout: .now()) == .success }) { success in
            suite.expect(!io.isCurrent(current), "the second preflight invalidated the ticket")
            suite.expect(success && Thread.isMainThread && !io.isIdle, "completion remains pending on main")
            events.append("commit")
            io.enqueue({ !Thread.isMainThread }) { offMain in
                suite.expect(offMain && Thread.isMainThread && !io.isIdle, "cleanup completion also counts")
                events.append("cleanup")
            }
        }
        io.whenIdle {
            suite.expect(Thread.isMainThread && io.isIdle, "idle notification is delivered on main after cleanup")
            events.append("idle")
        }
        gate.signal()
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !events.contains("idle") && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        suite.expect(events == ["commit", "cleanup", "idle"], "termination waits for work added by a completion")
    }
}
