// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitEditorsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Preview = ScreenshotCanvasSupportTests.ExpansionPreview
        // Moving either edge incident to a corner exposes its rounding.
        let card = CGRect(x: 20, y: 20, width: 80, height: 60)
        for mask in 0..<16 {
            let left = mask & 1 != 0, right = mask & 2 != 0
            let top = mask & 4 != 0, bottom = mask & 8 != 0
            let area = CGRect(x: left ? 10 : 20, y: top ? 10 : 20,
                              width: 80 + (left ? 10 : 0) + (right ? 10 : 0),
                              height: 60 + (top ? 10 : 0) + (bottom ? 10 : 0))
            let path = Preview.cardHole(card, in: area, cornerRadius: 8)
            for (x, horizontal) in [(20.25, left), (99.75, right)] {
                for (y, vertical) in [(20.25, top), (79.75, bottom)] {
                    suite.expect(path.contains(CGPoint(x: x, y: y)) == !(horizontal || vertical),
                                 "draft \(mask) preserves only untouched corners at \(x), \(y)")
                }
            }
        }

        typealias Host = MediaDialogHostContract
        Host.reset()
        defer { Host.reset() }
        let state = Host.DialogState()
        let dialogs = Host.Dialogs(workspace: state)
        let first = Host.NSSavePanel(), second = Host.NSSavePanel()
        var applied = [Int]()
        dialogs.pickFile(first) { applied.append(1) }
        let ticket = state.pendingDrop
        dialogs.pickFile(second) { applied.append(2) }
        suite.expect(ticket != nil && state.pendingDrop == ticket,
                     "a second request cannot supersede a queued modal picker")
        state.tool = .gifMaker
        Host.DispatchQueue.main.drain()
        suite.expect(applied.isEmpty && state.pendingDrop == nil && first.modalRuns == 1 && second.modalRuns == 0,
                     "a tool switch before presentation discards the first choice and releases the panel")
        dialogs.pickFile(second) { applied.append(2) }
        Host.DispatchQueue.main.drain()
        suite.expect(applied == [2] && second.modalRuns == 1,
                     "the new tool can choose a destination immediately after the stale modal returns")
    }
}
