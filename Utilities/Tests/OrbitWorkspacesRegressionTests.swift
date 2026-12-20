// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

import AppKit

enum OrbitWorkspacesRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Screen = PointerDisplayLookupContract.Screen
        typealias Bridge = PointerDisplayLookupContract.Bridge
        let saved = (Screen.screens, Screen.main, Bridge.current)
        defer { (Screen.screens, Screen.main, Bridge.current) = saved }

        let frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        let point = NSPoint(x: 30, y: 80)
        Screen.screens = [Screen(2, frame, scale: 1)]
        Screen.main = Screen(3, frame, scale: 1)
        Bridge.current = nil
        suite.expect(Bridge.visibleSpace(near: point) == nil, "an unavailable topology supplies no destination")

        Bridge.current = Bridge.Topology(displays: [
            .init(displayID: 1, spaces: [11], fullscreenSpaces: [], currentSpace: 11),
            .init(displayID: 2, spaces: [22], fullscreenSpaces: [], currentSpace: nil),
            .init(displayID: 3, spaces: [33], fullscreenSpaces: [], currentSpace: 33)
        ])
        suite.expect(Bridge.visibleSpace(near: point) == nil, "a known display with no current Space stays unknown")
        suite.expect(Bridge.visibleSpace(near: NSPoint(x: -1, y: -1)) == 33, "outside the screens, use main")
        Screen.screens = [Screen(4, frame, scale: 1)]
        suite.expect(Bridge.visibleSpace(near: point) == 11, "an unmapped screen uses the first topology entry")
    }
}
