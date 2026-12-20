// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AVFoundation

enum OrbitIngestRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Setup = RecorderPreparationTests
        let store = Setup.RecorderTakeStore.shared
        let savedState = Setup.Permissions.microphoneState
        let savedMessages = Setup.QuickToolHUD.messages
        let made = store.made
        let deleted = store.deleted
        defer {
            Setup.Permissions.microphoneState = savedState
            Setup.QuickToolHUD.messages = savedMessages
            store.made = made
            store.deleted = deleted
        }

        Setup.Permissions.microphoneState = .undetermined
        let service = Setup.Service()
        service.recordAudio(systemAudio: true, microphone: true)
        guard let reply = Setup.Permissions.microphoneReplies.popLast() else {
            suite.expect(false, "request microphone access before allocating a take")
            return
        }
        let request = service.pendingStartGeneration
        Setup.Permissions.microphoneState = .granted
        reply(true)
        suite.expect(!service.isAwaitingMicrophone && service.isPreparingRecording
                     && service.pendingStartGeneration != request && service.isPendingAudioStart,
                     "grant rechecks admission and reserves a new generation")
        suite.expect(store.made.last?.videoURL.pathExtension == "mov",
                     "both audio sources survive the permission prompt")
        guard let stale = Setup.RecorderWriter.replies.popLast() else {
            suite.expect(false, "permission grant prepares a writer")
            return
        }
        _ = service.stopOrCancelActiveCapture()
        service.recordAudio(systemAudio: true, microphone: false)
        let writer = Setup.RecorderWriter()
        stale(writer)
        suite.expect(writer.cancelled && service.isPreparingRecording && service.isPendingAudioStart
                     && store.deleted.last == store.made.dropLast().last
                     && service.pendingAudioWork.wait(timeout: .now()) == .timedOut,
                     "stale completion cleans only its take and leaves replacement work pending")
        Setup.RecorderWriter.replies.popLast()?(nil)
        suite.expect(!service.hasActiveCapture && !service.isPendingAudioStart && service.starts == 0
                     && store.deleted.last == store.made.last && Setup.QuickToolHUD.messages == savedMessages + 1
                     && service.pendingAudioWork.wait(timeout: .now()) == .success,
                     "replacement failure drains both reservations and reports once")

        let done = DispatchSemaphore(value: 0)
        Task.detached {
            defer { done.signal() }
            do { try await checkWaveform(suite) }
            catch { suite.expect(false, "synthetic stereo fixture failed with \(error)") }
        }
        suite.expect(done.wait(timeout: .now() + 10) == .success, "waveform reader finishes")
    }

    private static func checkWaveform(_ suite: TestSuite) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 2),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800),
              let channels = pcm.floatChannelData else {
            suite.expect(false, "allocate stereo PCM")
            return
        }
        pcm.frameLength = 800
        for i in 0..<800 {
            channels[0][i] = i == 199 ? -0.5 : 0
            channels[1][i] = i == 200 ? -0.75 : (i == 799 ? 1.25 : 0)
        }
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        try AVAudioFile(forWriting: url, settings: settings).write(from: pcm)
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            suite.expect(false, "read synthetic audio track")
            return
        }
        func peaks(_ duration: Double, _ count: Int) -> [Float] {
            RecorderAudioWaveform.load(asset: asset, track: track, duration: duration, count: count)
        }
        suite.expect(peaks(0.1, 4) == [0.5, 0.75, 0, 1],
                     "timeline bins include either channel, preserve silence and clamp loud samples")
        suite.expect(peaks(0.05, 2) == [0.5, 1], "late frames accumulate in the final bin")
        suite.expect(peaks(0, 2).isEmpty && peaks(1, 0).isEmpty, "empty waveform requests return no bins")
    }
}
