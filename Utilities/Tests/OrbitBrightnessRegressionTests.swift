// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitBrightnessRegressionTests {
    static func run(_ suite: TestSuite) {
        var rechecks = BrightnessSupport.SystemRouteRechecks()
        func read(_ time: Double, _ identity: String?, _ answered: Bool) -> Double? {
            rechecks.record(online: [7], fingerprints: identity.map { [7: $0] } ?? [:],
                            responses: [7: answered], now: time)
        }
        suite.expect(read(0, "A", true) == nil, "successful system reads need no retry")
        suite.expect(read(1, nil, false) == 2 && read(2, "A", false) == 1,
                     "an incomplete identity keeps the original display deadline")
        suite.expect(read(3, "B", false) == nil && read(4, "B", true) == nil && read(5, "B", false) == 2,
                     "a replacement starts a fresh budget only after answering")

        let screen = CGRect(x: -1919, y: 27, width: 1919, height: 1079)
        let halves = ExtraBrightnessSupport.overlayFrames(for: screen)
        suite.expect(halves.count == 2 && halves[0].union(halves[1]) == screen && halves[0].maxY == halves[1].minY,
                     "the overlay covers an odd-height desktop at a negative origin without a seam")
        suite.expect(FanControlPolicy.telemetryReadings(expectedCount: 3, readings: [2000, nil, 3100]) == nil
                     && FanControlPolicy.menuBarValue(for: [1200, .nan, 1400]) == nil,
                     "a missing or invalid middle fan never shifts the positions of later readings")

        typealias Dock = BrightnessReconnectTests
        let saved = (Dock.online, Dock.system, Dock.inactive, Dock.asleep)
        defer { (Dock.online, Dock.system, Dock.inactive, Dock.asleep) = saved }
        Dock.online = [2: "1001:2002:3003", 3: "1001:2002:4004"]
        Dock.inactive = []
        Dock.system = [3: 0.75]
        Dock.asleep = []
        let service = Dock.Service()
        func scan() {
            service.rebuildGeneration += 1
            service.rebuild(generation: service.rebuildGeneration,
                            previousDisplays: service.displays, screenNames: [:])
            Dock.DispatchQueue.main.drain()
        }
        service.probes = [2: .replied(current: 40, maximum: 80)]
        scan()
        suite.expect(service.level(2) == 0.5 && service.level(3) == 0.75,
                     "a mixed dock reports both scales")
        service.setBrightness(0.25, for: 2)
        Dock.system[3] = 0
        Dock.asleep = [3]
        scan()
        suite.expect(service.level(2) == 0.25 && service.level(3) == 0.75,
                     "a queued write and a sleeping system panel both outlive the scan")
        service.workQueue.drain()
        Dock.DispatchQueue.main.drain()
        suite.expect(service.writes == ["ddc:2:20"], "only the queued monitor changes")
        service.setBrightness(0.9, for: 2)
        Dock.online[2] = "1001:2002:5005"
        scan()
        service.workQueue.drain()
        Dock.DispatchQueue.main.drain()
        suite.expect(service.level(2) == 0.5 && service.writes == ["ddc:2:20"],
                     "a replacement monitor never inherits the outgoing write")

        typealias Fans = FanControlHardwareContract
        let old = Fans.SMCClient.current
        defer { Fans.SMCClient.current = old }
        let state = Fans.State()
        Fans.SMCClient.current = state
        state.bytes["F1Md"] = state.bytes.removeValue(forKey: "F1md")
        state.values["F1Mx"] = nil
        let hardware = Fans.FanControlHardware()
        suite.expect((try? hardware?.readOnlySnapshot()) == nil && state.writes.isEmpty,
                     "incomplete control keys fail discovery without writes")
        suite.expect((try? hardware?.telemetrySnapshot())?.fans.count == 2,
                     "speed-only telemetry survives incomplete control keys")
        state.values["F1Mx"] = 5000
        suite.expect((try? hardware?.readOnlySnapshot())?.fans.last?.maximumRPM == 5000 && state.writes.isEmpty,
                     "a later discovery retries the entire fan set and accepts the alternate mode key")
    }
}
