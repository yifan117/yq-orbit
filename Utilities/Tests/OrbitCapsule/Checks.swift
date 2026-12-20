// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

extension Capsule {
    static func geometryChecks(_ suite: TestSuite) {
        let island = Capsule()
        island.showsCompactActivityPicker = true
        suite.expect(island.compactGeometry(for: nil).compactSideRoom == 24, "picker reserves space on both sides")
        suite.expect(island.compactGeometry(for: nil, base: island.geometry).compactSideRoom == 80,
                     "another display keeps its own clearance")
        island.geometry.screen.size.width = 80
        suite.expect(island.compactGeometry(for: nil).compactSideRoom == 0, "picker clamps a negative allowance")
        let cases: [(NotchCompactActivity, NotchGeometry.Selection)] = [
            (.timer, .timer(true, 47)), (.keepAwake, .timer(false, 30)), (.music, .music),
            (.agents, .agent(33)), (.watch, .watch(32)), (.calendar, .calendar(true, true, 64)),
            (.downloads, .download(55))
        ]
        for (kind, expected) in cases {
            let strip = island.compactGeometry(for: kind, companion: .downloads)
            suite.expect(strip.selection == expected, "layout dispatch for \(kind)")
        }
        suite.expect(island.screenEdgeClickArea == CGRect(x: -497, y: 220, width: 120, height: 6),
                     "a floating hit target clips its width and flips vertical coordinates on a left display")
        island.geometry.compactSideRoom = nil
        suite.expect(island.screenEdgeClickArea == nil, "menus own an obstructed simulated notch")
        island.compactActivityIsVisible = true
        suite.expect(island.screenEdgeClickArea?.width == 40, "a visible activity uses its own hit area")
        island.panel?.ignoresMouseEvents = true
        suite.expect(island.screenEdgeClickArea == nil, "a click-through panel owns no edge")
    }

    static func inputChecks(_ suite: TestSuite) {
        let island = Capsule()
        island.expanded = true
        var event = NSEvent()
        suite.expect(island.handleSectionScroll(event) && island.rows.isEmpty, "body consumes partial movement")
        event.locationInWindow.y = 160
        suite.expect(!island.handleSectionScroll(event), "the final header point belongs to the header")
        event.locationInWindow.y = 159
        suite.expect(island.handleSectionScroll(event) && island.rows.isEmpty, "leaving the body discards partial rows")
        suite.expect(island.handleSectionScroll(event) && island.rows == [1], "24 consecutive points move a row")
        event.modifierFlags = .command
        suite.expect(!island.handleSectionScroll(event), "modified events pass through")

        let outside = CGPoint(x: 5, y: 0)
        island.heldDrag = true
        island.shelfDragMoved(to: outside)
        let timer = island.shelfDragExitWork
        island.shelfDragMoved(to: outside)
        suite.expect(timer != nil && island.shelfDragExitWork === timer, "outside moves share one deadline")
        island.shelfDragMoved(to: .zero)
        suite.expect(timer?.isCancelled == true && island.shelfDragExitWork == nil, "re-entry disarms the exit")
        island.shelfDragMoved(to: outside)
        NSEvent.mouseLocation.x = 1
        DispatchQueue.main.advance(1)
        suite.expect(!island.collapsed && island.heldDrag, "a child under the live pointer prevents collapse")
        NSEvent.mouseLocation = outside
        island.shelfDragMoved(to: outside)
        DispatchQueue.main.advance(1)
        suite.expect(island.collapsed && !island.heldDrag, "an uninterrupted exit releases before collapsing")
    }

    static func trackChecks(_ suite: TestSuite) {
        let island = Capsule()
        island.presentedMusic = "old"
        island.scheduleTrackNotice()
        DispatchQueue.main.advance(0.25)
        island.presentedMusic = "intermediate"
        island.scheduleTrackNotice()
        DispatchQueue.main.advance(0.25)
        suite.expect(island.heldMusic == "old" && island.notice == nil, "skipping retains the original strip")
        NotchMusicService.shared.playback = .init(isPlaying: true, track: ("final", nil))
        DispatchQueue.main.advance(0.25)
        suite.expect(island.notice?.title == "final" && island.notice?.detail == "" && island.heldMusic == nil,
                     "the settled track is read on delivery")
        island.notice = nil
        island.presentedMusic = nil
        island.scheduleTrackNotice()
        suite.expect(island.awaitsTrackNotice, "an empty strip waits too")
        island.peeking = true
        DispatchQueue.main.advance(0.5)
        suite.expect(!island.awaitsTrackNotice && island.notice == nil && island.refreshes == 1,
                     "a blocked notice releases the waiting strip")
    }

