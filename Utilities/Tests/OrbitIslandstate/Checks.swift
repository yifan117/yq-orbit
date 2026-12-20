// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

extension Island {
    static func presentation(_ suite: TestSuite) {
        let island = Island()
        suite.expect(island.compactActivityPickerLayout.headerHeight == 24, "empty picker uses the camera strip")
        island.compactActivities = [.music, .calendar]
        island.compactActivityCombinations = [(.calendar, .music)]
        let layout = island.compactActivityPickerLayout
        suite.expect(layout.headerHeight == 38 && layout.size.width == 348, "reserve the tallest pair and widest single")
        island.hoverEmphasized = true
        suite.expect(island.capsuleSurfaceSize?.width == 185, "resting emphasis uses bare geometry")
        island.notice = NotchNotice(event: .message, title: "First", detail: "", symbol: "")
        island.peeking = true
        suite.expect(island.capsuleSurfaceSize?.width == 220, "banner takes priority over a peek")
        island.captureControls = Options()
        suite.expect(island.capsuleSurfaceSize == nil, "open capture owns the whole surface")
        island.captureControlsCollapsed = true
        suite.expect(island.capsuleSurfaceSize?.width == 170, "folded capture still supersedes the banner")
        island.captureControls = nil

        let id = UUID()
        island.notice?.notificationID = id
        island.inside = true
        suite.expect(island.holdNotification(id), "eligible notification schedules a reveal")
        let original = island.noticeWork
        island.notice?.notificationID = UUID()
        DispatchQueue.main.advance(1)
        suite.expect(!island.noticeExpanded && original?.isCancelled == false && island.hoverWork == nil,
                     "a replaced preview leaves its dismissal armed")
        island.notice?.notificationID = id
        _ = island.holdNotification(id)
        let live = island.noticeWork
        DispatchQueue.main.advance(1)
        suite.expect(island.noticeExpanded && !island.peeking && live?.isCancelled == true && island.log == ["haptic"]
                     && island.notice?.minimumPreviewWidth == 127, "rounded preview contains a fractional offset on a left display")

        let music = Island()
        music.presentedMusic = "next"
        music.heldMusic = "held"
        suite.expect(music.compactMusicTransition(.none, animated: true) == .depart && music.departingMusic == "held",
                     "the held track departs")
        let work = DispatchWorkItem {}
        music.musicDepartureWork = work
        suite.expect(music.compactMusicTransition(.none, animated: true) == .none && !work.isCancelled,
                     "implicit refresh preserves the in-flight departure")
        music.compactActivity = .calendar
        suite.expect(music.compactMusicTransition(.none, animated: false) == .replace && work.isCancelled
                     && music.departingMusic == nil, "switching activities without animation clears the mask")
    }

    static func controls(_ suite: TestSuite) {
        let island = Island()
        let key = NSEvent(.keyDown, point: .zero)
        key.charactersIgnoringModifiers = "T"
        key.modifierFlags = [.command]
        suite.expect(island.handleScratchpadKey(key) && ScratchpadService.shared.names.isEmpty, "reserve Command-T at capacity")
        key.modifierFlags.insert(.option)
        suite.expect(!island.handleScratchpadKey(key), "additional Option passes to the editor")
        key.modifierFlags = [.command, .shift]
        key.charactersIgnoringModifiers = "G"
        suite.expect(island.handleScratchpadKey(key) && island.finds == [.previousMatch], "Shift reverses find")
        var closed = 0
        island.pageLayers[.scratchpad] = { closed += 1 }
        island.selectedMetric = 1
        island.stepBack()
        island.detailHasPage = true
        island.stepBack()
        island.selectedMetric = nil
        island.stepBack()
        island.captureControls = Options()
        island.stepBack()
        suite.expect(island.log == ["collapse", "back"] && closed == 1, "detail precedes layer and capture blocks Escape")

        island.scheduleCaptureControlsCollapse()
        let old = island.captureControls
        island.captureControls = Options()
        DispatchQueue.main.advance(3)
        suite.expect(!island.captureControlsCollapsed && old != nil, "stale deadlines cannot close replacement controls")
        island.scheduleCaptureControlsCollapse()
        island.captureControls?.hasFocusedControl = true
        DispatchQueue.main.advance(3)
        suite.expect(!island.captureControlsCollapsed && island.captureControlsWork == nil, "late focus protects controls")
        island.captureControls?.hasFocusedControl = false
        island.scheduleCaptureControlsCollapse(after: 1)
        DispatchQueue.main.advance(1)
        suite.expect(island.captureControlsCollapsed, "unattended controls collapse at the deadline")
    }

