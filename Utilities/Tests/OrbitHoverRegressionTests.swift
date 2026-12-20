// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified 20 December 2026 by YQ Software Solutions. Cover notch interaction transitions.

import Foundation

enum OrbitHoverRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Clock = NotchScreenRefreshContract
        let previousQueue = Clock.DispatchQueue.main
        Clock.DispatchQueue.main = Clock.Scheduler()
        defer { Clock.DispatchQueue.main = previousQueue }
        capture(suite)
        stripAndDrag(suite)
        routing(suite)
        delayedNotification(suite)
        levels(suite)
        overlap(suite)
    }

    private static func capture(_ suite: TestSuite) {
        typealias Fixture = NotchPresentationRefreshContract
        let service = Fixture.Service()
        let original = Fixture.CaptureOptions()
        service.captureControls = original
        service.captureControlsCollapsed = true
        service.inside = true
        service.updateCaptureControlsHover(wasInside: false)
        let first = service.hoverWork
        service.updateCaptureControlsHover(wasInside: true)
        suite.expect(first != nil && first === service.hoverWork, "duplicate entry preserves the capture deadline")
        first?.cancel()
        service.updateCaptureControlsHover(wasInside: true)
        let replacement = service.hoverWork
        suite.expect(replacement != nil && replacement !== first, "a cancelled dwell can be retried without an exit")

        service.hoverWork = nil // Simulate a callback already dequeued when the session switches.
        service.captureControls = Fixture.CaptureOptions()
        service.updateCaptureControlsHover(wasInside: false)
        let current = service.hoverWork
        // The old callback must not consume the replacement panel's work.
        withExtendedLifetime(original) { replacement?.perform() }
        suite.expect(current != nil && current === service.hoverWork, "a stale callback leaves the new capture session intact")
        service.inside = false
        service.updateCaptureControlsHover(wasInside: true)
        suite.expect(current?.isCancelled == true && service.hoverWork == nil, "leaving cancels the new dwell")
    }

    private static func stripAndDrag(_ suite: TestSuite) {
        typealias Fixture = NotchHoverTests
        let preferences = Fixture.UserDefaults.standard
        defer { Fixture.UserDefaults.standard = preferences }
        Fixture.UserDefaults.standard = .init()
        Fixture.UserDefaults.standard.enabled = false
        let service = Fixture.Service()
        service.compactActivity = .music
        service.inside = true
        service.hoverMusicStrip(.cover, entered: true)
        let reveal = service.musicNamingWork
        service.hoverMusicStrip(.bars, entered: false)
        service.hoverMusicStrip(.cover, entered: true)
        suite.expect(reveal != nil && service.musicNamingWork === reveal, "a late bars exit does not reset cover dwell")
        service.hoverMusicStrip(.bars, entered: true)
        service.hoverMusicStrip(.cover, entered: false)
        suite.expect(service.musicStripPointer == .bars && reveal?.isCancelled == true && service.musicNamingWork == nil,
                     "a late cover exit cancels naming without losing the button")

        let drag = Fixture.Service()
        drag.routesShelf = false
        drag.pinned = true
        drag.fileDragChanged(true, internalDrag: true)
        let pending = DispatchWorkItem {}
        drag.shelfDragExitWork = pending
        drag.fileDragChanged(false)
        suite.expect(drag.heldDrag && !pending.isCancelled, "an unrouted external drop leaves the island drag alone")
        drag.fileDragChanged(false, internalDrag: true)
        suite.expect(!drag.heldDrag && pending.isCancelled && drag.shelfDragExitWork == nil,
                     "internal drop releases the pending exit even with external routing off")
    }

    private static func routing(_ suite: TestSuite) {
        let routes: [(NotchEvent, NotchModule)] = [
            (.download, .downloads), (.timer, .timer), (.accessory, .system), (.systemNotification, .notifications),
            (.clipboard, .clipboard), (.agents, .agents), (.track, .music), (.microphone, .mixer), (.watch, .watch),
            (.volume, .controls), (.brightness, .controls), (.battery, .controls), (.capture, .controls),
            (.keyboardLight, .controls), (.inputSource, .controls)
        ]
        for (event, module) in routes {
            let service = NotchScreenEdgeClickTests.Service()
            let notice = NotchNotice(event: event, title: "Test", detail: "", symbol: "circle")
            service.activateNotice(notice)
            suite.expect(service.openings == 0, "a stale ordinary click cannot open \(event)")
            service.activateNotice(notice, fromEdgePress: true)
            suite.expect(service.openings == 1 && service.opened == module, "an edge press remembers the route for \(event)")
            service.removeScreenEdgeClickMonitors()
        }
    }

    private static func delayedNotification(_ suite: TestSuite) {
        typealias Fixture = NotchScreenEdgeClickTests
        let notifications = Fixture.NotchNotificationService.shared
        let requested = notifications.requested
        let delayed = notifications.delaysResult
        defer {
            notifications.requested = requested
            notifications.delaysResult = delayed
        }
        let service = Fixture.Service()
        let id = UUID()
        let banner = NotchNotice(event: .systemNotification, title: "Message", detail: "", symbol: "bell", notificationID: id)
        service.notice = banner
        notifications.delaysResult = true
        service.activateNotice(banner)
        service.activateNotice(banner)
        suite.expect(notifications.requested == requested + [id], "repeated activation shares the pending request")
        service.routesNotices = false
        notifications.finish(.unavailable)
        suite.expect(service.notice == banner && service.openings == 0,
                     "a disabled route suppresses a late notification fallback without dismissing the banner")
    }

    private static func levels(_ suite: TestSuite) {
        let service = NotchVolumeFeedbackTests.Service()
        service.volumeDeviceUID = "speakers"
        service.volumeChanged(0.5, muted: nil)
        service.volumeChanged(0.5, muted: false)
        suite.expect(service.presented.isEmpty && service.muteBaseline == false, "learning mute state alone is silent")
        service.volumeChanged(0.51, muted: false)
        suite.expect(service.lastVolumeRide.isFinite && service.presented.isEmpty, "a fine output step starts a quiet ramp")
        service.volumeChanged(0.51, muted: nil)
        suite.expect(service.lastVolumeRide == -.infinity && service.presented.count == 1 && service.muteBaseline == nil,
                     "loss of known mute state interrupts the ramp at the same level")
        service.volumeChanged(0.53, muted: nil)
        suite.expect(service.presented.count == 2 && service.volumeBaseline == 0.53, "the next manual step is independent")
    }

    private static func overlap(_ suite: TestSuite) {
        let service = NotchPresentationRefreshContract.Service()
        service.expanded = false
        service.geometry.compactSideRoom = 60
        service.menuSpaceRoom = 60
        service.setStatusItemOverlap(true)
        suite.expect(service.geometry.compactSideRoom == nil && service.menuSpaceReadings == 0,
                     "yielding temporarily removes room without requesting another measurement")
        service.menuSpaceRoom = 42
        service.setStatusItemOverlap(true)
        service.setStatusItemOverlap(false)
        service.setStatusItemOverlap(false)
        suite.expect(service.geometry.compactSideRoom == 42 && service.menuSpaceReadings == 1,
                     "restoring takes the latest room and remeasures once per transition")
    }
}