    static func stopChecks(_ suite: TestSuite) {
        let always = ["keys", "lyrics", "files", "agents"]
        for restore in [true, false] {
            let island = Capsule()
            log = []
            let sync = DispatchWorkItem {}
            island.preferenceSyncWork = sync
            island.captureFallback = { log.append("stale") }
            island.captureControlsCancel = {
                log.append("cancel")
                island.captureFallback = { log.append("restore") }
                island.captureClose = { log.append("close") }
            }
            island.stop(restoreCapture: restore)
            let expected = always + ["timer", "accessory", "watch", "controls", "cancel", "clear", "presentation",
                                     "lock", "observer 1", "mixer", "shelf", restore ? "restore" : "close"]
            suite.expect(log == expected, "the post-cancel preview finishes last, restore = \(restore)")
            suite.expect(sync.isCancelled && !island.shortcutRegistrationFailed && !island.session.active
                         && island.observers.isEmpty && !island.running, "shutdown resets the live session")
            log = []
            island.stop()
            suite.expect(log == always, "stopping again only cleans up independent listeners")
        }
    }

    static func mascotChecks(_ suite: TestSuite) {
        typealias Settings = NotchMascotSupport
        let island = Capsule()
        island.syncMascotVisits()
        island.syncMascotVisits()
        suite.expect(island.visits.count == 1 && island.visits.first?.1 == .wink, "one welcome per activation")
        Settings.pace = .rare
        island.syncMascotVisits()
        suite.expect(island.visits.last?.0 == 600, "a pace change immediately replaces a pending visit")
        let pending = island.nextMascotVisitWork
        island.mascotVisit = island.visit(.lap)
        Settings.enabled = false
        island.syncMascotVisits()
        suite.expect(pending?.isCancelled == true && island.mascotVisit?.kind == .lap,
                     "turning visits off leaves an active lap alone")
        Settings.on = false
        island.endMascotVisit()
        suite.expect(island.mascotVisit?.kind == .farewell, "a disabled companion says goodbye after landing")
        DispatchQueue.main.advance(island.mascotVisit?.duration ?? 0)
        suite.expect(island.mascotVisit == nil, "farewell ends once")
        Settings.on = true

        for offset in [-0.051, -0.05, 0.4] {
            let reaction = island.visit(.cameo(.love))
            island.mascotVisit = reaction
            let finish = reaction.start + reaction.duration
            DispatchQueue.main.now = finish + offset
            island.endMascotVisit()
            if offset < -0.05 {
                suite.expect(island.mascotVisit == nil, "an interrupted reaction never starts an arrival")
            } else {
                suite.expect(island.mascotVisit?.kind == .arrive, "the last 50 ms count as complete")
                suite.expectClose(island.mascotVisit?.start ?? -1, finish + (offset > 0 ? 0.3 : 0), "bounded catch-up")
                island.endMascotVisit()
            }
        }
        island.setMascotInBar(true)
        island.setMascotInBar(true)
        island.setMascotInBar(false, homecoming: .wink)
        suite.expect(island.mutations == 2 && island.mascotVisit?.greeting == .wink, "one mutation per transition")
        DispatchQueue.main.advance(island.mascotVisit?.duration ?? 0)
        suite.expect(island.mascotVisit?.kind == .home, "the final frame has a grace interval")
        DispatchQueue.main.advance(0.11)
        suite.expect(island.mascotVisit == nil, "homecoming ends after the grace interval")
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion = true
        island.setMascotInBar(true)
        island.setMascotInBar(false, homecoming: .wink)
        suite.expect(!island.mascotInBar && island.mascotVisit == nil, "reduced motion skips the return animation")
        Settings.enabled = true
        let crossing = Capsule()
        crossing.mascotSideAtSync = 1
        crossing.mascotVisit = crossing.visit(.lap)
        crossing.endMascotVisit()
        suite.expect(crossing.mascotVisit?.kind == .cross && crossing.visits.isEmpty,
                     "a deferred side change owns the next visit")
        crossing.mascotSideAtSync = 0
        crossing.running = false
        crossing.syncMascotVisits()
        suite.expect(crossing.mascotVisit == nil, "stopping ends an active visit")
        crossing.mascotVisit = crossing.visit(.farewell)
        crossing.syncMascotVisits()
        suite.expect(crossing.mascotVisit?.kind == .farewell, "stopping leaves a farewell to finish")

        Settings.hiding = true
        suite.expect(!island.syncMascotHiding(switchedOn: true) && island.mascotTucked, "launch starts hidden")
        suite.expect(!island.syncMascotHiding(switchedOn: true) && !island.mascotTucked && island.tucks.first?.0 == 12,
                     "switching on grants a full quiet interval")
        let tuck = island.mascotTuckWork
        Settings.hiding = false
        suite.expect(island.syncMascotHiding(switchedOn: false) && tuck?.isCancelled == true, "turning hiding off cancels")
        Settings.hiding = true
        suite.expect(island.syncMascotHiding(switchedOn: false) && island.tucks.last?.1 == true
                     && island.tucks.last?.0 == 0.5, "busy tuck retries immediately when free")
    }
}

let suite = TestSuite()
Capsule.geometryChecks(suite)
Capsule.inputChecks(suite)
Capsule.trackChecks(suite)
Capsule.stopChecks(suite)
Capsule.mascotChecks(suite)
NotchCommandBarHeightTests.run(suite)
OrbitCapsuleRegressionTests.run(suite)
suite.finish()
