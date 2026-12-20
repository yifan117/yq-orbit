// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Darwin
import Foundation

private final class BoundedProcessOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()

    init(limit: Int) {
        self.limit = max(0, limit)
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        let available = max(0, limit - data.count)
        if available > 0 { data.append(chunk.prefix(available)) }
    }

    func value() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// Cancellation owns one process launch; the lock closes the gap between
/// cancelling a queued request and that request launching its child.
final class BoundedProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private enum State {
        case ready, active(Process), cancelled
    }
    private var state = State.ready

    var isCancelled: Bool {
        lock.withLock {
            if case .cancelled = state { return true }
            return false
        }
    }

    func cancel() {
        let child: Process? = lock.withLock {
            defer { state = .cancelled }
            guard case let .active(process) = state else { return nil }
            return process
        }
        guard let child, child.isRunning else { return }
        child.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    func launch(_ child: Process) throws {
        try lock.withLock {
            guard case .ready = state else { throw CancellationError() }
            try child.run()
            state = .active(child)
        }
    }

    func release(_ child: Process) {
        lock.withLock {
            if case let .active(current) = state, current === child { state = .ready }
        }
    }
}

/// What the bounded wait needs from a child, however it was started.
private struct BoundedChild {
    let pid: pid_t
    let terminate: () -> Void
    let status: () -> Int32

    // Only a normal exit may read status. Once the first wait expires
    // even a cooperative exit during the grace period counts as a timeout.
    func wait(on exit: DispatchSemaphore, seconds: TimeInterval) -> Bool {
        if exit.wait(timeout: .now() + max(0, seconds)) == .success { return true }
        terminate()
        if exit.wait(timeout: .now() + 0.5) == .timedOut {
            kill(pid, SIGKILL)
            _ = exit.wait(timeout: .now() + 0.5)
        }
        return false
    }
}

/// The raw wait status, written before the exit is signalled and read only
/// after that signal has been received.
private final class BoundedExitStatus: @unchecked Sendable {
    var raw: Int32 = 0
}

enum BoundedProcessRunner {
    struct Result {
        let status: Int32
        let output: Data
        let timedOut: Bool
    }

