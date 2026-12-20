// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Track incremental and restored prefix checks with explicit verification outcomes.

import Darwin
import Foundation

/// The root has already been resolved by AgentLogRoot. Never resolve a link
/// in a transcript path: the same open that checks the path supplies the
/// descriptor used for enumeration, metadata, checksums and actual reads.
struct CursorTranscriptAccess {
    let root: URL

    /// Resolve descendants relative to an opened directory. Callers supply
    /// only admitted transcript components, never an absolute path or "..".
    private func descriptor(for relative: String, flags: Int32) -> Int32 {
        let options = flags | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
        if relative.isEmpty { return open(root.path, options) }
        let parent = open(root.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { return -1 }
        defer { close(parent) }
        return openat(parent, relative, options)
    }

    var exists: Bool {
        let fd = descriptor(for: "", flags: O_EVTONLY | O_DIRECTORY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    func entries(at components: [String]) -> [String] {
        guard components.allSatisfy({ part in
            !part.isEmpty && !part.hasPrefix(".") && !part.contains("/") && !part.utf8.contains(0)
        }) else { return [] }

        let relative = components.joined(separator: "/")
        let fd = descriptor(for: relative, flags: O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return [] }
        guard let stream = fdopendir(fd) else { close(fd); return [] }
        defer { closedir(stream) }

        // Decode each name while readdir still owns its buffer. Invalid UTF-8
        // must never produce a replacement spelling for a later lookup.
        let records = AnyIterator { readdir(stream) }
        return records.compactMap { record in
            let count = Int(record.pointee.d_namlen)
            return withUnsafeBytes(of: &record.pointee.d_name) { bytes -> String? in
                guard let name = String(bytes: bytes.prefix(count), encoding: .utf8),
                      !name.hasPrefix(".") else { return nil }
                return name
            }
        }
    }

    struct File {
        let handle: FileHandle
        let info: stat

        func fingerprint(upTo offset: UInt64) -> UInt64? {
            withExtendedLifetime(handle) { AgentLogReader.fingerprint(handle.fileDescriptor, upTo: offset) }
        }

        func read(into bytes: UnsafeMutableRawBufferPointer, at offset: UInt64) -> Bool {
            withExtendedLifetime(handle) {
                pread(handle.fileDescriptor, bytes.baseAddress, bytes.count, off_t(offset)) == bytes.count
            }
        }
    }

    func info(at path: String) -> stat? {
        guard let file = openFile(at: path, mode: O_EVTONLY) else { return nil }
        defer { try? file.handle.close() }
        return file.info
    }

    func openFile(at path: String, mode: Int32 = O_RDONLY) -> File? {
        guard !path.utf8.contains(0), AgentLogRoot(provider: .cursor, url: root).accepts(path) else { return nil }
        let relative = String(path.dropFirst(root.path.count + 1))
        let fd = descriptor(for: relative, flags: mode)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { close(fd); return nil }
        return File(handle: FileHandle(fileDescriptor: fd, closeOnDealloc: true), info: info)
    }
}

/// The checksum follows the bytes handed to the parser. A growing transcript
/// can also have edits anywhere before the old EOF, even when both edges match.
struct CursorTranscriptPrefix {
    private static let basis: UInt64 = 0xCBF2_9CE4_8422_2325
    private static func mix(_ bytes: UnsafeRawBufferPointer, into value: UInt64) -> UInt64 {
        bytes.reduce(value) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    /// A saved cursor resumes at the last committed line boundary. Live reads
    /// also verify the unfinished bytes they carry into the next append.
    private(set) var boundaryChecksum: UInt64
    private var checksum: UInt64
    init(restoring value: UInt64? = nil) {
        boundaryChecksum = value ?? Self.basis
        checksum = boundaryChecksum
    }

    mutating func append(_ chunk: Data, pending: Int) {
        chunk.withUnsafeBytes { bytes in
            let committed = bytes.count - pending
            if committed >= 0 {
                boundaryChecksum = Self.mix(UnsafeRawBufferPointer(rebasing: bytes[..<committed]), into: checksum)
                checksum = Self.mix(UnsafeRawBufferPointer(rebasing: bytes[committed...]), into: boundaryChecksum)
            } else {
                checksum = Self.mix(bytes, into: checksum)
            }
        }
    }

    /// Snapshot the expected checksum and EOF together. A new write queues a
    /// separate verification even if this one has already crossed the edit.
    private struct Pass {
        let length: UInt64
        let target: UInt64
        var consumed: UInt64 = 0
        var hash = CursorTranscriptPrefix.basis

        enum Result { case incomplete, verified, mismatch }

        mutating func read(_ file: CursorTranscriptAccess.File, limit: UInt64) -> Result {
            let size = Int(min(length - consumed, limit))
            if size == 0 { return hash == target ? .verified : .mismatch }
            let next = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: size) { storage -> UInt64? in
                let raw = UnsafeMutableRawBufferPointer(storage)
                guard file.read(into: raw, at: consumed) else { return nil }
                return CursorTranscriptPrefix.mix(UnsafeRawBufferPointer(raw), into: hash)
            }
            guard let next else { return .mismatch }
            consumed += UInt64(size)
            hash = next
            if consumed < length { return .incomplete }
            return hash == target ? .verified : .mismatch
        }
    }

    private var active: Pass?
    private var pending = false
    var needsVerification: Bool { pending || active != nil }
    var checkedBytes: UInt64 { active?.consumed ?? 0 }

    mutating func matches(_ file: CursorTranscriptAccess.File, offset: UInt64, grew: Bool) -> Bool {
        pending = pending || (grew && offset != 0)
        guard needsVerification else { return true }
        if active == nil {
            active = Pass(length: offset, target: checksum)
            pending = false
        }
        guard var step = active else { return true }
        let slice = min(max(8192, step.length / 8), 65536)
        switch step.read(file, limit: grew ? slice : 1 << 20) {
        case .mismatch: return false
        case .incomplete: active = step
        case .verified: active = nil
        }
        return true
    }

    static func matches(_ file: CursorTranscriptAccess.File, upTo offset: UInt64, checksum: UInt64,
                        shouldContinue: () -> Bool) -> Bool? {
        guard offset <= UInt64(max(0, file.info.st_size)) else { return false }
        var step = Pass(length: offset, target: checksum)
        while shouldContinue() {
            switch step.read(file, limit: 1 << 20) {
            case .incomplete: continue
            case .verified: return true
            case .mismatch: return false
            }
        }
        return nil
    }
}
