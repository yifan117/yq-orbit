// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Validate queue anchors once and place rows into bounded offset slots.
// Modified by YQ Software Solutions on 2026-12-20. Reconcile reusable covers with queue entries.

import Foundation

struct NotchQueueItem: Equatable, Identifiable {
    let id: String
    let offset: Int
    let title: String
    let artist: String
    let duration: Double
    var artwork: Data? = nil
}

struct NotchQueueSnapshot: Equatable {
    let requestID: UUID
    let currentIdentifier: String
    let pid: Int32
    let items: [NotchQueueItem]
    let canPlay: Bool
    var currentArtwork: Data? = nil
}

enum NotchQueueSupport {
    static let maximumItems = NotchQueueSelection.maximumItems
    static let maximumArtworkBytes = 64 * 1_024

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.notchQueue.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchQueueEnabled)
            && NotchSupport.modules(in: defaults).contains(.music)
    }

    private struct Anchor {
        let current: String
        let pid: Int32

        init?(_ reply: [String: Any], request: UUID, playback: NotchPlayback) {
            guard reply["queueRequest"] as? String == request.uuidString,
                  let id = reply["currentIdentifier"] as? String, NotchPlaybackCommand.validIdentifier(id),
                  let process = NotchPlaybackSource.decodePID(reply["pid"]), process == playback.track.appPID
            else { return nil }
            current = id
            pid = process
        }
    }

    static func decode(_ object: [String: Any], requestID: UUID, playback: NotchPlayback) -> NotchQueueSnapshot? {
        guard let anchor = Anchor(object, request: requestID, playback: playback),
              anchor.current == playback.itemIdentifier, object["queueAvailable"] as? Bool == true,
              let rows = object["queueItems"] as? [[String: Any]], rows.count <= maximumItems else { return nil }

        var slots = [NotchQueueItem?](repeating: nil, count: maximumItems)
        var seen = Set([anchor.current])
        for row in rows {
            guard let offset = row["offset"] as? Int, (1...maximumItems).contains(offset),
                  slots[offset - 1] == nil, let id = row["id"] as? String,
                  NotchPlaybackCommand.validIdentifier(id), seen.insert(id).inserted,
                  let title = row["title"] as? String, (1...4096).contains(title.utf8.count) else { return nil }
            let seconds = row["duration"] as? Double ?? 0
            guard seconds.isFinite, (0...604_800).contains(seconds) else { return nil }
            let artist = row["artist"] as? String ?? ""
            slots[offset - 1] = .init(id: id, offset: offset, title: title, artist: String(artist.prefix(1024)),
                                      duration: seconds, artwork: artwork(row["artworkBase64"]))
        }
        return .init(requestID: requestID, currentIdentifier: anchor.current, pid: anchor.pid,
                     items: slots.compactMap { $0 },
                     canPlay: playback.canSendCommandsDirectly && object["queueCanPlay"] as? Bool == true,
                     currentArtwork: artwork(object["currentArtworkBase64"]))
    }

    static func awaitsSongQueue(_ object: [String: Any], requestID: UUID, playback: NotchPlayback) -> Bool {
        guard let anchor = Anchor(object, request: requestID, playback: playback),
              let playing = playback.itemIdentifier else { return false }
        return anchor.current != playing
    }

    private static func artwork(_ value: Any?) -> Data? {
        guard let text = value as? String, text.utf8.count <= maximumArtworkBytes / 3 * 4 + 4,
              let data = Data(base64Encoded: text), !data.isEmpty, data.count <= maximumArtworkBytes else { return nil }
        return data
    }
}

struct NotchQueueCovers<Image> {
    private struct Key: Hashable {
        let pid: Int32
        let item: String
    }
    private var entries: [Key: (data: Data, image: Image)] = [:]
    private(set) var images: [String: Image] = [:]

    mutating func update(_ queue: NotchQueueSnapshot?, decode: (Data) -> Image?) {
        guard let queue else { images = [:]; return }
        var retained: [Key: (data: Data, image: Image)] = [:]
        func retain(_ id: String, _ bytes: Data?) {
            let key = Key(pid: queue.pid, item: id)
            let previous = entries[key]
            if let bytes, previous?.data != bytes, let decoded = decode(bytes) {
                retained[key] = (bytes, decoded)
            } else if let previous {
                retained[key] = previous
            }
        }
        retain(queue.currentIdentifier, queue.currentArtwork)
        for row in queue.items { retain(row.id, row.artwork) }
        entries = retained
        images = queue.items.reduce(into: [:]) { visible, row in
            visible[row.id] = retained[Key(pid: queue.pid, item: row.id)]?.image
        }
    }
}
