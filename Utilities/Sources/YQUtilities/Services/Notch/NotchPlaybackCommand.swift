// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Parse bounded commands by verb and frame contiguous pipe fragments.
// Modified by YQ Software Solutions on 2026-12-20. Parse playback requests.

import Foundation

/// The adapter's recording revision travels with the user's action. A process
/// alone is not enough: it may start another recording before the pipe is read.
struct NotchPlaybackContext: Equatable {
    let pid: Int32
    let revision: UUID

    init(pid: Int32, revision: UUID) { self.pid = pid; self.revision = revision }

    init?(reply: [String: Any]) {
        guard let pid = NotchPlaybackSource.decodePID(reply["pid"]),
              let rawRevision = reply["playbackRevision"] as? String,
              let revision = UUID(uuidString: rawRevision) else { return nil }
        self.init(pid: pid, revision: revision)
    }
}

/// Immutable context from the queue row the user actually chose. Native caches
/// may change before a queued command runs; they cannot replace this context.
struct NotchQueueSelection: Equatable {
    static let maximumItems = 20
    let requestID: UUID
    let pid: Int32
    let currentIdentifier: String
    let itemIdentifier: String
    let offset: Int

    var isValid: Bool {
        pid > 0 && (1...Self.maximumItems).contains(offset)
            && NotchPlaybackCommand.validIdentifier(currentIdentifier)
            && NotchPlaybackCommand.validIdentifier(itemIdentifier)
            && currentIdentifier != itemIdentifier
    }

    func matches(pid: Int32, currentIdentifier: String, itemIdentifier: String, offset: Int) -> Bool {
        isValid && self.pid == pid && self.currentIdentifier == currentIdentifier
            && self.itemIdentifier == itemIdentifier && self.offset == offset
    }
}

/// A bounded command shared by the UI process and its playback adapter.
enum NotchPlaybackCommand: Equatable {
    case toggle, next, previous
    case seek(Double)
    case queue(UUID), queueStop, queuePlay(NotchQueueSelection)
    case validate(UUID, NotchPlaybackContext)
    case source(NotchPlaybackSource.Selection?)
    static let maximumMessageBytes = 2048

    init?(message: String) {
        guard message.utf8.count <= Self.maximumMessageBytes else { return nil }
        let fields = message.split(separator: " ", omittingEmptySubsequences: false)
        func decoded(_ field: Substring) -> String? {
            Data(base64Encoded: String(field)).flatMap { String(data: $0, encoding: .utf8) }
        }
        guard let verb = fields.first else { return nil }
        switch (verb, fields.count) {
        case ("toggle", 1): self = .toggle
        case ("next", 1): self = .next
        case ("previous", 1): self = .previous
        case ("queue-stop", 1): self = .queueStop
        case ("source-auto", 1): self = .source(nil)
        case ("seek", 2):
            guard let seconds = Double(fields[1]), Self.validPosition(seconds) else { return nil }
            self = .seek(seconds)
        case ("source", 3):
            guard let pid = Int32(fields[1]), let bundle = decoded(fields[2]) else { return nil }
            let player = NotchPlaybackSource.Selection(pid: pid, bundleIdentifier: bundle)
            guard player.isValid else { return nil }
            self = .source(player)
        case ("queue", 2), ("validate", 4), ("queue-play", 6):
            guard let id = UUID(uuidString: String(fields[1])) else { return nil }
            if fields.count == 2 { self = .queue(id); return }
            guard let pid = Int32(fields[2]), pid > 0 else { return nil }
            if fields.count == 4 {
                guard let revision = UUID(uuidString: String(fields[3])) else { return nil }
                self = .validate(id, .init(pid: pid, revision: revision))
                return
            }
            guard let offset = Int(fields[3]), let current = decoded(fields[4]),
                  let item = decoded(fields[5]) else { return nil }
            let row = NotchQueueSelection(requestID: id, pid: pid, currentIdentifier: current,
                                          itemIdentifier: item, offset: offset)
            guard row.isValid else { return nil }
            self = .queuePlay(row)
        default: return nil
        }
    }

