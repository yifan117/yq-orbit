// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitLyricsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Lyrics = NotchLyricsSupport
        func track(_ title: String = "Signal", artist: String = "Lead", album: String = "",
                   duration: Double = 180) -> NotchMusicIdentity {
            let snapshot = RadialNowPlayingSnapshot(title: title, artist: artist, album: album,
                artworkData: nil, appBundleIdentifier: nil, appPID: nil)
            return NotchMusicIdentity(NotchPlayback(track: snapshot, isPlaying: true, elapsed: 0,
                duration: duration, rate: 1, sampledAt: .distantPast, canSeek: false))
        }

        func fields(_ url: URL?, path: String) -> [URLQueryItem]? {
            guard let url, url.scheme == "https", url.host == "lrclib.net", url.path == path,
                  url.fragment == nil else { return nil }
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        }

        let mix = track("A&B #1 (Live) [feat. Guest]", artist: "Lead / Guest", album: " Set - EP ")
        suite.expect(fields(Lyrics.lookupURL(for: mix), path: "/api/get") == [
            URLQueryItem(name: "track_name", value: mix.title),
            URLQueryItem(name: "artist_name", value: mix.artist),
            URLQueryItem(name: "album_name", value: "Set"),
            URLQueryItem(name: "duration", value: "180.0")
        ], "exact lookup retains credits and recording qualifiers while normalising the release")
        let discovery = Lyrics.discoveryURLs(for: mix)
        suite.expect(discovery.count == 1 && fields(discovery.first, path: "/api/search") == [
            URLQueryItem(name: "track_name", value: "A&B #1"),
            URLQueryItem(name: "artist_name", value: "Lead")
        ], "only discovery broadens the title and isolates the lead artist")

        let plain = track(artist: "Lead feat. Guest", album: "  \n")
        suite.expect(fields(Lyrics.lookupURL(for: plain), path: "/api/get")?.map(\.name)
                     == ["track_name", "artist_name", "duration"], "blank releases stay out of exact lookups")
        suite.expect(fields(Lyrics.discoveryURLs(for: plain).first, path: "/api/search")
                     == [URLQueryItem(name: "q", value: "Lead")], "unchanged titles use a lead-only query")
        let punctuation = track(artist: "!!!")
        suite.expect(Lyrics.lookupURL(for: punctuation) != nil && Lyrics.discoveryURLs(for: punctuation).isEmpty,
                     "punctuation-only credits cannot start a broad search")

        let limit = String(repeating: "é", count: 512)
        for valid in [track(limit, duration: 1), track(album: limit + " - Single", duration: 3600)] {
            suite.expect(Lyrics.lookupURL(for: valid) != nil && Lyrics.discoveryURLs(for: valid).count == 1,
                         "duration and UTF-8 limits include their endpoints after release normalisation")
        }
        let invalid = [track(" \n"), track(artist: " "), track(limit + " (Live)"),
                       track(artist: "Lead / " + limit), track(album: limit + "x - EP"),
                       track(duration: 0), track(duration: 3601), track(duration: .nan), track(duration: .infinity)]
        for (index, value) in invalid.enumerated() {
            suite.expect(Lyrics.lookupURL(for: value) == nil && Lyrics.discoveryURLs(for: value).isEmpty,
                         "shortening or omitting metadata cannot bypass lookup limits in case \(index)")
        }
    }
}
