// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import Foundation

enum OrbitIslandstateRegressionTests {
    static func run(_ suite: TestSuite) {
        let preview = NotchClickElsewhereTests.Service()
        preview.showsCapturePreview = true
        preview.captureDismiss = nil
        preview.clickedElsewhere()
        suite.expect(preview.collapses == 0, "a detached preview never falls through to ordinary collapse")

        typealias Mixer = NotchVolumeFeedbackTests.AppVolumeMixer
        let saved = Mixer.shared
        defer { Mixer.shared = saved }
        let mixer = Mixer()
        Mixer.shared = mixer
        mixer.currentOutputDeviceUID = nil
        mixer.outputIsMonitorSpeakers = true
        let service = NotchVolumeFeedbackTests.Service()
        suite.expect(service.showVolume(-1) && service.notice?.level == 0
                     && service.notice?.symbol == "speaker.wave.2.fill" && service.notice?.accessibilityDetail == nil,
                     "monitor minimum remains unmuted while device discovery catches up")
        suite.expect(!service.showVolume(.nan, muted: true) && service.presented.count == 1,
                     "explicit mute cannot turn a missing reading into a valid level")
        suite.expect(service.showVolume(2, muted: true) && service.notice?.level == 0
                     && service.notice?.symbol == "speaker.slash.fill" && service.notice?.accessibilityDetail != nil,
                     "an explicit monitor mute overrides both clamping and the minimum-volume symbol")
        service.showsSystemFeedback = false
        suite.expect(!service.showVolume(0.75) && service.presented.count == 2,
                     "unavailable feedback leaves confirmation to the caller")
    }
}
