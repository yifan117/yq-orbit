// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Scan incoming CLI lines incrementally and compact consumed storage on writes.
// YQ Software Solutions modification 2026-12-20 — Frame CLI requests in one throwing write path.

import Darwin
import Foundation

/// One conversation with an agent CLI over its standard input and output,
/// a JSON message a line. Every answer waits on one deadline, so a server
/// that stalls costs the conversation's time at most. Blocks its caller:
/// run it on a work queue of its own. One given a cancellation also ends
/// as soon as that is cancelled, and is gone once `end()` returns.
class AgentCLIConversation {
    /// Far above any answer here; a server that writes more is not one.
    private static let maximumBuffer = 4 << 20

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let deadline: DispatchTime
    private let cancellation: BoundedProcessCancellation?
    private let arrived = DispatchSemaphore(value: 0)
    private let exited = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var incoming = Inbox()

    /// Keep offsets into the current storage. A response split across many
    /// writes is scanned once, and a burst of short lines need not shift the
    /// entire buffer on every read.
    private struct Inbox {
        enum Read { case message(Data), waiting, finished }
        var bytes = Data()
        var start = 0
        var scanned = 0
        var closed = false

        mutating func accept(_ chunk: Data) {
            let unread = bytes.count - start
            guard !chunk.isEmpty, chunk.count <= AgentCLIConversation.maximumBuffer - unread else {
                closed = true
                return
            }
            if start > 0 && (start >= unread || bytes.count + chunk.count > AgentCLIConversation.maximumBuffer) {
                bytes.removeSubrange(0..<start)
                scanned -= start
                start = 0
            }
            bytes.append(chunk)
        }

        mutating func read() -> Read {
            guard let end = bytes[scanned...].firstIndex(of: 10) else {
                scanned = bytes.count
                return closed ? .finished : .waiting
            }
            let line = bytes.subdata(in: start..<end)
            start = end + 1
            scanned = start
            return .message(line)
        }
    }

    init?(_ executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval,
          cancellation: BoundedProcessCancellation? = nil) {
        self.cancellation = cancellation
        deadline = .now() + timeout

        // A broken input pipe must fail the write without signalling the app.
        let descriptor = input.fileHandleForWriting.fileDescriptor
        guard fcntl(descriptor, F_SETNOSIGPIPE, 1) != -1 else { return nil }
        configureServer(executable, arguments: arguments, environment: environment)
        do {
            // The ticket must own the launch itself to close the cancellation race.
            if let cancellation {
                try cancellation.launch(process)
            } else {
                try process.run()
            }
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            return nil
        }
    }

    private func configureServer(_ executable: URL, arguments: [String], environment: [String: String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        // Do not inherit a project or protected working directory.
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [exited] _ in exited.signal() }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            self?.receive(chunk)
        }
    }

    /// Closing its input ends the server; one that lingers is stopped.
    func end() {
        try? input.fileHandleForWriting.close()
        let child = process
        @Sendable func forceStop() {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }

        guard let cancellation else {
            // Leave room for the CLI to save metadata without blocking its caller.
            let queue = DispatchQueue.global(qos: .utility)
            queue.asyncAfter(deadline: .now() + 2) {
                guard child.isRunning else { return }
                child.terminate()
                queue.asyncAfter(deadline: .now() + 1, execute: forceStop)
            }
            return
        }

        // Keep the cancellation slot until shutdown. The exit semaphore belongs
        // to waitForExit, so observing the process here must not consume it.
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            cancellation.release(child)
        }
        func stillRunning(after grace: DispatchTimeInterval) -> Bool {
            let deadline = DispatchTime.now() + grace
            while child.isRunning && DispatchTime.now() < deadline { usleep(10_000) }
            return child.isRunning
        }
        guard stillRunning(after: .milliseconds(300)) else { return }
        child.terminate()
        if stillRunning(after: .milliseconds(500)) { forceStop() }
    }

    /// After `end()`: waits for the server to exit, so what it saves on its
    /// way out is on disk. False when it is still running at the timeout.
    @discardableResult func waitForExit(timeout: TimeInterval) -> Bool {
        exited.wait(timeout: .now() + timeout) == .success
    }

    func send(_ message: [String: Any]) -> Bool {
        // Only cancellable conversations enforce the deadline before writing.
        if let cancellation {
            guard !cancellation.isCancelled, DispatchTime.now() < deadline else { return false }
        }
        // Reject non-JSON objects before Foundation can raise an exception.
        guard JSONSerialization.isValidJSONObject(message) else { return false }
        do {
            var frame = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
            frame.append(UInt8(ascii: "\n"))
            try input.fileHandleForWriting.write(contentsOf: frame)
            return true
        } catch {
            return false
        }
    }

    private func receive(_ chunk: Data) {
        lock.withLock { incoming.accept(chunk) }
        arrived.signal()
    }

    func next() -> [String: Any]? {
        while true {
            if let cancellation, cancellation.isCancelled || DispatchTime.now() >= deadline { return nil }
            switch lock.withLock({ incoming.read() }) {
            case .finished:
                return nil
            case .message(let bytes):
                if let message = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] {
                    return message
                }
            case .waiting:
                let until = cancellation == nil ? deadline : min(deadline, .now() + 0.1)
                if arrived.wait(timeout: until) == .timedOut && cancellation == nil { return nil }
            }
        }
    }
}
