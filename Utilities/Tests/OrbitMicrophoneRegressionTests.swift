// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Exercise mute decisions with the isolated mixer fixture.

import CoreAudio
import Foundation

enum OrbitMicrophoneRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Retry = MicMuteSupport.Retry
        var retry: Retry?
        for (index, delay) in [0.25, 0.25, 0.25, 0.5, 1, 2, 4, 8, 16, 30, 30].enumerated() {
            let now = Double(index * 40)
            let next = Retry(reason: .unconfirmed, smallGain: index == 0, idleVirtual: false,
                             previous: retry, now: now)
            suite.expect(next.deadline == now + delay && next.attempts == min(index + 1, 10),
                         "each refusal advances the same control's backoff up to its cap")
            suite.expect(next.scheduledDeadline == (index < 9 ? now + delay : nil),
                         "the tenth refusal ends timed retries")
            suite.expect(next.defers(0.5, idle: false, now: now) == (index >= 2)
                         && !next.defers(0.5, idle: false, now: now + delay),
                         "callbacks may retry at the deadline, or during the initial burst")
            retry = next
        }
        let settling = retry?.observingZero(now: 401)
        suite.expect(settling?.scheduledDeadline == 401.25 && settling?.observingZero(now: 401.25) == nil,
                     "the first small gain still requires stable zero after later refusals")
        suite.expect(settling?.defers(0.5, idle: false, now: 401.1) == false
                     && settling?.observingOpen().defers(0.5, idle: false, now: 401.1) == true,
                     "a genuine opening interrupts the settling interval")
        suite.expect(MicMuteSupport.restoreTargets(recorded: ["b", "a"], present: ["a", "a", "c", "b"]) == ["a", "a", "b"]
                     && MicMuteSupport.absentClaims(recorded: ["b", "a", "b"], present: ["a"]) == ["b", "b"],
                     "claim selection preserves the source order and multiplicity")

        typealias Fixture = MixerInputVolumeContract
        typealias HAL = Fixture.HAL
        HAL.reset()
        defer { HAL.reset() }
        HAL.streamChannels[10] = [1, 2]
        let left = HAL.key(10, 1)
        let middle = HAL.key(10, 2, kAudioDevicePropertyMute)
        let right = HAL.key(10, 3)
        HAL.levels = [left: 0, right: 0]
        HAL.muteElements[middle] = 1
        let closed = Fixture.MicMuteService.inputControls(10, readSwitch: true)
        suite.expect(closed.isSilenced && closed.mutedElements == [2] && closed.silentGains.count == 2,
                     "a switch can cover a channel with no gain across multiple buffers")
        HAL.muteElements[middle] = 0
        let opened = Fixture.MicMuteService.inputControls(10, readSwitch: true)
        suite.expect(!opened.isSilenced && opened.opened(since: closed),
                     "the uncovered channel supplies evidence when its switch opens")
        HAL.readFails.insert(middle)
        let unknown = Fixture.MicMuteService.inputControls(10, readSwitch: true)
        suite.expect(!unknown.isSilenced && !unknown.opened(since: closed),
                     "a lost switch cannot prove either silence or a call opening")
        HAL.readFails = []
        HAL.levels[left] = 0.25
        HAL.levels[right] = 0.75
        HAL.devices = [10, 11, 12]
        HAL.uids[12] = "Orbit Utilities Recorder"
        HAL.levels[HAL.key(11)] = 0
        HAL.levels[HAL.key(12)] = 0.875
        let original = HAL.levels
        let service = Fixture.MicMuteService.shared
        service.setMuted(true)
        Fixture.DispatchQueue.drain()
        suite.expect(service.isMuted && HAL.levels[left] == 0 && HAL.levels[right] == 0
                     && HAL.muteElements[middle] == 1, "all three input channels close")
        HAL.levels[left] = 0.5
        service.setMuted(true)
        Fixture.DispatchQueue.drain()
        service.setMuted(false)
        Fixture.DispatchQueue.drain()
        suite.expect(!service.isMuted && HAL.levels == original && HAL.muteElements[middle] == 0
                     && HAL.writes.allSatisfy { $0.d == 10 },
                     "reapplying keeps the original gains and never writes to quiet or private devices")
    }
}
