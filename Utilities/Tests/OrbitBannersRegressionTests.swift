// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import Foundation

enum OrbitBannersRegressionTests {
    static func run(_ suite: TestSuite) {
        let service = NotchHoverTests.Service()
        defer { service.removeHoverExitMonitors() }
        let point = CGPoint(x: 5, y: 5)
        service.windowHost?.rect = CGRect(x: 0, y: 0, width: 20, height: 20)
        service.musicStripNamed = true
        service.captureHover = { _ in }
        service.syncHoverExitMonitoring(entered: true, point: point)
        suite.expect(service.hoverExitMonitors.isEmpty, "a named strip leaves the timed capture's exit timer alone")

        service.expanded = true
        service.openedByHover = true
        let outside = CGPoint(x: 25, y: 5)
        service.syncHoverExitMonitoring(entered: false, point: outside)
        suite.expect(service.hoverExitMonitors.isEmpty, "an initial exit outside the host needs no monitoring")
        service.syncHoverExitMonitoring(entered: false, point: point)
        suite.expect(service.hoverExitMonitors.count == 2, "a missed exit from a hover-opened page still needs both event streams")
        service.syncHoverExitMonitoring(entered: false, point: outside)
        suite.expect(service.hoverExitMonitors.count == 2, "continued monitoring survives an unreported return")
        service.pinned = true
        service.syncHoverExitMonitoring(entered: false, point: point)
        suite.expect(service.hoverExitMonitors.isEmpty, "pinning stops both streams even during a missed exit")

        let strip = NotchHoverTests.Service()
        let original = NotchPlaybackContext(pid: 42, revision: UUID())
        let snapshot = NotchHoverTests.NotchCompactMusicSnapshot(title: "Track")
        strip.musicStripHeldMusic = snapshot
        strip.musicStripHeldSong = original
        strip.musicStripRequest = false
        let timeout = DispatchWorkItem {}
        strip.musicRequestWork = timeout
        strip.endMusicStripSong(snapshot.playback)
        suite.expect(timeout.isCancelled && strip.musicStripRequest == nil && strip.musicStripHeldSong == original,
                     "a revision gap ends the pending command but retains the held player")

        let revision = NotchPlaybackContext(pid: 42, revision: UUID())
        var returned = snapshot.playback
        returned.commandContext = revision
        strip.endMusicStripSong(returned)
        suite.expect(strip.musicStripHeldSong == revision && strip.refreshes == 0 && strip.menuSpaceSyncs == 0,
                     "a matching return transfers the hold without resizing the strip")

        let track = RadialNowPlayingSnapshot(title: "Track", artist: "Other artist", album: nil,
                                             artworkData: nil, appBundleIdentifier: "org.example.player", appPID: 42)
        let replacement = NotchPlayback(track: track, isPlaying: false, elapsed: 0, duration: 200, rate: 0,
                                        sampledAt: Date(timeIntervalSince1970: 0), canSeek: false,
                                        commandContext: NotchPlaybackContext(pid: 42, revision: UUID()))
        strip.endMusicStripSong(replacement)
        strip.endMusicStripSong(nil)
        suite.expect(strip.musicStripHeldSong == nil && strip.musicStripHeldMusic == nil
                     && strip.menuSpaceSyncs == 1 && strip.refreshes == 1,
                     "the same title by a different artist releases both holds and resizes exactly once")
    }
}