    static func events(_ suite: TestSuite) {
        let island = Island()
        island.syncHiddenHoverMonitoring()
        island.syncHiddenHoverMonitoring()
        let event = NSEvent(.mouseMoved, point: .zero)
        suite.expect(NSEvent.local.count == 1 && NSEvent.local.values.first?(event) === event && island.log == ["enter"],
                     "hidden monitoring is idempotent and passes local events through")
        island.syncScreenEdgeClicks()
        let banner = NotchNotice(event: .message, title: "A", detail: "", symbol: "")
        island.screenEdgePress = (.zero, banner)
        island.stripNotice = banner
        island.stripNotice?.title = "B"
        island.syncScreenEdgeClicks()
        suite.expect(island.screenEdgePress == nil && NSEvent.global.count == 2, "replacement invalidates a press without reinstalling")
        island.installObservers()
        suite.expect(island.session.locked, "initial lock is read before session events")
        island.actions[.init("com.apple.screensaver.didstart")]?()
        island.actions[NSWorkspace.willSleepNotification]?()
        island.actions[NSWorkspace.didWakeNotification]?()
        suite.expect(!island.session.sleeping && !island.session.screenSaverRunning && island.session.locked,
                     "wake clears a stale saver without unlocking")
        island.actions[.init("com.apple.screenIsUnlocked")]?()
        suite.expect(island.session.canPresent && island.log.last == "wakeUp", "unlock restores presentation and reacts")
        island.showsCompactActivityPicker = true
        island.actions[NSMenu.didBeginTrackingNotification]?()
        suite.expect(island.trackingMenu && island.activityPickerMenuOpen, "menu holds the visible picker")
        island.actions[NSMenu.didEndTrackingNotification]?()
        suite.expect(!island.trackingMenu && !island.activityPickerMenuOpen && island.log.suffix(2) == ["leave", "refresh"],
                     "menu release rechecks hover before refresh")
        DefaultsChangeObserver.fire?()
        island.actions[NSWorkspace.accessibilityDisplayOptionsDidChangeNotification]?()
        suite.expect(island.log.suffix(2) == ["sync", "sync"], "both defaults and accessibility schedule preference sync")
    }
    static func displays(_ suite: TestSuite) {
        let island = Island()
        island.peeking = true
        island.bringIsland(to: 2)
        island.windowHost?.settled?()
        suite.expect(island.log == ["collapse"], "a disconnected display cannot take the island")
        island.peeking = false
        NSScreen.screens = [NSScreen(2, .zero)]
        island.bringIsland(to: 2)
        island.compactActivity = .calendar
        island.windowHost?.settled?()
        suite.expect(island.log.suffix(2) == ["move", "countdown"], "the display opens the activity present after settling")

        island.log = []
        UserDefaults.standard.enabled = true
        NotchAppFullscreen.covered = [1]
        island.updateFullscreenVisibility(displayID: 1)
        SpaceWindowBridge.fullscreen = [1]
        island.updateFullscreenVisibility(displayID: 1)
        suite.expect(island.hiddenByFullscreenSpace && island.log == ["cancel", "end", "collapse"]
                     && BrightnessService.shared.syncs == 2, "changing fullscreen reason does not tear down twice")
        UserDefaults.standard.enabled = false
        island.updateFullscreenVisibility(displayID: 1)
        suite.expect(!island.hiddenInFullscreen && !island.hiddenByFullscreenSpace && BrightnessService.shared.syncs == 4,
                     "disabling hiding returns both feedback routes")

        let monitor = Island()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in }
        monitor.hostedStatusTimer = timer
        monitor.hostedStatusFrames = [2: [.zero]]
        monitor.trusted = false
        monitor.syncHostedStatusMonitoring()
        suite.expect(timer.invalidated && monitor.hostedStatusFrames.isEmpty && monitor.hostedStatusGeneration == 1
                     && monitor.log == ["overlap", "mouse", "mirrors"], "losing trust retires cached slots before updating copies")
        monitor.trusted = true
        monitor.syncHostedStatusMonitoring()
        if #available(macOS 27, *) {
            suite.expect(monitor.hostedStatusTimer?.tolerance == 0.25 && monitor.log.last == "read",
                         "a mirror starts sampling even without a local footprint")
        } else {
            suite.expect(monitor.hostedStatusTimer == nil, "older systems skip hosted sampling")
        }
        let poll = Timer(timeInterval: 1, repeats: true) { _ in }
        monitor.statusItemOverlapTimer = poll
        monitor.restingMenuSpaceFrame = CGRect(x: 1, y: 2, width: 3, height: 4)
        monitor.statusItemOverlapHold = .zero
        monitor.statusItemOverlapScreen = .zero
        NotchMenuBarSpace.result = [.zero]
        monitor.readStatusItemOverlap()
        suite.expect(NotchMenuBarSpace.last == monitor.restingMenuSpaceFrame && !poll.invalidated,
                     "sampling on a new screen discards the old held footprint")
        NotchMenuBarSpace.result = nil
        monitor.readStatusItemOverlap()
        suite.expect(poll.invalidated && monitor.statusItemOverlapTimer == nil && monitor.log.last == "overlap",
                     "a failed CG sample stops only the CG poll")
    }

    static func feedback(_ suite: TestSuite) {
        let island = Island()
        island.power.chargePercent = 21
        island.powerSampler?.value = PowerReading(chargePercent: 20, isCharging: true, externalConnected: true)
        island.powerChanged()
        suite.expect(island.notice?.title == "Low" && island.log == ["show", "love"],
                     "a simultaneous connection and low crossing keep their separate priorities")
        island.powerSampler?.value.chargePercent = 100
        island.powerChanged()
        island.powerSampler?.value.isCharging = false
        island.powerChanged()
        suite.expect(island.notice?.title == "Full" && island.presented.count == 2 && island.log.last == "celebrate",
                     "full charge announces only when charging stops")
        island.powerSampler?.value.chargePercent = nil
        island.powerChanged()
        island.powerSampler?.value.chargePercent = 10
        island.powerChanged()
        suite.expect(island.power.chargePercent == 10 && island.presented.count == 2, "unknown percentage breaks the crossing")

        let weekly = AgentLimitWindow(id: "a", kind: .weekly, minutes: nil, scope: "Model", usedPercent: 90, resetsAt: nil)
        island.showAgentEvent(.limitWarning(provider: .codex, window: weekly))
        suite.expect(island.notice?.title == "Codex · Week · Model" && island.log.last == "show", "scoped warning stays quiet")
        island.showAgentEvent(.limitReset(provider: .codex, window: weekly))
        suite.expect(island.notice?.mascot == .celebrate && island.log.suffix(2) == ["show", "celebrate"], "reset cheers after display")
        island.showAgentEvent(.finished(provider: .claude, duration: 12, cost: 0, tokens: 0, project: ""))
        suite.expect(island.notice?.detail == "12s" && island.notice?.mascot == nil, "free tasks omit the price and separator")
        island.showAgentEvent(.budgetReached(spent: 2, budget: 1, partial: true))
        suite.expect(island.notice?.accessibilityDetail == "Cost ~2.0", "partial cost reaches the spoken description")

        ProcessInfo.processInfo.isLowPowerModeEnabled = true
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion = true
        island.beginMascotVisit(greeting: nil)
        island.beginMascotVisit(greeting: .wink, asked: true)
        suite.expect(island.log.suffix(2) == ["retry", "cameo"], "low power postpones visits while an explicit greeting avoids covering content")
        island.mascotTucked = true
        island.beginMascotVisit(greeting: .wink, asked: true)
        suite.expect(island.mascotVisit?.kind == .pass && island.mascotVisit?.greeting == .wink, "a tucked visitor can cross an empty strip")
        DispatchQueue.main.advance(island.mascotVisit?.duration ?? 0)
        suite.expect(island.mascotVisit == nil, "the visitor releases the strip at the end of the stroll")
    }
}

let suite = TestSuite()
Island.presentation(suite)
Island.controls(suite)
Island.events(suite)
Island.displays(suite)
Island.feedback(suite)
NotchClickElsewhereTests.run(suite)
OrbitIslandstateRegressionTests.run(suite)
suite.finish()
