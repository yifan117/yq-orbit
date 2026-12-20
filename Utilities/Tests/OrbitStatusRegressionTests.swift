// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20 for menu panel regressions.

enum OrbitStatusRegressionTests {
    static func run(_ suite: TestSuite) {
        var layout = MixerAppArrangement(rawValue: #"{"order":["A","B","C","D"],"pinned":["A"]}"#)
        let before = layout
        layout.move("B", to: "A", after: false, visibleIDs: ["A", "B", "D"])
        layout.move("C", to: "D", after: true, visibleIDs: ["A", "B", "D"])
        suite.expect(layout == before, "pin boundaries and disappearing drag sources reject drops")
        layout.move("D", to: "B", after: false, visibleIDs: ["A", "B", "D"])
        suite.expect(layout.order == ["A", "D", "C", "B"], "hidden apps keep their slots on drop")
        suite.expect(MixerRoutingSupport.inputPercentText(forVolume: 0.003) == "<1%"
                     && MixerRoutingSupport.inputPercentText(forVolume: 0) == "0%",
                     "a quiet microphone stays distinct from zero gain")
        for visible: Set<UInt64>? in [nil, []] {
            suite.expect(!StatusItemAnchorSupport.handbackWouldSwitchDesktop(windowSpaces: [[2]], visibleSpaces: visible),
                         "without a visible desktop the panel permits handback")
        }
    }
}
