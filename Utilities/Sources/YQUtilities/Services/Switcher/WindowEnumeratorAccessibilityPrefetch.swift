// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import ApplicationServices
import Foundation

/// One app's Accessibility window query, asked while the enumeration's
/// preparation is still going on.
///
/// The application level `kAXWindows` read is the one call in an
/// Accessibility batch that can take a whole messaging timeout: an app that
/// does not answer holds the whole batch for that timeout. The switcher paid
/// for it after every other preparation step, so the timeout landed on the
/// time the user waited after letting go of the shortcut. Asking the source
/// app after WindowServer has fixed its candidate IDs lets that wait run beside
/// metadata collection and preparation. The batch consumes this same answer
/// instead of asking the app a second time.
///
/// Window IDs are captured before Accessibility; full metadata and the per
/// window classification still meet in the batch. Per-window reads retain the
/// original normal-level, screen-frame and bundle-identity inputs.
///
/// The read runs at most once, whatever the number of callers that wait for
/// it. A read that was given up before it started never runs, so a caller
/// that asks the app itself afterwards never asks an app that is still being
/// asked. A read that is already in flight is not interrupted: an
/// Accessibility call cannot be taken back, and the answer it produces is
/// reported as it came.
final class WindowEnumeratorAccessibilityPrefetch<Element> {
    /// The application level answer: the window list the app reported and the
    /// error the read came with.
    struct Query {
        let windows: [Element]?
        let error: AXError
    }

    /// The app this read is about.
    let pid: pid_t

    private let lock = NSCondition()
    private enum State {
        case available
        case reading
        case completed(Query)
        case relinquished
    }

    // A queued operation and a synchronous consumer compete for the same
    // available read. The winner alone may initiate an AX request.
    private var state = State.available
    private var readOperation: BlockOperation?
    private let read: () -> Query

    init(pid: pid_t, read: @escaping () -> Query) {
        self.pid = pid
        self.read = read
    }

    /// Asks the app on `queue`. The read runs at most once.
    func start(on queue: OperationQueue, beforeRead: @escaping () -> Bool = { true }) {
        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task] in
            guard let self, task?.isCancelled == false, self.claim() else { return }
            let result = beforeRead() ? self.read() : Query(windows: nil, error: .cannotComplete)
            self.lock.lock()
            self.state = .completed(result)
            self.lock.broadcast()
            self.lock.unlock()
        }
        lock.lock()
        guard case .available = state, readOperation == nil else {
            lock.unlock()
            return
        }
        readOperation = task
        lock.unlock()
        queue.addOperation(task)
    }

    private func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard case .available = state else { return false }
        state = .reading
        return true
    }

    func answer() -> Query? {
        consume(waitForReader: true)
    }

    func abandon() {
        _ = consume(waitForReader: false)
    }

    private func consume(waitForReader: Bool) -> Query? {
        lock.lock()
        var cancelled: BlockOperation?
        defer {
            lock.unlock()
            // Operation observers may re-enter the prefetch.
            cancelled?.cancel()
        }
        while true {
            switch state {
            case .available:
                state = .relinquished
                cancelled = readOperation
                return nil
            case .reading:
                guard waitForReader else { return nil }
                lock.wait()
            case .completed(let result):
                return result
            case .relinquished:
                return nil
            }
        }
    }

    /// The read's handle, so the walk that owns this read can cancel it with
    /// the rest of its Accessibility work. A read that is already in flight
    /// cannot be taken back; cancelling the handle keeps a read that is still
    /// queued from asking an app nobody waits for.
    var operation: BlockOperation? {
        lock.lock()
        defer { lock.unlock() }
        return readOperation
    }
}

extension WindowEnumeratorAccessibilityPrefetch where Element == AXUIElement {
    /// Asks the app for its Accessibility window list.
    ///
    /// The read runs on the shared Accessibility queue, so it takes one of the
    /// same bounded workers a batch takes, and it is bounded by the same
    /// messaging timeout.
    static func start(for pid: pid_t,
                       timeout: Float,
                       queue: OperationQueue,
                       isCancelled: @escaping () -> Bool,
                       beforeRead: @escaping () -> Bool = { true }) -> WindowEnumeratorAccessibilityPrefetch<AXUIElement> {
        let prefetch = WindowEnumeratorAccessibilityPrefetch<AXUIElement>(pid: pid) {
            guard !isCancelled() else {
                return WindowEnumeratorAccessibilityPrefetch<AXUIElement>.Query(
                    windows: nil, error: .cannotComplete)
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, timeout)
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
            let windows = error == .success ? value as? [AXUIElement] : nil
            return WindowEnumeratorAccessibilityPrefetch<AXUIElement>.Query(windows: windows,
                                                                             error: error)
        }
        prefetch.start(on: queue, beforeRead: beforeRead)
        return prefetch
    }
}
