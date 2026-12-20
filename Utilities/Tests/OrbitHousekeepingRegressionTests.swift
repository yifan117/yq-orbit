// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitHousekeepingRegressionTests {
    static func run(_ suite: TestSuite) {
        func allowed(_ power: Bool?, _ display: Bool?, _ entries: [[String: Any]]?) -> Bool {
            KeepAwakeAutomationSupport.lidSleepIsAllowed(systemAllowsSleep: true,
                externalDisplayConnected: display, connectedToPower: power, assertions: entries)
        }
        suite.expect(!allowed(nil, nil, []) && !allowed(true, nil, []) && !allowed(nil, true, []),
                     "inconclusive dock status cannot authorise lid sleep")
        suite.expect(allowed(false, nil, []) && allowed(nil, false, []) && !allowed(false, nil, nil),
                     "either negative resolves docking, but a missing assertion sample still blocks")
        let released: [String: Any] = ["ProcessingHotPlug": true, "AssertLevel": 0]
        let idle: [String: Any] = ["AssertType": "PreventUserIdleSystemSleep", "AppliesOnLidClose": true]
        suite.expect(allowed(false, true, [released, idle]), "released and idle-only assertions are harmless")
        for type in ["UserIsActive", "DisplayWake", "PreventSystemSleep"] {
            suite.expect(!allowed(false, true, [idle, released, ["AssertType": type, "ProcessingHotPlug": true]]),
                         "hotplug without a level still blocks \(type) even after benign entries")
        }
        suite.expect(!allowed(nil, false, [["AppliesOnLidClose": true, "AssertLevel": "0"]]),
                     "unknown assertion type with malformed level cannot prove release")
    }
}
