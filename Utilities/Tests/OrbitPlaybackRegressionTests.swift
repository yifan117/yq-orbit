// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitPlaybackRegressionTests {
    static func run(_ suite: TestSuite) {
        durationChanges(suite)
        consent(suite)
        interruptedMove(suite)
    }

    private static func sample(_ seconds: Double, at elapsed: Double, context: NotchPlaybackContext) -> NotchPlayback {
        let track = RadialNowPlayingSnapshot(title: "A", artist: "B", album: "C", artworkData: nil,
                                             appBundleIdentifier: "com.spotify.client", appPID: context.pid)
        return NotchPlayback(track: track, isPlaying: true, elapsed: elapsed, duration: seconds, rate: 1,
                             sampledAt: Date(timeIntervalSinceReferenceDate: elapsed), canSeek: false,
                             itemIdentifier: "song", commandContext: context)
    }

    private static func durationChanges(_ suite: TestSuite) {
        typealias Preferences = NotchLyricsContract.Preferences
        let saved = (Preferences.enabled, Preferences.online)
        defer { (Preferences.enabled, Preferences.online) = saved }
        Preferences.enabled = true
        Preferences.online = false
        let context = NotchPlaybackContext(pid: 42, revision: UUID())
        let first = sample(120.4, at: 0, context: context)
        let lyrics = NotchLyricsContract.Service()
        lyrics.playbackChanged(first)
        lyrics.update(playback: first, visible: true)
        lyrics.memory.adjustOffset(by: 1)
        let generation = lyrics.generation
        // A newer sample changes the raw baseline without changing the rounded duration.
        lyrics.playbackChanged(sample(119.6, at: 1, context: context))
        let fade = sample(107.6, at: 2, context: context)
        lyrics.playbackChanged(fade)
        lyrics.playbackChanged(fade)
        suite.expect(lyrics.track == NotchMusicIdentity(first) && lyrics.memory.offset == 1
                     && lyrics.generation == generation, "exactly twelve seconds off the last sample preserves the import offset")
        let shorter = sample(106, at: 3, context: context)
        lyrics.playbackChanged(shorter)
        suite.expect(lyrics.track == NotchMusicIdentity(shorter) && lyrics.memory.offset == 0
                     && lyrics.visible && lyrics.state == .consent, "a second reduction reselects and restores the visible page")
        lyrics.playbackChanged(nil)
        suite.expect(!lyrics.visible && lyrics.track == nil && lyrics.state == .idle, "empty adapter metadata clears the selection")
    }

    private static func consent(_ suite: TestSuite) {
        typealias Flow = NotchMusicAutomationFlowContract
        Flow.reset()
        defer { Flow.reset() }
        let service = Flow.Service()
        let target = Flow.NotchMusicAutomation.Target(pid: 42)
        service.automationTarget = target
        service.automationAvailability = .init(target: target, capabilities: .init(), access: .consent)
        service.playback = sample(120, at: 0, context: .init(pid: 42, revision: UUID()))
        service.requestAutomationAccess()
        service.requestAutomationAccess()
        Flow.DispatchQueue.worker.drain()
        suite.expect(service.requestingAutomation && Flow.AppleScriptRunner.prompts == [target.bundleIdentifier],
                     "two presses before completion prompt only once")
        service.playback?.commandContext = .init(pid: 42, revision: UUID())
        Flow.DispatchQueue.main.drain()
        suite.expect(!service.requestingAutomation && service.refreshes == 0 && service.validationRequests.isEmpty,
                     "a replacement recording releases the pending state without refreshing or replaying")
        service.requestAutomationAccess()
        Flow.NotchMusicAutomation.alive = false
        Flow.DispatchQueue.worker.drain()
        service.generation = UUID()
        Flow.DispatchQueue.main.drain()
        suite.expect(!service.requestingAutomation && Flow.AppleScriptRunner.prompts.count == 1 && service.refreshes == 0,
                     "an exited player cannot be prompted and a superseded session cannot refresh")
    }

    // Only frame and move operations are available to this synthetic window.
    private final class Window: NotchNotificationAccess {
        var frame = CGRect(x: -250, y: -200, width: 100, height: 50)
        var time = 0.0
        var moves = [CGPoint]()
        func frame(_ element: Int) throws -> CGRect? { frame }
        func move(_ element: Int, to origin: CGPoint) -> Bool {
            moves.append(origin)
            if moves.count == 2 { return false }
            frame.origin = origin
            time += 1
            return true
        }
        func windows() throws -> [Int] { [] }
        func hasFocusedWindow() throws -> Bool { false }
        func same(_ lhs: Int, _ rhs: Int) -> Bool { lhs == rhs }
        func string(_ element: Int, _ attribute: String) throws -> String? { nil }
        func children(_ element: Int) throws -> [Int] { [] }
        func actions(_ element: Int) throws -> [String] { [] }
        func perform(_ action: String, on element: Int) -> Bool { false }
        func press(_ element: Int) -> Bool { false }
    }

    private static func interruptedMove(_ suite: TestSuite) {
        let window = Window()
        let home = window.frame
        let display = CGRect(x: -500, y: -500, width: 500, height: 500)
        let reader = NotchNotificationReaderCore(access: window, allowed: { true }, clock: { window.time },
                                                  allowsNativeClose: { true }, displays: { [display] })
        reader.prehide(1)
        suite.expect(window.moves.count == 2 && !display.intersects(window.frame) && reader.hidesWindows
                     && reader.prehideRetryDelay != nil, "timeout followed by failed rollback retains the off-screen window")
        reader.prehide(1)
        suite.expect(window.moves.count == 2, "repeated arrival cannot overwrite the pending origin")
        reader.showNative()
        suite.expect(window.frame == home && window.moves.suffix(2) == [home.origin, home.origin]
                     && !reader.hidesWindows && reader.prehideRetryDelay == nil, "retry restores a negative display origin exactly")
    }
}
