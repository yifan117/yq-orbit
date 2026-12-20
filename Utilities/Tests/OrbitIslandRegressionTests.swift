// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import AppKit

enum OrbitIslandRegressionTests {
    private final class HeldWindow: NSWindow, NotchWaveHold {
        var holdsWave = true
        override var isVisible: Bool { false }
        override var occlusionState: NSWindow.OcclusionState { [] }
    }

    static func run(_ suite: TestSuite) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        let sunday = Date(timeIntervalSince1970: 3 * 86400)
        let days = [0, 1, 2, 8].map { AgentBucket(start: sunday.addingTimeInterval(Double($0) * 86400)) }
        let columns = NotchAgentHeatmap.columns(days, calendar: calendar)
        suite.expect(columns.map(\.count) == [7, 7, 7], "Monday begins a new column even after missing days")
        suite.expect(columns.flatMap { $0.compactMap { $0?.start } } == days.map(\.start),
                     "the partial week at the start keeps its Sunday")
        suite.expect(columns.first?[6] == days.first && columns.last?[0] == days.last,
                     "weekday positions respect Monday as the first weekday")
        suite.expect(NotchAgentHeatmap.width(height: 85, days: days, calendar: calendar) == 35,
                     "three weeks reserve three ten-point cells and two gaps")
        suite.expect(NotchAgentHeatmap.columns([], calendar: calendar).isEmpty,
                     "an empty history does not draw a phantom week")
        calendar.firstWeekday = 1
        suite.expect(NotchAgentHeatmap.columns(Array(days.prefix(3)), calendar: calendar).count == 1,
                     "Sunday through Tuesday share a week in a Sunday-first calendar")

        MainActor.assumeIsolated { checkWaves(suite) }
    }

    @MainActor private static func checkWaves(_ suite: TestSuite) {
        _ = NSApplication.shared
        let container = NSView(frame: .zero)
        let group = NSView(frame: .zero)
        container.addSubview(group)
        for (index, parent) in [group, container].enumerated() {
            let view = NotchEqualizerView(frame: .zero)
            parent.addSubview(view)
            view.configure(animates: true, bars: index + 1, barWidth: CGFloat(index + 2),
                           height: 12, tint: .white, levels: [1])
        }
        suite.expect(container.collectEqualizerHeights() == [[2], [3, 3]],
                     "unattached waves return resting dots in depth-first order")
        container.adoptEqualizerHeights([[8]])
        container.releaseEqualizerPose()
        suite.expect(container.collectEqualizerHeights() == [[2], [3, 3]],
                     "a partial transfer to hidden views leaves the resting pose intact")

        let window = HeldWindow(contentRect: CGRect(x: 0, y: 0, width: 60, height: 30),
                                styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer { window.contentView = nil }
        suite.expect(container.collectEqualizerHeights() == [[12], [12, 12]],
                     "live readings are retained while a display handoff hides its window")
        container.adoptEqualizerHeights([[7], [6, 5]])
        container.refreshEqualizerMotion()
        suite.expect(container.collectEqualizerHeights() == [[7], [6, 5]],
                     "a pinned pose takes priority over the latest live levels")
        container.releaseEqualizerPose()
        container.refreshEqualizerMotion()
        suite.expect(container.collectEqualizerHeights() == [[12], [12, 12]],
                     "releasing a pose restores live levels on the next refresh")
        window.holdsWave = false
        container.refreshEqualizerMotion()
        suite.expect(container.collectEqualizerHeights() == [[2], [3, 3]],
                     "a hidden window returns to dots when the handoff ends")
    }
}
