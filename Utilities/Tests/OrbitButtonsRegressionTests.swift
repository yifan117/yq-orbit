// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitButtonsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Players = NowPlayingOpenContract
        let saved = (Players.running, Players.owners, Players.ownerLookups)
        defer { (Players.running, Players.owners, Players.ownerLookups) = saved }
        let app = Players.App(pid: 41)
        let helper = Players.App(pid: 43, bundleIdentifier: "example.helper", activationPolicy: .accessory)
        Players.running = [app, helper]
        Players.owners = [43: 41]
        Players.ownerLookups = []
        func resolve(_ identifier: String?, _ pid: Int32?) -> Players.App? {
            Players.Application.playerApplication(bundleIdentifier: identifier, pid: pid)
        }
        suite.expect(resolve(app.bundleIdentifier, 43) === app && Players.ownerLookups.isEmpty,
                     "an exact regular bundle match wins without walking helper ownership")
        suite.expect(resolve(helper.bundleIdentifier, nil) === helper && Players.ownerLookups.isEmpty,
                     "a helper without a reading PID cannot identify an owner")
        suite.expect(resolve(nil, 43)?.processIdentifier == 41 && Players.ownerLookups == [43],
                     "a PID-only reading follows its own helper to the regular app")
        suite.expect(resolve(nil, nil) == nil && resolve(nil, 99) == nil,
                     "absent and vanished players stay unresolved")

        typealias Picker = RadialFilePickerTests
        Picker.reset()
        defer { Picker.reset() }
        let editor = Picker.Editor(state: Picker.ItemState(RadialMenuItem(kind: .file, payload: "/first")))
        Picker.NSApp.keyWindow = nil
        Picker.Panel.modalResponse = .OK
        editor.choose(applications: false)
        suite.expect(Picker.Panel.current?.ranModal == true && editor.item.payload == "/first"
                     && Picker.RadialMenuIconStore.invalidated.isEmpty,
                     "a modal file confirmation without a URL preserves the cached icon")
        Picker.Panel.modalURL = URL(fileURLWithPath: "/second")
        editor.choose(applications: false)
        suite.expect(editor.item.payload == "/second" && Picker.RadialMenuIconStore.invalidated == ["/first"],
                     "the next confirmed modal choice replaces the original file exactly once")
    }
}
