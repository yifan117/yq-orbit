// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import Foundation

enum OrbitActivityRegressionTests {
    static func run(_ suite: TestSuite) {
        consumers(suite)
        darkDisplay(suite)
        notices(suite)
    }

    private static func consumers(_ suite: TestSuite) {
        typealias Fixture = NotchMusicVisibilityTests
        let oldDefaults = Fixture.ReviewDefaults.current
        let oldReader = Fixture.NotchMusicService.shared
        let monitor = Fixture.SystemMonitor.shared
        let oldNeeds = monitor.detailNeeds
        defer {
            Fixture.ReviewDefaults.current = oldDefaults
            Fixture.NotchMusicService.shared = oldReader
            monitor.detailNeeds = oldNeeds
        }
        let domain = "com.yqsoftware.utilities.tests.activity.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: domain) else {
            suite.expect(false, "the activity test creates its private defaults domain")
            return
        }
        defer { defaults.removePersistentDomain(forName: domain) }
        Fixture.ReviewDefaults.current = defaults
        let reader = Fixture.NotchMusicService()
        Fixture.NotchMusicService.shared = reader
        let service = Fixture.Service()
        service.expanded = true
        service.selected = .music
        service.modules = [.music, .system]
        service.syncVisibleConsumers()
        suite.expect(reader.running && !service.notchNeedsMonitor, "the player requests playback alone")
        service.selected = .system
        service.modules = [.system]
        service.syncVisibleConsumers()
        suite.expect(!reader.running && service.notchNeedsMonitor, "removing music releases playback on the System page")
        service.showingCommandBar = true
        service.syncVisibleConsumers()
        suite.expect(!service.notchNeedsMonitor, "the command bar covers the System overview")
        service.showingCommandBar = false
        service.syncVisibleConsumers()
        monitor.detailNeeds.fanSpeed = true
        service.suspended = true
        service.syncVisibleConsumers()
        suite.expect(!service.notchNeedsMonitor && !monitor.detailNeeds.fanSpeed, "suspension drops both monitoring requests")
    }

    private static func darkDisplay(_ suite: TestSuite) {
        typealias Fixture = NotchDestinationContract
        let oldTimer = Fixture.NotchTimerService.shared
        let oldLock = Fixture.NotchLockScreenService.shared
        defer {
            Fixture.NotchTimerService.shared = oldTimer
            Fixture.NotchLockScreenService.shared = oldLock
        }
        let timer = Fixture.Timer()
        let lock = Fixture.LockScreen()
        Fixture.NotchTimerService.shared = timer
        Fixture.NotchLockScreenService.shared = lock
        let service = Fixture.Service()
        service.session.displaysSleeping = true
        service.updateSession { $0.onConsole = false }
        service.updateSession { $0.sleeping = true }
        service.updateSession { $0.onConsole = true }
        suite.expect(timer.suspensions == 1 && timer.syncs == 0 && !timer.running,
                     "returning to the console during sleep cannot resume an alarm")
        service.updateSession { $0.sleeping = false }
        service.updateSession { $0.sleeping = false }
        suite.expect(timer.syncs == 1 && timer.running && lock.syncs.count == 5
                     && service.presentationSyncs == 0 && service.presentationTearDowns == 0,
                     "a duplicate wake reconciles the lock screen without restarting an alarm or presenting the island")
    }

    private static func notices(_ suite: TestSuite) {
        typealias Fixture = NotchHoverTests
        let clock = Fixture.DispatchQueue.main
        defer { Fixture.DispatchQueue.main = clock }
        Fixture.DispatchQueue.main = NotchScreenRefreshContract.Scheduler()
        let service = Fixture.Service()
        let volume = NotchNotice(event: .volume, title: "Level", detail: "25%", symbol: "speaker", level: 0.25)
        let track = NotchNotice(event: .track, title: "Song", detail: "", symbol: "music.note")
        suite.expect(service.show(volume), "initial level is accepted")
        let original = service.noticeWork
        suite.expect(!service.show(track) && original?.isCancelled == false && service.presentationMutations == 1,
                     "a lower priority notice leaves the level and its dismissal untouched")
        service.dragPlaceholder = true
        suite.expect(service.show(volume) && !service.noticeFitsInPlace && original?.isCancelled == true,
                     "a covered reading renews its timer without fitting the hidden strip")
        service.dragPlaceholder = false
        suite.expect(service.show(volume) && service.noticeFitsInPlace && Fixture.DispatchQueue.main.pending == 1,
                     "a visible repeat fits in place with one dismissal")

        let copy = NotchGeometry(screen: service.geometry.screen, safeAreaTop: 0, cameraWidth: 0,
                                 menuBarHeight: 24, compactSideRoom: 500, silhouette: .capsule)
        let song = "Held while replacing playback"
        service.heldMusic = Fixture.NotchCompactMusicSnapshot(title: song)
        suite.expect(service.capsuleStripSize(for: .music, companion: nil, geometry: copy)
                     == NotchCapsuleLayout.musicSurface(title: nil, geometry: copy),
                     "a held song cannot name an idle copy")
        service.capsuleMusicTitleShown = true
        suite.expect(service.capsuleStripSize(for: .music, companion: nil, geometry: copy)
                     == NotchCapsuleLayout.musicSurface(title: song, geometry: copy),
                     "a shared title measures the held song on a copy")
    }
}
