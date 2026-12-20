// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import CoreGraphics
import Foundation

enum OrbitArrangeRegressionTests {
    static func run(_ suite: TestSuite) {
        let ids: [CGWindowID?] = [4, nil, 1, 4, 7, nil, 2]
        suite.expect(DockClickSupport.restoreSequence(ids: ids, frontToBack: [4, 2, 4, 1]) == [1, 4, 5, 2, 6, 0],
                     "The first stack occurrence controls restore depth and anonymous windows keep their slots")
        suite.expect(DockClickSupport.cycleCandidateIndices(windowIDs: ids, onScreenFrontToBack: [4, 2, 4, 1])
                     == [0, 3, 6, 2], "Cycling preserves repeated AX entries without duplicating server rows")
        let before = DockTilePairing(tile: "B", pid: 7, launchTime: 1)
        let processes = [DockAppInstance(pid: 7, launchTime: 2), DockAppInstance(pid: 9, launchTime: nil)]
        suite.expect(DockClickSupport.pairTiles(["A", "B"], instances: processes, previous: [before],
                                                complete: false).isEmpty,
                     "A partial tile scan cannot reassign a restarted process")
        suite.expect(DockPreviewSupport.adjacentWindowID(selectedWindowID: 6, windowIDs: [2, 4, 6], offset: -3) == 6,
                     "A complete backward traversal lands on the selected card")
        suite.expect(DockPreviewSupport.availability(enabled: true, hasAccessibility: false,
                                                    hasScreenRecording: false, preferences: nil)
                     .blockedReason == .missingAccessibility, "Preview permissions are reported in request order")

        let app = NSObject()
        let element = NSObject()
        let key = WindowLayoutWindowKey(processID: 43, processLaunchTime: 10, windowID: 8,
                                        application: app, element: element)
        var active = WindowLayoutActiveWindows()
        active.insert(processID: 43, windowID: 7, processLaunchTime: 11)
        active.insert(processID: 43, windowID: 8, processLaunchTime: nil)
        suite.expect(!active.contains(key), "An unknown start for a sibling never erases evidence of PID reuse")
        var history = WindowLayoutHistory()
        func frame(_ x: CGFloat) -> WindowLayoutFrame {
            WindowLayoutFrame(origin: CGPoint(x: x, y: 20), size: CGSize(width: 640, height: 480))
        }
        for x in [0, 50, 99, 101, 100] { history.record(frame(CGFloat(x)), for: key) }
        suite.expect(history.popPrevious(for: key, current: frame(100)) == frame(50),
                     "Undo consumes all equivalent frames at the top of a run")
        history.discardLatest(for: key)
        suite.expect(history.isEmpty, "Discarding the last undo entry releases its key")

        var split = WindowEdgeSnapLayout.standard
        split.setPartCount(4, for: .right)
        split.setPartCount(4, for: .topLeft)
        suite.expect(split.action(for: .right, along: 0.5) == .lowerMiddleQuarter
                     && split.actions(for: .topLeft) == [.topLeft],
                     "A split side counts from the top and leaves corners unsplit")
        suite.expect(SpacesOrderSupport.step(wanted: true, current: .on, marker: "absent",
                                             dockRuns: .fixed) == .hold(marker: "absent"),
                     "Renewing an interrupted hold preserves an originally absent preference")
        suite.expect(SpacesOrderSupport.step(wanted: false, current: .absent, marker: "absent",
                                             dockRuns: .fixed) == .restart,
                     "A recovered preference still needs a restart while the Dock runs fixed order")
        suite.expect(SpacesOrderSupport.RestartJournal(encoded: "24 fixed on unexpected") == nil,
                     "The entire Spaces journal is rejected if its last write is invalid")
    }
}