    var queueRequest: UUID? {
        switch self {
        case .queue(let id): return id
        case .queuePlay(let selected): return selected.requestID
        default: return nil
        }
    }

    var requiresPlaybackContext: Bool {
        switch self {
        case .toggle, .next, .previous, .seek: return true
        case .queue, .queueStop, .queuePlay, .validate, .source: return false
        }
    }

    var message: String? {
        switch self {
        case .toggle: return "toggle"
        case .next: return "next"
        case .previous: return "previous"
        case .queue(let id): return "queue \(id.uuidString)"
        case .queueStop: return "queue-stop"
        case .source(nil): return "source-auto"
        case .source(let selection?):
            guard selection.isValid else { return nil }
            return "source \(selection.pid) \(Data(selection.bundleIdentifier.utf8).base64EncodedString())"
        case .validate(let id, let context):
            guard context.pid > 0 else { return nil }
            return "validate \(id.uuidString) \(context.pid) \(context.revision.uuidString)"
        case .queuePlay(let selected):
            guard selected.isValid else { return nil }
            return "queue-play \(selected.requestID.uuidString) \(selected.pid) \(selected.offset) \(Data(selected.currentIdentifier.utf8).base64EncodedString()) \(Data(selected.itemIdentifier.utf8).base64EncodedString())"
        case .seek(let position): return Self.validPosition(position) ? "seek \(position)" : nil
        }
    }

    static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 512 && !value.contains("\0")
    }

    private static func validPosition(_ value: Double) -> Bool {
        value.isFinite && (0...604_800).contains(value)
    }
}

/// Queue actions already carry their own immutable selection. Basic controls
/// also need a destination; a bare legacy command is never accepted by the pipe.
struct NotchPlaybackRequest: Equatable {
    let command: NotchPlaybackCommand
    let context: NotchPlaybackContext?

    init(command: NotchPlaybackCommand, context: NotchPlaybackContext? = nil) {
        self.command = command
        self.context = command.requiresPlaybackContext ? context : nil
    }

    init?(message: String) {
        guard message.utf8.count <= NotchPlaybackCommand.maximumMessageBytes else { return nil }
        let payload: String
        let destination: NotchPlaybackContext?
        if message.hasPrefix("play ") {
            let envelope = message.dropFirst(5).split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
            guard envelope.count == 3, let pid = Int32(envelope[0]), pid > 0,
                  let revision = UUID(uuidString: String(envelope[1])) else { return nil }
            destination = NotchPlaybackContext(pid: pid, revision: revision)
            payload = String(envelope[2])
        } else {
            destination = nil
            payload = message
        }
        guard let parsed = NotchPlaybackCommand(message: payload),
              parsed.requiresPlaybackContext == (destination != nil) else { return nil }
        self.init(command: parsed, context: destination)
    }

    var message: String? {
        guard let message = command.message else { return nil }
        guard command.requiresPlaybackContext else { return message }
        guard let context, context.pid > 0 else { return nil }
        return "play \(context.pid) \(context.revision.uuidString) \(message)"
    }
}

/// Pipe delivery can split one line or batch many. An oversized line is discarded
/// through its newline only; subsequent queue-stop and valid commands still run.
struct NotchPlaybackCommandFramer {
    // Nil means the current line exceeded the bound. Consume through LF
    // before accepting new data, even when the delimiter is in a later read.
    private var partial: Data? = Data()

    mutating func append(_ data: Data) -> [NotchPlaybackRequest?] {
        var requests: [NotchPlaybackRequest?] = []
        var tail = data[...]
        while !tail.isEmpty {
            let end = tail.firstIndex(of: 10) ?? tail.endIndex
            if let count = partial?.count {
                if end - tail.startIndex <= NotchPlaybackCommand.maximumMessageBytes - count {
                    partial?.append(tail[..<end])
                } else {
                    partial = nil
                }
            }
            if end == tail.endIndex { break }
            let text = partial.flatMap { String(data: $0, encoding: .utf8) }
            requests.append(text.flatMap(NotchPlaybackRequest.init(message:)))
            partial = Data()
            tail = tail[(end + 1)...]
        }
        return requests
    }
}
