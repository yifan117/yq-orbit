// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitMixerRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Routing = MixerRoutingSupport
        func needsTap(_ selected: String?, target: String? = "usb", volume: Double = 1,
                      connected: Bool = true, system: String = "usb") -> Bool {
            Routing.requiresEngine(hasAudioObjects: connected, volume: volume,
                                   selectedOutputDeviceUID: selected, targetOutputDeviceUID: target,
                                   defaultOutputDeviceUID: system, universalOutputRouteUID: "usb")
        }
        suite.expect(!needsTap("usb", volume: 0, connected: false) && !needsTap(nil, target: nil, volume: 0.5),
                     "even non-unity gain needs audio objects and a target")
        suite.expect(needsTap(nil) && !needsTap(nil, system: "other") && needsTap("usb", system: "other"),
                     "only the universal choice depends on the system default")
        suite.expect(!needsTap("absent", volume: 1.002) && needsTap("absent", volume: 1.003),
                     "a missed explicit route blocks universal fallback at unity but cannot suppress gain")

        suite.expect(!needsTap(nil, target: "other", system: "other") && !needsTap(nil, target: "other"),
                     "a universal route must match both the selected target and system output")

        let saved = ["a", "virtual", "b"]
        var probes: [String] = []
        func insert(_ raw: String, current: Bool = false) -> [String] {
            Routing.placingNewPriorityDevice(raw, in: saved, isCurrent: current) { uid in
                probes.append(uid)
                return uid.hasPrefix("virtual") ? .virtual : .hardware
            }
        }
        suite.expect(insert(" b ", current: true) == saved && insert("\n") == saved
                     && insert(" virtual2 ", current: true) == ["virtual2"] + saved && probes.isEmpty,
                     "known, invalid and active devices never require tier queries")
        suite.expect(insert("virtual2") == saved + ["virtual2"] && probes == ["virtual2"],
                     "a new virtual device goes last without inspecting the existing list")
        probes.removeAll()
        suite.expect(insert("usb") == ["a", "usb", "virtual", "b"] && probes == ["usb", "a", "virtual"],
                     "hardware joins before the first virtual device without reranking saved entries")
    }
}
