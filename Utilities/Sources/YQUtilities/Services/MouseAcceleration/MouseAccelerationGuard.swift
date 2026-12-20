// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Make cleanup escalation and the forced-exit failure path explicit.

import Darwin
import Foundation

/// Restores the HID values if the app disappears before normal termination.
/// The child waits for EOF on a pipe owned by the app, which the kernel closes
/// after both ordinary exit and SIGKILL.
enum MouseAccelerationGuard {
    static let cleanupArgument = "--mouse-acceleration-cleanup"
    private static let cleanupTimeout: TimeInterval = 5

    final class Handle {
        private let process: Process
        private let input: FileHandle
        private let finished: DispatchSemaphore

        fileprivate init?() {
            guard let executable = Bundle.main.executableURL else { return nil }
            let pipe = Pipe()
            let completion = DispatchSemaphore(value: 0)
            process = Self.cleanupProcess(executable: executable, waitingOn: pipe)
            input = pipe.fileHandleForWriting
            finished = completion
            // Capture only the signal. The process must not retain the handle
            // that owns the writer keeping it asleep.
            process.terminationHandler = { _ in completion.signal() }
            do {
                try process.run()
            } catch {
                try? input.close()
                return nil
            }
        }

        private static func cleanupProcess(executable: URL, waitingOn pipe: Pipe) -> Process {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            // Keep the executable path out of the script, even for names
            // containing shell metacharacters.
            child.arguments = ["-c", #"IFS= read -r _; exec "$1" "$2""#, "sh", executable.path, cleanupArgument]
            child.standardInput = pipe
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            return child
        }

        func stop() -> Bool {
            try? input.close()
            // Only a voluntary exit or a graceful termination can
            // confirm successful cleanup. Killing the helper cannot.
            if exited(within: MouseAccelerationGuard.cleanupTimeout + 1) {
                return process.terminationStatus == EXIT_SUCCESS
            }
            process.terminate()
            if exited(within: 0.5) {
                return process.terminationStatus == EXIT_SUCCESS
            }
            kill(process.processIdentifier, SIGKILL)
            _ = exited(within: 0.5)
            return false
        }

        private func exited(within seconds: TimeInterval) -> Bool {
            finished.wait(timeout: .now() + seconds) == .success
        }
    }

    static func start() -> Handle? {
        Handle()
    }

    static func runIfRequestedAndExit() {
        guard CommandLine.arguments.contains(cleanupArgument) else { return }
        exit(MouseAccelerationRecovery.restorePending() ? EXIT_SUCCESS : EXIT_FAILURE)
    }
}
