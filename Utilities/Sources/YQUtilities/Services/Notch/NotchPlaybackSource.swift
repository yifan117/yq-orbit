// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Rank eligible players in a single pass.

import Foundation

struct NotchPlaybackSource: Equatable {
    struct Selection: Equatable {
        let pid: Int32
        let bundleIdentifier: String

        var isValid: Bool { pid > 0 && NotchPlaybackCommand.validIdentifier(bundleIdentifier) }
    }

    let pid: Int32
    let bundleIdentifier: String
    let isMusicApp: Bool
    let isPlaying: Bool
    let hasTrack: Bool
    var displayName: String? = nil

    var selection: Selection { Selection(pid: pid, bundleIdentifier: bundleIdentifier) }

    static func isMusicApplication(bundleIdentifier: String?, parentBundleIdentifier: String?, category: String?) -> Bool {
        let knownMusicApps: Set<String> = ["com.apple.Music", "com.apple.iTunes", "com.spotify.client"]
        return category == "public.app-category.music"
            || [bundleIdentifier, parentBundleIdentifier].compactMap { $0 }.contains(where: knownMusicApps.contains)
    }

    var reply: [String: Any] {
        var value: [String: Any] = ["pid": pid, "bundleIdentifier": bundleIdentifier, "isMusicApp": isMusicApp,
                                   "isPlaying": isPlaying, "hasTrack": hasTrack]
        value["displayName"] = displayName
        return value
    }

    /// A process identifier from the adapter: a positive whole number, never a Boolean.
    static func decodePID(_ value: Any?) -> Int32? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let pid = Int32(exactly: number.doubleValue), pid > 0 else { return nil }
        return pid
    }

    /// Only the chosen source is listed without a track: it stays chosen for
    /// a moment while it waits for its next one.
    static func decode(_ value: Any?, selectedPID: Int32? = nil) -> [Self] {
        guard let entries = value as? [[String: Any]], entries.count <= 16 else { return [] }
        var seen = Set<Int32>()
        let valid = entries.compactMap { entry -> Self? in
            guard let pid = decodePID(entry["pid"]), !seen.contains(pid),
                  let bundle = entry["bundleIdentifier"] as? String,
                  Selection(pid: pid, bundleIdentifier: bundle).isValid,
                  let track = entry["hasTrack"] as? Bool, track || pid == selectedPID,
                  let music = entry["isMusicApp"] as? Bool,
                  let playing = entry["isPlaying"] as? Bool else { return nil }
            seen.insert(pid)
            var source = Self(pid: pid, bundleIdentifier: bundle, isMusicApp: music, isPlaying: playing, hasTrack: track)
            if let name = (entry["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               (1...256).contains(name.utf8.count) {
                source.displayName = name
            }
            return source
        }
        return valid.sorted { $0.pid < $1.pid }
    }

    /// Automatic playback follows music apps and, unless the user turns them
    /// off, other players too. A manual source choice always takes precedence.
    /// Paused music keeps its resume control when nothing eligible is playing,
    /// except that a followed player that is not a music app keeps its place
    /// while paused.
    static func preferred(in sources: [Self], previousPID: Int32?, systemPID: Int32?, selection: Selection? = nil,
                          includeOtherPlayers: Bool = false) -> Self? {
        var best: Self?
        var rank: (Int, Int, Int32)?
        for player in sources where player.pid > 0 && player.hasTrack {
            if player.selection == selection { return player }
            guard player.isMusicApp || includeOtherPlayers else { continue }
            let followed = player.pid == previousPID
            let system = player.pid == systemPID
            let tier: Int
            switch (player.isPlaying, player.isMusicApp) {
            case (true, true): tier = 0
            case (true, false): tier = 1
            case (false, false) where followed: tier = 2
            case (false, true): tier = 3
            case (false, false) where system: tier = 4
            default: continue
            }
            let score = (tier, followed ? 0 : (system ? 1 : 2), player.pid)
            if let rank, rank <= score { continue }
            best = player
            rank = score
        }
        return best
    }
}
