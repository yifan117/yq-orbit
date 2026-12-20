// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import AVFoundation

enum OrbitTapsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Audio = RecorderSystemAudioTrustTests
        let engine = RecorderCaptureEngine()
        let session = Audio.Session(tap: Audio.Tap(hearsOneApp: false), trusted: true)
        let sample = Audio.audio(at: .zero, sound: true)
        session.captureEngine(engine, didOutput: sample, of: .microphone)
        session.captureEngine(engine, didOutput: sample, of: .video)
        suite.expect(!session.streamHeard.value && session.written == [.microphone, .video],
                     "The trusted tap only monitors and suppresses system audio")
        session.captureEngine(engine, didOutput: sample, of: .systemAudio)
        suite.expect(session.streamHeardSinceTap.value && session.written.count == 2,
                     "A suppressed stream still contributes sound evidence")
        session.tapReaderLost.raise()
        session.captureEngine(engine, didOutput: Audio.audio(at: .zero, sound: false), of: .systemAudio)
        suite.expect(session.written == [.microphone, .video, .systemAudio],
                     "Reader loss resumes stream writes immediately, even during silence")
    }
}
