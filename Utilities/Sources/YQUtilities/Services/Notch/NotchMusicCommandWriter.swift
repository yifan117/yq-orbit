// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Model the open pipe and queue as a single locked session.

import Foundation

/// A main-thread close invalidates unsent work synchronously. The serial writer
/// checks this locked lifetime at the moment a write starts, not just when the
/// UI enqueues it. A write already in progress cannot be recalled from a pipe.
final class NotchMusicCommandWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let schedule: (@escaping () -> Void) -> Void
    private struct Session {
        let id = UUID()
        var queue: UUID?
    }
    private var session: Session?

    init(schedule: @escaping (@escaping () -> Void) -> Void) { self.schedule = schedule }

    func start() { lock.withLock { session = Session() } }
    func stop() { lock.withLock { session = nil } }
    func setQueueRequest(_ id: UUID?) { lock.withLock { session?.queue = id } }

    private func ticket(for queue: UUID?) -> UUID? {
        lock.withLock {
            guard let session, queue == nil || queue == session.queue else { return nil }
            return session.id
        }
    }

    @discardableResult
    func submit(_ command: NotchPlaybackCommand, context: NotchPlaybackContext? = nil, write: @escaping (Data) throws -> Void,
                failed: @escaping () -> Void) -> Bool {
        guard let message = NotchPlaybackRequest(command: command, context: context).message else { return false }
        let queue = command.queueRequest
        guard let ticket = ticket(for: queue) else { return false }
        let bytes = Data((message + "\n").utf8)
        schedule { [weak self] in
            guard let self, self.ticket(for: queue) == ticket else { return }
            do { try write(bytes) }
            catch {
                if self.ticket(for: queue) == ticket { failed() }
            }
        }
        return true
    }
}
