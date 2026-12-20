// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import CoreGraphics

enum SourceHistoryTests {
    static func run(_ suite: TestSuite) {
        let request = WindowFocusHistory.Request(pid: 10, focusPID: 11)
        func history(_ windows: [CGWindowID]) -> SwitcherQuickCommitTests.HistoryFixture {
            let fixture = SwitcherQuickCommitTests.HistoryFixture()
            fixture.windowHistory = windows
            fixture.focusHistory.switched(to: 4, pid: 20, previous: 2, sourceRequest: request, now: 1)
            return fixture
        }

        let late = history([4, 2, 1, 3])
        late.confirmSwitchSource(3, replacing: 2, for: request)
        suite.expect(late.windows == [4, 3, 2, 1], "a late source moves up once, behind the target")
        let newer = history([3, 4, 2, 1])
        newer.confirmSwitchSource(3, replacing: 2, for: request)
        suite.expect(newer.windows == [3, 4, 2, 1], "confirmation cannot demote a newer use")
        suite.expect(newer.focusHistory.frontAppFocus(for: 20, now: 2).observedWindows == [4, 3, 2],
                     "the focus request resolves even when the recency list already ranked the source higher")

        let full = history((1...WindowUseOrder.limit).map(CGWindowID.init))
        let next = CGWindowID(WindowUseOrder.limit + 1)
        full.confirmSwitchSource(next, replacing: 2, for: request)
        suite.expect(full.windows.count == WindowUseOrder.limit && full.windows.prefix(3) == [1, next, 2]
                     && full.windows.last == next - 2, "only the oldest use falls off at capacity")

        let missing = history([4, 1])
        let revision = missing.focusHistory.revision
        missing.confirmSwitchSource(3, replacing: 2, for: request)
        suite.expect(missing.focusHistory.revision == revision && missing.windows == [4, 1],
                     "a vanished anchor leaves both histories untouched")
        let stale = history([4, 2])
        stale.confirmSwitchSource(3, replacing: 2, for: .init(pid: 10, focusPID: 11))
        suite.expect(stale.windows == [4, 2], "an unrelated request with identical PIDs cannot claim the anchor")
    }
}
