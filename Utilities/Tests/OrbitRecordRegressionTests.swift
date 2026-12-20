// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Cover video countdown admission with a delayed microphone reply.

import Foundation

enum OrbitRecordRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Setup = RecorderPreparationTests
        typealias HUD = Setup.QuickToolHUD
        typealias Permissions = Setup.Permissions
        let clock = ScreenshotCountdownTests.Clock.main
        let saved = (Setup.AppFeature.available, Setup.UserDefaults.delay, Permissions.microphoneState,
                     Permissions.microphoneReplies, ScreenshotCountdownTests.QuickToolHUD.usePanel)
        let display = (HUD.messages, HUD.ticks, HUD.cancel, HUD.countdownEnds, clock.pending)
        defer {
            (Setup.AppFeature.available, Setup.UserDefaults.delay, Permissions.microphoneState,
             Permissions.microphoneReplies, ScreenshotCountdownTests.QuickToolHUD.usePanel) = saved
            (HUD.messages, HUD.ticks, HUD.cancel, HUD.countdownEnds, clock.pending) = display
        }
        Setup.AppFeature.available = true
        Setup.UserDefaults.delay = 3
        ScreenshotCountdownTests.QuickToolHUD.usePanel = false
        Permissions.microphoneReplies = []
        Permissions.microphoneState = .undetermined
        HUD.messages = 0
        HUD.ticks = []
        clock.pending = []

        let region = RecorderSupport.Region(displayID: 1, windowID: nil, pixelRect: .zero,
                                            anchorRect: .zero, scale: 1)
        let recorder = Setup.Service()
        func request(_ microphone: Bool) {
            recorder.prepareCountdown(for: region, wantsMicrophone: microphone,
                                      generation: recorder.pendingStartGeneration)
        }
        request(true)
        recorder.invalidatePendingStart()
        request(true)
        guard Permissions.microphoneReplies.count == 2 else {
            suite.expect(false, "both starts requested a microphone decision")
            return
        }
        Permissions.microphoneReplies.removeFirst()(false)
        suite.expect(recorder.isAwaitingMicrophone && HUD.messages == 0 && HUD.ticks.isEmpty,
                     "stale denial leaves the newer prompt untouched")
        Permissions.microphoneReplies.removeFirst()(false)
        suite.expect(!recorder.isAwaitingMicrophone && HUD.messages == 1 && HUD.ticks == [3],
                     "current denial warns once and permits silent video")
        recorder.invalidatePendingStart()
        request(false)
        suite.expect(Permissions.microphoneReplies.isEmpty && HUD.messages == 1 && HUD.ticks == [3, 3],
                     "video without microphone bypasses an undetermined permission")
        for grant in [Permissions.Grant.granted, .unknown, .denied] {
            recorder.invalidatePendingStart()
            Permissions.microphoneState = grant
            request(true)
        }
        suite.expect(HUD.ticks == Array(repeating: 3, count: 5) && HUD.messages == 3,
                     "known permissions start immediately and warn only for unknown or denied")
        recorder.invalidatePendingStart()
    }
}
