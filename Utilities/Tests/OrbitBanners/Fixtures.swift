// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

enum NotchHoverTests {
    final class Service {
        typealias NSEvent = NotchHoverTests.NSEvent
        var windowHost: Host? = Host()
        var captureHover: ((Bool) -> Void)?
        var hoverWork: DispatchWorkItem?, hoverExitMonitors: [Any] = []
        var inside = false, expanded = false, peeking = false, openedByHover = false
        var hoverEmphasized = false, hoverOpeningEnabled = true, closesAfterClick = false
        var notice: Bool?, captureControls: Bool?
        var pinned = false, heldDrag = false, hiddenUntilHover = false, keepsWorkingSurface = false
        var hoverState = NotchHoverState()
        var musicStripNamed = false, musicStripHeldSong: NotchPlaybackContext?
        var musicStripHeldMusic: NotchCompactMusicSnapshot?
        var musicStripRequest: Bool?, musicRequestWork: DispatchWorkItem?
        var refreshes = 0, menuSpaceSyncs = 0
        func hover(_ entered: Bool) {}
        func syncMenuSpaceMonitoring() { menuSpaceSyncs += 1 }
        func refreshPresentation() { refreshes += 1 }
    }
}

final class Companion {
    typealias DispatchQueue = Clock.DispatchQueue
    typealias DispatchTime = Clock.Deadline
    var mascotVisit: NotchMascotVisit?
    var mascotVisitWork: DispatchWorkItem?
    var mascotRestsInView = true
    var finishes = 0
    func CACurrentMediaTime() -> Double { DispatchQueue.main.now }
    func endMascotVisit() { finishes += 1 }
}
