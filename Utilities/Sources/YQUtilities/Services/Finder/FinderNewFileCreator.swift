// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// 2026-12-20 YQ Software Solutions reworked Finder creation, template storage and I/O.

import AppKit
import CoreFoundation
import Darwin
import Foundation

enum FinderNewFileCreator {
    static func create(_ kind: FinderNewFileKind, in directory: URL, templates: URL?) throws -> URL {
        let item = FinderNewFileItem(suffix: kind.rawValue, builtIn: kind)
        return try create(item, in: directory, templateDirectory: nil, bundledTemplates: templates)
    }

    static func create(_ item: FinderNewFileItem, in directory: URL,
                       templateDirectory: URL?, bundledTemplates: URL? = nil) throws -> URL {
        guard let definition = item.normalized else { throw CocoaError(.fileWriteInvalidFileName) }
        let bytes = try contents(of: definition, imported: templateDirectory, bundled: bundledTemplates)
        return try create(bytes, filename: definition.filename, suffix: definition.suffix, in: directory)
    }

    private static func contents(of item: FinderNewFileItem, imported: URL?, bundled: URL?) throws -> Data {
        if let template = item.template {
            guard let imported else { throw CocoaError(.fileReadNoSuchFile) }
            return try FinderNewFileTemplateStore.read(imported.appendingPathComponent(template.id.uuidString))
        }
        guard item.hasBuiltInContent, let kind = item.builtIn else { return Data() }
        if kind == .json { return Data("{}\n".utf8) }
        guard kind.usesTemplate else { return Data() }
        guard let bundled else { throw CocoaError(.fileReadNoSuchFile) }
        let bytes = try Data(contentsOf: bundled.appendingPathComponent("Blank.\(kind.rawValue)"))
        guard !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return bytes
    }

    // Keep the two failure points independently injectable for partial-write and collision tests.
    static func create(_ contents: Data, filename: String, suffix: String, in directory: URL,
                       writeStaged: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .withoutOverwriting) },
                       publish: (URL, URL) throws -> Void = publishExclusively) throws -> URL {
        let names = try Destination(directory: directory, filename: filename, suffix: suffix)
        if contents.isEmpty {
            // No payload can leak through a partial write, even on volumes without exclusive rename.
            return try names.claim { try contents.write(to: $0, options: .withoutOverwriting) }
        }

        return try withStagingFile(in: directory) { file in
            try writeStaged(contents, file)
            return try names.claim { try publish(file, $0) }
        }
    }

    private struct Destination {
        let directory: URL
        let stem: String
        let ending: String

        init(directory: URL, filename: String, suffix: String) throws {
            guard FinderNewFileRequest.isLocalDirectoryURL(directory),
                  !filename.isEmpty, filename != ".", filename != "..",
                  !filename.contains("/"), !suffix.contains("/"),
                  !filename.contains("\0"), !suffix.contains("\0") else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            guard info.isDirectory == true, info.isPackage != true else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            self.directory = directory
            stem = filename
            ending = suffix.isEmpty ? "" : ".\(suffix)"
        }

        /// Try each name atomically, including collisions with dangling links.
        func claim(_ attempt: (URL) throws -> Void) throws -> URL {
            for index in 1...10_000 {
                let base = index == 1 ? stem : "\(stem) \(index)"
                let candidate = directory.appendingPathComponent(base + ending, isDirectory: false)
                do {
                    try attempt(candidate)
                    return candidate
                } catch CocoaError.fileWriteFileExists {
                    continue
                }
            }
            throw CocoaError(.fileWriteFileExists)
        }
    }

    // mkdtemp creates a private directory on the destination volume. Clean up only
    // the two paths we own, even when publication leaves the staged hard link behind.
    private static func withStagingFile(in directory: URL, _ body: (URL) throws -> URL) throws -> URL {
        let pattern = directory.appendingPathComponent(".yqutilities-new-file-XXXXXX", isDirectory: false)
        var path = Array(pattern.path.utf8CString)
        guard mkdtemp(&path) != nil else { throw posixError(errno, at: pattern) }
        let folder = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        let file = folder.appendingPathComponent("content", isDirectory: false)
        defer {
            _ = Darwin.unlink(file.path)
            _ = Darwin.rmdir(folder.path)
        }
        return try body(file)
    }

    static func publishExclusively(_ staged: URL, to destination: URL) throws {
        let source = staged.path
        let target = destination.path
        if renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 { return }
        let failure = errno
        switch failure {
        case ENOTSUP, ENOSYS:
            // link also inserts a complete file in a single no-replace operation.
            // If neither operation is supported, leave the destination alone.
            if Darwin.link(source, target) != 0 { throw posixError(errno, at: destination) }
        default:
            throw posixError(failure, at: destination)
        }
    }

    private static func posixError(_ code: Int32, at url: URL) -> Error {
        if code == EEXIST { return CocoaError(.fileWriteFileExists) }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }
}

/// Imported template files are private snapshots. The menu gets only their presentation data.
enum FinderNewFileTemplateStore {
    static var directory: URL? {
        PrivateFileStore.containerURL?.appendingPathComponent("FinderNewFileTemplates", isDirectory: true)
    }

