// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Cover mixer recovery and route transitions.

import Foundation

enum OrbitMixingRegressionTests {
    static func run(_ suite: TestSuite) {
        var recovery = MixerEngineRecovery()
        let first = MixerEngineRecovery.Configuration(objects: [7], outputDeviceUID: "speaker")
        let moved = MixerEngineRecovery.Configuration(objects: [7], outputDeviceUID: "usb")
        let replaced = MixerEngineRecovery.Configuration(objects: [8], outputDeviceUID: "usb")
        suite.expect(recovery.recordFailure("one", configuration: first)
                     && !recovery.recordFailure("one", configuration: first)
                     && !recovery.recordFailure("one", configuration: first),
                     "repeat failures leave the original route suspended")
        suite.expect(recovery.allowsBuild("two", configuration: first)
                     && recovery.recordFailure("one", configuration: moved)
                     && recovery.recordFailure("one", configuration: replaced)
                     && recovery.recordFailure("one", configuration: first),
                     "other apps, device moves, source changes and returns each get a retry")

        let choices = [" usb ", "offline", "speaker", "usb", "screen", "speaker"]
        let available: Set<String> = ["usb", "speaker", "screen"]
        for (current, expected) in [("usb", "speaker"), ("speaker", "screen"), ("screen", "usb")] {
            suite.expect(MixerRoutingSupport.nextSelectedOutputDeviceUID(
                currentUID: current, selectedUIDs: choices, availableUIDs: available) == expected,
                "cycling skips duplicates and missing devices after \(current)")
        }
        let priority = MixerRoutingSupport.initialPriorityList(
            availableUIDs: choices, currentUID: "screen",
            tier: { $0 == "speaker" ? .builtIn : $0 == "offline" ? .virtual : .hardware })
        suite.expect(priority == ["screen", "speaker", "usb", "offline"], "a current device leads stable tiers")

        let receiver = "11000000-1111-2222-3333-444444444444"
        let a = receiver + "-1-Audio", b = receiver + "-2-Audio", c = receiver + "-3-Audio"
        let saved = [a, "speaker", b, c]
        let names = [a: "Desk", b: "Hall"]
        suite.expect(MixerRoutingSupport.rebindingAirPlayOutputs(
            saved, connected: [(c, "Desk", true)], storedNames: names) == [c, "speaker", b],
            "a renamed session cannot consume the live speaker's priority slot")
        suite.expect(MixerRoutingSupport.rebindingAirPlayOutputs(
            saved, connected: [(c, "Desk", true), (b, "", false)], storedNames: names) == saved,
            "even an unnamed non-AirPlay collision prevents session rebinding")

        var order = MixerAppArrangement(rawValue: #"{"order":["a","hidden","b","c"],"pinned":["b","x"]}"#)
        order.move("c", to: "a", after: false, visibleIDs: ["a","a","b","c"])
        suite.expect(order.order == ["c","hidden","b","a"], "moving a row preserves hidden and pinned slots")
        let rows: [String?] = [nil,"x","c","y","b","a","c",nil]
        suite.expect(order.ordered(rows, identity: { $0 }) == ["b","x","c","c","a",nil,"y",nil],
                     "anonymous and repeated rows stay stable within each rank")

        let ring = AudioRingBuffer(capacityFrames: 4, startingFramePosition: 3)
        let input: [Float] = [1, 2, 9, 3, 4, 9, 5, 6, 9, 7, 8, 9]
        ring.write(frames: input, frameCount: 3, channels: 3, gain: 1)
        var samples = [Float](repeating: -1, count: 10)
        suite.expect(ring.read(into: &samples, frameCount: 2) == 2 && Array(samples.prefix(4)) == [1,2,3,4],
                     "a wrapped read keeps the first stereo pair from each wide frame")
        ring.write(frames: [6,6,6,6], frameCount: 4, channels: 1, gain: 0.25)
        suite.expect(ring.read(into: &samples, frameCount: 5) == 4 && samples == [5,6,6,6,4.5,4.5,3,3,0,0],
                     "a partial mono write ramps over accepted frames and a short read silences the tail")

        let feed = AudioRingBuffer(sampleRate: 22_050, capacityFrames: 16)
        let resampler = LinearResampler(buffer: feed)
        feed.write(frames: [0,2,4,6,8,10], frameCount: 6, channels: 1, gain: 1)
        resampler.read(into: &samples, frameCount: 3)
        resampler.read(into: &samples, frameCount: 5)
        suite.expect(samples == [3,3,4,4,5,5,6,6,7,7], "a fractional resampling phase survives odd block boundaries")
        suite.expect(MusicLaunchSupport.shouldBlockLaunch(now: 3, lastTriggerAt: 1, secondsSinceUserGesture: .infinity)
                     && !MusicLaunchSupport.shouldBlockLaunch(now: 3, lastTriggerAt: 1, secondsSinceUserGesture: 2),
                     "a simultaneous gesture wins at the media key deadline")
    }
}
