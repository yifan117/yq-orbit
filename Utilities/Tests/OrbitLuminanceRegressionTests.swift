// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

enum OrbitLuminanceRegressionTests {
    static func run(_ suite: TestSuite) {
        var keys = BrightnessSupport.BrightnessKeyOwnership()
        func key(_ delta: Double, down: Bool = true, repeated: Bool = false,
                 option: Bool = false, shift: Bool = false, command: Bool = false) -> BrightnessSupport.BrightnessKeyOwner {
            keys.owner(of: .init(delta: delta, isKeyDown: down, isRepeat: repeated),
                       option: option, shift: shift, commandOrControl: command)
        }
        suite.expect(key(1, option: true, shift: true) == .app(delta: 0.25)
                     && key(-1, option: true, shift: true, command: true) == .system,
                     "opposite keys can start fine and system presses together")
        suite.expect(key(1, repeated: true, command: true) == .app(delta: 0.25)
                     && key(-1, repeated: true) == .system && key(-1, down: false) == .system,
                     "releasing the system key leaves the fine step intact despite modifier changes")
        suite.expect(key(1, down: false, repeated: true) == .app(delta: 0.25)
                     && key(1, repeated: true) == .system,
                     "a release marked as a repeat still clears the owner")
        suite.expect(key(-1, shift: true) == .app(delta: -1) && key(-1, option: true) == .system
                     && key(-1, down: false) == .system,
                     "a new Option press supersedes a missed Shift release")

        typealias Candidate = (id: UInt32, name: String)
        let panel: Candidate = (3, "Panel")
        let twin: Candidate = (4, "panel (HDMI)")
        func match(_ device: String, _ dock: [Candidate]) -> UInt32? {
            BrightnessSupport.displayForAudioOutput(deviceName: device, candidates: dock)
        }
        let output = " PANEL Audio (HDMI)\n"
        suite.expect(match(output, [panel]) == 3 && match("panel", [(3, output)]) == 3,
                     "port and audio labels normalise in order on either side of a match")
        suite.expect(match(output, [panel, (8, "Other"), twin]) == nil && match(output, [twin, panel]) == nil,
                     "a second matching display rules out the first in either order")
        suite.expect(match("Display Audio", [(4, "Display")]) == nil
                     && match("HDMI (DisplayPort)", [(5, "HDMI")]) == nil,
                     "removing port and audio labels cannot make a generic name unique")
        suite.expect(match("Panel Audio Audio", [panel]) == nil && match("Panel (HDMI) Audio", [panel]) == nil,
                     "one pass over suffixes preserves product text that would be lost by recursive stripping")
    }
}