    // Validate the same descriptor we read. URL metadata may be cached across a
    // replacement. Nonblocking open lets us reject a FIFO without waiting for a writer.
    static func read(_ url: URL) throws -> Data {
        guard url.isFileURL, !url.path.contains("\0") else { throw CocoaError(.fileReadUnknown) }
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: throw CocoaError(.fileReadNoSuchFile)
            case EPERM, EACCES: throw CocoaError(.fileReadNoPermission)
            default: throw CocoaError(.fileReadUnknown)
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileReadUnknown)
        }

        let limit = FinderNewFileItem.maximumTemplateBytes
        guard info.st_size <= limit else { throw CocoaError(.fileReadTooLarge) }
        // Probe one byte beyond the budget in case the source grew after fstat.
        var bytes = Data()
        while true {
            let remaining = limit - bytes.count
            guard let part = try handle.read(upToCount: min(remaining + 1, 1 << 20)), !part.isEmpty else {
                return bytes
            }
            guard part.count <= remaining else { throw CocoaError(.fileReadTooLarge) }
            bytes.append(part)
        }
    }

    static func importFile(_ source: URL, into root: URL? = directory,
                           container: URL? = PrivateFileStore.containerURL) throws -> FinderNewFileItem.Template {
        guard let root else { throw CocoaError(.fileWriteNoPermission) }
        let snapshot = try readSelection(source)
        let id = UUID()
        let destination = root.appendingPathComponent(id.uuidString, isDirectory: false)
        guard PrivateFileStore.createDirectory(at: root, container: container),
              PrivateFileStore.write(snapshot, to: destination) else { throw CocoaError(.fileWriteUnknown) }
        return FinderNewFileItem.Template(id: id, name: source.lastPathComponent)
    }

    // Only a user-selected source may resolve a link. Release access before storing the copy.
    private static func readSelection(_ source: URL) throws -> Data {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        return try read(source.resolvingSymlinksInPath())
    }

    static func remove(_ template: FinderNewFileItem.Template, from root: URL? = directory) {
        guard let root else { return }
        // Never recursively remove a directory substituted for a stored file.
        _ = Darwin.unlink(root.appendingPathComponent(template.id.uuidString, isDirectory: false).path)
    }
}

/// The serial queue owns file operations. Admission uses a separate lock so
/// teardown can revoke queued requests while a write is in progress.
final class FinderNewFileIO {
    private let worker = DispatchQueue(label: "com.yqsoftware.utilities.finder-new-file.io", qos: .userInitiated)
    private let pending = DispatchGroup()
    private let lock = NSLock()
    private var generation: UUID? = UUID()

    var ticket: UUID? { lock.withLock { generation } }

    func isCurrent(_ ticket: UUID) -> Bool { self.ticket == ticket }

    func suspend() {
        lock.withLock { generation = nil }
    }

    func resume() {
        lock.withLock {
            if generation == nil { generation = UUID() }
        }
    }

    func enqueue(_ work: @escaping () -> Void) {
        worker.async(group: pending) { work() }
    }

    func enqueueCreation(in directory: URL, ticket: UUID, isConfigured: @escaping () -> Bool,
                         create: @escaping (URL) -> Void) {
        enqueue {
            // A request admitted earlier can wait behind slow writes. Recheck its
            // generation and settings immediately before starting disk I/O.
            guard self.checkOnMain({ self.isCurrent(ticket) && isConfigured() }),
                  self.isCurrent(ticket) else { return }
            create(directory)
        }
    }

    func enqueue<T>(_ work: @escaping () -> T, completion: @escaping (T) -> Void) {
        enqueue { [pending] in
            let value = work()
            // Extend this operation before the worker leaves the group. A main
            // completion can enqueue cleanup without an intervening idle state.
            pending.enter()
            Self.onMain {
                defer { pending.leave() }
                completion(value)
            }
        }
    }

    // AppKit may be in a modal termination loop inside a main-queue callback.
    // Deliver in either mode and wake the run loop even when there are no events.
    static func onMain(_ work: @escaping () -> Void) {
        let loop = CFRunLoopGetMain()
        let modes = [RunLoop.Mode.default.rawValue, RunLoop.Mode.modalPanel.rawValue] as CFArray
        CFRunLoopPerformBlock(loop, modes, work)
        CFRunLoopWakeUp(loop)
    }

    var isIdle: Bool { pending.wait(timeout: .now()) == .success }

    func checkOnMain(_ check: @escaping () -> Bool) -> Bool {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let ready = DispatchSemaphore(value: 0)
        var allowed = false
        Self.onMain {
            allowed = check()
            ready.signal()
        }
        ready.wait()
        return allowed
    }

    /// Called on main after admission stops. The completion may enqueue
    /// cleanup work, so recheck idleness before delivering the barrier.
    func whenIdle(_ completion: @escaping () -> Void) {
        pending.notify(queue: .global(qos: .userInitiated)) {
            Self.onMain {
                if self.isIdle { completion() }
                else { self.whenIdle(completion) }
            }
        }
    }

    /// Call only from the teardown worker; the main thread must stay responsive.
    func waitUntilIdle() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        pending.wait()
    }
}
