// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitLiveRegressionTests {
    static func run(_ suite: TestSuite) {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        var change = NotchWatchTracker(condition: .changes)
        for (second, sample) in [(0, "A"), (1, "B"), (3, "A"), (4, "B"), (6, "C"), (7, "D")] {
            let result = change.observe(signature: sample, reading: sample, at: start.addingTimeInterval(Double(second)))
            suite.expect(result == (second == 7 ? .changed : nil),
                         "Returning to baseline resets confirmation, further changes share its deadline at \(second)")
        }
        var settle = NotchWatchTracker(condition: .settles)
        _ = settle.observe(signature: "A", reading: "", at: start)
        _ = settle.observe(signature: "B", reading: "", at: start.addingTimeInterval(2))
        suite.expect(settle.observe(signature: nil, reading: "", at: start.addingTimeInterval(32)) == .settled,
                     "A missing sample preserves the time of the last observed change")

        let snapshot = RadialNowPlayingSnapshot(title: "Song", artist: "Élan", album: "Night - EP",
                                                artworkData: nil, appBundleIdentifier: "test.local", appPID: 42)
        let track = NotchMusicIdentity(NotchPlayback(track: snapshot, isPlaying: true, elapsed: 0, duration: 120,
                                                    rate: 1, sampledAt: start, canSeek: false))
        let id = "00000000-0000-0000-0000-000000000010"
        let data = Data("""
        {"count":6,"artists":[{"name":"Elan","id":"\(id)","aliases":[
        {"name":"Zulu","locale":"en","primary":true},{"name":"Alpha","locale":"en","primary":true},
        {"name":"Álpha","locale":"en","primary":true}]}]}
        """.utf8)
        suite.expect(NotchLyricsSupport.artistIdentities(data, for: track).isEmpty,
                     "A truncated artist result needs explicit permission")
        let matches = NotchLyricsSupport.artistIdentities(data, for: track, allowTruncated: true)
        suite.expect(matches.first?.queryNames == ["Alpha", "Zulu"],
                     "English primary names sort before the query limit and ignore duplicate accents")
        let recordings = Data("""
        {"count":1,"recordings":[{"title":"Song","length":122000,
        "artist-credit":[{"artist":{"id":"\(id)"},"name":"Encore"}]}]}
        """.utf8)
        let verified = NotchLyricsSupport.recordingArtistIdentity(recordings, for: track, candidates: matches)
        suite.expect(verified?.names.last == "Encore" && verified?.queryNames == ["Alpha", "Zulu"],
                     "A credit at the two-second tolerance joins the names without replacing earlier queries")
        let path = NotchMascotTrack(width: 200, height: 34, size: 16, rest: 28, hidden: 50...150, baseline: 18)
        let visit = NotchMascotMotion.cameo(on: path, hold: 2)
        let exit = NotchMascotMotion.linger(on: path, hold: 2)
        suite.expect(visit.x.first == 59 && visit.x.last == 59 && exit.x.last == 59,
                     "A camera visit leaves via the same hidden point as a lingering reaction")
    }
}