    static func run(_ path: String,
                    _ arguments: [String],
                    timeout: TimeInterval,
                    maxOutputBytes: Int,
                    environment: [String: String]? = nil,
                    cancellation: BoundedProcessCancellation? = nil) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        defer { cancellation?.release(process) }
        return collect(from: pipe, timeout: timeout, maxOutputBytes: maxOutputBytes) { finished in
            // The child is watched through its termination handler. A blocking
            // `waitUntilExit()` has to be parked on a thread of its own, and the
            // timeout below makes `run` walk away from it while it still holds one
            // worker of the shared 64-thread pool. Those abandoned waits pile up
            // faster than they drain, and a full pool starves every later user of
            // it, the main thread's window walk included (issue #971). It also
            // starves this runner, which then reports timeouts for commands that
            // exited at once and abandons another wait doing it. A termination
            // handler occupies no thread, so none of that accumulates.
            process.terminationHandler = { _ in finished.signal() }
            if let cancellation { try cancellation.launch(process) }
            else { try process.run() }
            return BoundedChild(pid: process.processIdentifier,
                                terminate: { process.terminate() },
                                status: { process.terminationStatus })
        }
    }

    /// Runs the child as the leader of a session of its own, with no
    /// controlling terminal and stdin from /dev/null, which is what it has when
    /// the app is launched from Finder. `Process` leaves a child the terminal
    /// the app was started from but puts it in a process group of its own, so
    /// an interactive shell that tries to take that terminal over is stopped
    /// and only ends at the timeout. This path takes no cancellation.
    static func runInNewSession(_ path: String,
                                _ arguments: [String],
                                timeout: TimeInterval,
                                maxOutputBytes: Int,
                                environment: [String: String]? = nil) -> Result {
        let pipe = Pipe()
        return collect(from: pipe, timeout: timeout, maxOutputBytes: maxOutputBytes) { finished in
            // Only the child keeps the write end, so its exit reaches the reader as EOF.
            defer { try? pipe.fileHandleForWriting.close() }
            let pid = try spawnInNewSession(path, arguments, environment: environment,
                                            output: pipe.fileHandleForWriting.fileDescriptor)
            // Watched by a process source for the reason `run` gives, on a
            // serial queue so a starved global pool cannot hold back the reap.
            let exitStatus = BoundedExitStatus()
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit,
                                                          queue: exitQueue)
            source.setEventHandler {
                var raw: Int32 = 0
                while waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
                exitStatus.raw = raw
                source.cancel()
                finished.signal()
            }
            source.resume()
            return BoundedChild(pid: pid,
                                terminate: { kill(pid, SIGTERM) },
                                status: {
                                    // What `Process.terminationStatus` reports: the
                                    // exit code, or the signal that ended the child.
                                    let signal = exitStatus.raw & 0x7f
                                    return signal == 0 ? (exitStatus.raw >> 8) & 0xff : signal
                                })
        }
    }

    private static let exitQueue = DispatchQueue(label: "BoundedProcessRunner.exit")

    private static func collect(from pipe: Pipe,
                                timeout: TimeInterval,
                                maxOutputBytes: Int,
                                launch: (DispatchSemaphore) throws -> BoundedChild) -> Result {
        let output = BoundedProcessOutput(limit: maxOutputBytes)
        let drained = DispatchSemaphore(value: 0)
        let reader = pipe.fileHandleForReading
        func stopReading() {
            reader.readabilityHandler = nil
            try? reader.close()
        }
        reader.readabilityHandler = { handle in
            let chunk = handle.availableData
            // Continue to consume the pipe even when the prefix is full.
            if chunk.isEmpty { drained.signal() }
            else { output.append(chunk) }
        }

        let finished = DispatchSemaphore(value: 0)
        guard let child = try? launch(finished) else {
            stopReading()
            return Result(status: -1, output: Data(), timedOut: false)
        }
        let exited = child.wait(on: finished, seconds: timeout)
        // A descendant may still hold the write end. Limit the tail wait.
        _ = drained.wait(timeout: .now() + 0.2)
        stopReading()
        return Result(status: exited ? child.status() : -1,
                      output: output.value(), timedOut: !exited)
    }

    /// No descriptor of the app reaches the child besides the three set here,
    /// and signal handling starts from the defaults, as it does under `Process`.
    private static func spawnInNewSession(_ path: String,
                                          _ arguments: [String],
                                          environment: [String: String]?,
                                          output: Int32) throws -> pid_t {
        // The spawn family returns errors directly. Never start a child with
        // a partially configured descriptor table or signal disposition.
        func check(_ result: Int32) throws {
            if result != 0 { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EINVAL) }
        }

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        let session = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
        let signals = POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        try check(posix_spawnattr_setflags(&attributes, Int16(session | signals)))

        var mask = sigset_t()
        sigemptyset(&mask)
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        sigfillset(&mask)
        for signal in [SIGKILL, SIGSTOP] { sigdelset(&mask, signal) }
        try check(posix_spawnattr_setsigdefault(&attributes, &mask))

        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        for stream in [STDOUT_FILENO, STDERR_FILENO] {
            try check(posix_spawn_file_actions_adddup2(&actions, output, stream))
        }

        let variables = environment ?? ProcessInfo.processInfo.environment
        return try withSpawnStrings([path] + arguments) { argv in
            try withSpawnStrings(variables.map { "\($0.key)=\($0.value)" }) { envp in
                var pid: pid_t = 0
                try check(posix_spawn(&pid, path, &actions, &attributes, argv, envp))
                return pid
            }
        }
    }

    private static func withSpawnStrings(_ strings: [String],
                                         perform: ([UnsafeMutablePointer<CChar>?]) throws -> pid_t) throws -> pid_t {
        var vector: [UnsafeMutablePointer<CChar>?] = []
        defer { vector.forEach { free($0) } }
        for string in strings {
            guard let copy = strdup(string) else { throw POSIXError(.ENOMEM) }
            vector.append(copy)
        }
        vector.append(nil)
        return try perform(vector)
    }
}
