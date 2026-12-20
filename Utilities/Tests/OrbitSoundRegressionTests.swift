// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import CoreAudio
import Foundation

enum OrbitSoundRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Mic = MixerInputVolumeContract.MicMuteService
        let one = Mic.InputDevice(id: 1, uid: "one")
        let two = Mic.InputDevice(id: 2, uid: "two")
        let inputs: Set<Mic.InputDevice> = [one, two, .init(id: 3, uid: "two"), .init(id: 4, uid: "bad")]
        let start = Mic.ReleaseDiscovery(inputs: inputs, audioGeneration: 42, attempt: 0, unconfirmed: ["old"])
        let saved = ["\(kAudioDevicePropertyMute):0": 0.0]
        let controls = ["one": saved, "two": saved, "bad": ["invalid": 0.0]]
        let claims = Array(controls.keys)
        let first = start.retry(in: nil, claims: claims, controls: controls)
        suite.expect(first?.inputs == [one] && first?.audioGeneration == 42 && first?.attempt == 1
                     && first?.unconfirmed.isEmpty == true, "missing inventory retries only unique saved inputs")
        let partial = Mic.InputInventory(devices: [one], unresolvedIDs: [9])
        suite.expect(start.retry(in: partial, claims: claims, controls: controls) == nil,
                     "an unrelated unreadable input cannot start a retry")
        let second = first?.retry(in: partial, claims: claims, controls: controls)
        suite.expect(second?.inputs == [one] && second?.attempt == 2,
                     "partial discovery keeps the previously deferred identity")
        suite.expect(second?.retry(in: nil, claims: claims, controls: controls) == nil,
                     "a failed inventory cannot extend the retry limit")
        suite.expect(first?.retry(in: .init(), claims: claims, controls: controls) == nil,
                     "confirmed disconnect waits for notification")
        suite.expect(start.retry(in: .init(unresolvedIDs: [1]), claims: [], controls: controls) == nil,
                     "a lost claim cannot be retried")
        suite.expect(start.retry(in: .init(unresolvedIDs: [1]), claims: claims, controls: controls)?.inputs == [one],
                     "an unreadable claimed input starts discovery")

        let mixer = MixingAudioSource()
        let delay = BoostLookaheadLimiter.lookaheadFrames
        func feed(_ key: String, _ left: Float, _ right: Float) {
            let ring = AudioRingBuffer()
            ring.write(frames: [left, right], frameCount: 1, gain: 1)
            mixer.setBuffer(ring, forKey: key)
        }
        func render(_ count: Int) -> [Int16] {
            var result = [Int16](repeating: -1, count: count * 2 + 1)
            mixer.readFrames(into: &result, frameCount: count)
            suite.expect(result.removeLast() == -1, "the mixer respects the destination frame count")
            return result
        }
        feed("a", 0.5, -0.25)
        suite.expect(render(0).isEmpty && render(1) == [0, 0], "empty read preserves the first stereo sample")
        mixer.removeBuffer(forKey: "a")
        let tail = render(delay)
        suite.expect(tail.dropLast(2).allSatisfy { $0 == 0 } && tail.suffix(2) == [16383, -8191],
                     "removing the last lane still drains limiter history")
        feed("a", 0.125, 0.125)
        suite.expect(render(4100).dropFirst(2 * delay).prefix(2) == [4095, 4095],
                     "a large solo read grows the mix buffer")
        feed("b", 0.25, -0.5)
        feed("c", -0.125, 0.25)
        let block = render(4100)
        suite.expect(block.dropFirst(2 * delay).prefix(2) == [4095, -8191]
                     && block.dropFirst(2 * delay + 2).allSatisfy { $0 == 0 },
                     "a same-size multichannel read grows scratch independently and clears underruns")
    }
}
