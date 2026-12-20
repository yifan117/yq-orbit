// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026. Check hidden-app restoration at completion.

enum OrbitInventoryRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Close = SwitcherWindowCloseTests
        defer { Close.reset() }
        for replaced in [false, true] {
            Close.reset()
            Close.hidden = true
            Close.Bridge.parked = false
            Close.windowPublished = false
            Close.remoteAvailable = false
            var replies: [Bool] = []
            Close.Activator.closeWindowIncludingHiddenState(Close.item(isHidden: true)) { result in
                suite.expect(Close.Workspace.shared.notificationCenter.observers.isEmpty,
                             "the activation observer is gone before completion")
                suite.expect(Close.hidden == !replaced, "only the original process can be hidden before completion")
                replies.append(result)
            }
            guard let request = Close.Activator.pendingWindowClose else {
                suite.expect(false, "an unresolved hidden window waits for its app to be revealed")
                continue
            }
            suite.expect(!Close.hidden && replies.isEmpty, "the reveal precedes any close result")
            if replaced { Close.instance += 1 }
            request.cancel()
            request.finish(success: true)
            Close.Clock.advance(to: 5)
            suite.expect(replies == [false] && Close.events.filter { $0 == "hide" }.count == (replaced ? 0 : 1),
                         "retry and duplicate completion cannot hide twice or reclaim a reused PID")
        }
    }
}
