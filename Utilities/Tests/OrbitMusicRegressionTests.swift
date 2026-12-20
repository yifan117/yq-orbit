// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitMusicRegressionTests {
    static func run(_ suite: TestSuite) {
        timing(suite)
        routing(suite)
        commands(suite)
        audio(suite)
    }

    private static func timing(_ suite: TestSuite) {
        let source = "[00:03][00:01]A\n[00:00]B\n[00:03]\n[00:04]\n[offset:1000]"
        let lines = NotchLyricsSupport.parse(source, duration: 3)
        suite.expect(lines == [.init(time: 0, text: "A\nB"), .init(time: 2, text: "A"),
                               .init(time: 3, text: "")], "late offsets merge clamped tags in file order")
        let lyrics = NotchLyrics(lines: lines, plain: "", instrumental: false)
        suite.expect(lyrics.activeIndex(at: 2.5, offset: 0.5) == 1, "highlight includes an exact shifted boundary")
        let huge = String(repeating: "[0:1]", count: 100) + String(repeating: "界", count: 500)
        suite.expect(NotchLyricsSupport.parse(huge, duration: 1).isEmpty, "repeated tags share a UTF-8 expansion budget")

        let json = Data(#"{"pid":42,"itemIdentifier":"here","kMRMediaRemoteNowPlayingInfoDuration":123}"#.utf8)
        guard var playback = NotchPlayback.decode(json) else {
            suite.expect(false, "decode playback with unknown elapsed time")
            return
        }
        suite.expect(!playback.hasPosition && playback.elapsed == 0, "missing position differs from a reported zero")
        playback.canSendCommandsDirectly = true
        let id = UUID()
        var reply: [String: Any] = ["queueRequest": id.uuidString, "pid": 42, "currentIdentifier": "here",
                                    "queueAvailable": true, "queueCanPlay": true]
        let last: [String: Any] = ["id": "last", "title": "B", "offset": 20]
        let first: [String: Any] = ["id": "first", "title": "A", "offset": 1]
        reply["queueItems"] = [last, first]
        let queue = NotchQueueSupport.decode(reply, requestID: id, playback: playback)
        suite.expect(queue?.items.map(\.id) == ["first", "last"] && queue?.canPlay == true,
                     "sparse queue offsets keep the adapter order")
        reply["queueItems"] = [last, first, last]
        suite.expect(NotchQueueSupport.decode(reply, requestID: id, playback: playback) == nil,
                     "a duplicate at the end invalidates the entire queue")
    }

    private static func routing(_ suite: TestSuite) {
        func player(_ pid: Int32, music: Bool, playing: Bool) -> NotchPlaybackSource {
            .init(pid: pid, bundleIdentifier: "test.\(pid)", isMusicApp: music, isPlaying: playing, hasTrack: true)
        }
        let paused = player(2, music: false, playing: false)
        let song = player(4, music: true, playing: false)
        let video = player(3, music: false, playing: true)
        for order in [[song, paused], [paused, song]] {
            suite.expect(NotchPlaybackSource.preferred(in: order, previousPID: 2, systemPID: 4,
                                                       includeOtherPlayers: true) == paused,
                         "a followed paused video stays ahead of paused music")
            suite.expect(NotchPlaybackSource.preferred(in: order + [video], previousPID: 2, systemPID: 4,
                                                       includeOtherPlayers: true) == video,
                         "live video wins over paused players")
        }
        let tabs = ["https://youtu.be/bad", "https://music.youtube.com/watch?v=abcdefghijk"].map {
            NotchBrowserArtworkSupport.SessionTab(title: "(2) Moon • Sky - YouTube Music", url: URL(string: $0)!)
        }
        let covers = NotchBrowserArtworkSupport.artworkURLs(forTrack: "Moon", artist: "Sky", in: tabs)
        suite.expect(covers.first?.path == "/vi/abcdefghijk/maxresdefault.jpg", "skip a matching tab with no video ID")
    }

    private static func commands(_ suite: TestSuite) {
        let selection = NotchPlaybackSource.Selection(pid: 42, bundleIdentifier: "播放器")
        let request = NotchPlaybackRequest(command: .source(selection))
        let line = Data(((request.message ?? "") + "\n").utf8)
        for boundary in 0...line.count {
            var framer = NotchPlaybackCommandFramer()
            var read = framer.append(Data(repeating: 65, count: NotchPlaybackCommand.maximumMessageBytes))
            read += framer.append(Data("x\n".utf8) + line.prefix(boundary))
            read += framer.append(line.dropFirst(boundary))
            suite.expect(read == [nil, request], "oversize recovery at byte \(boundary)")
        }

        var pending: [() -> Void] = []
        let writer = NotchMusicCommandWriter { pending.append($0) }
        let id = UUID()
        writer.start()
        writer.setQueueRequest(id)
        var delivered = 0
        writer.submit(.queue(id), write: { _ in delivered += 1 }, failed: { delivered += 1 })
        writer.stop()
        writer.start()
        writer.setQueueRequest(id)
        pending.forEach { $0() }
        suite.expect(delivered == 0, "a reused queue ID cannot revive writes from a previous pipe")

        let dictionary = """
        <dictionary><suite>
        <command name="play" code="TESTplay"><parameter optional="yes"/></command>
        <class-extension extends="application">
        <property name="shuffle enabled" code="shuf" type="boolean"/>
        <property name="shuffling" code="shuf" type="boolean"/>
        </class-extension></suite></dictionary>
        """
        let caps = NotchMusicAutomationCapabilities.parse(Data(dictionary.utf8))
        suite.expect(caps?.playCommand != nil && caps?.shuffle == nil, "ambiguous shuffle aliases leave playback intact")
    }

    private static func audio(_ suite: TestSuite) {
        let length = BoostLookaheadLimiter.lookaheadFrames
        let limiter = BoostLookaheadLimiter(channels: 2)
        var stereo = [Float](repeating: 1.5, count: length * 2)
        stereo.withUnsafeMutableBufferPointer {
            _ = limiter.process($0.baseAddress!, frames: length, channels: 2, release: 0.99)
        }
        var mono = [Float](repeating: 0.25, count: length + 1)
        mono.withUnsafeMutableBufferPointer {
            _ = limiter.process($0.baseAddress!, frames: length + 1, channels: 1, release: 0.99)
        }
        suite.expect(mono.prefix(length).allSatisfy { $0 == 0 } && mono.last == 0.25,
                     "a channel change discards both pending samples and gain reduction")
        let bands = NotchAudioLevelSupport.bandRanges(sampleRate: 48_000, size: 4)
        suite.expect(bands == Array(repeating: 1..<2, count: 7), "collapsed bands avoid DC")
        var gate = PreciseVolumeRollerGate()
        let accepted = [0.0, 0.05, 0.06, 0.07].map { gate.accepts($0 == 0 ? .up : .down, at: $0) }
        suite.expect(accepted == [true, false, false, true], "confirmations count from the accepted tick")
        suite.expect(!MusicLaunchSupport.shouldBlockLaunch(now: 4, lastTriggerAt: 2, secondsSinceUserGesture: 2),
                     "a simultaneous user gesture prevents blocking at the arm deadline")
    }
}
