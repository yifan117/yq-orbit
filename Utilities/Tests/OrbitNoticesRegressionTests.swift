// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitNoticesRegressionTests {
    static func run(_ suite: TestSuite) {
        let item = CGRect(x: -20, y: -20, width: 20, height: 20)
        let island = CGRect(x: -40, y: -20, width: 30, height: 20)
        func yields(_ x: CGFloat, _ y: CGFloat, active: Bool = false, pressed: Bool = false,
                    items: [CGRect] = [item]) -> Bool {
            NotchMenuBarLayout.yieldsToStatusItem(pointer: CGPoint(x: x, y: y), footprint: island,
                covering: items, yielding: active, pressed: pressed, screenTop: 0)
        }
        suite.expect(yields(-20, 0) && !yields(-10, 0) && !yields(-20, 0.1),
                     "the top row honours the half-open overlap even on a negative display")
        suite.expect(yields(-26, 0, active: true) && !yields(-26.1, 0, active: true),
                     "a yielded item retains exactly six points of reach on the left")
        suite.expect(yields(.nan, .infinity, active: true, pressed: true)
                     && !yields(.nan, .infinity, active: true, pressed: true, items: [])
                     && !yields(.nan, 0, active: true),
                     "a held press survives an unavailable pointer only while an item remains")

        func queries(_ title: String, _ artist: String, seconds: Double) -> [[String]] {
            let track = RadialNowPlayingSnapshot(title: title, artist: artist, album: nil, artworkData: nil,
                                                 appBundleIdentifier: nil, appPID: nil)
            let song = NotchPlayback(track: track, isPlaying: true, elapsed: 0, duration: seconds, rate: 1,
                                     sampledAt: Date(timeIntervalSince1970: 0), canSeek: false)
            return NotchLyricsSupport.searchURLs(for: NotchMusicIdentity(song)).map { url in
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                suite.expect(url.scheme == "https" && url.host == "lrclib.net" && url.path == "/api/search"
                             && items.map(\.name) == ["track_name", "artist_name"], "search metadata stays in two fields")
                return items.compactMap(\.value)
            }
        }
        suite.expect(queries("Été & Sun (Live)", "Ёж feat. B", seconds: 3600) == [
            ["Été & Sun (Live)", "Ёж feat. B"], ["Été & Sun (Live)", "Ёж"], ["ete sun live", "еж"]
        ], "the exact credits precede the lead and folded versions, retaining the live qualifier")
        suite.expect(queries("Song", "Artist", seconds: 1) == [["Song", "Artist"]]
                     && queries("Song", "Artist", seconds: 3601).isEmpty,
                     "case-only variants collapse and an overlong recording never starts a search")
    }
}
