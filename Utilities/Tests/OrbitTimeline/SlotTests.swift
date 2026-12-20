// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitTimelineSlotTests {
    static func run(_ suite: TestSuite) {
        typealias Zoom = RecorderTimeline.ZoomSegment
        let occupied = [Zoom(start: 5, end: 6, amount: 2), Zoom(start: 2, end: 4, amount: 2),
                        Zoom(start: 1, end: 2, amount: 2), Zoom(start: 2.5, end: 3, amount: 2)]
        for time in [1.0, 1.5, 2, 4] {
            let slot = RecorderTimeline.slotForNewSegment(at: time, existing: occupied, duration: 9)
            suite.expect(slot?.start == 4 && slot?.end == 5,
                         "a touching, nested cluster pushes the cursor to its far edge at \(time)")
        }
        let minimum = RecorderTimeline.minimumSegment
        suite.expect(RecorderTimeline.slotForNewSegment(at: 0, existing: [], duration: minimum) == nil,
                     "a recording exactly one minimum segment long is ineligible")
        let gap = RecorderTimeline.slotForNewSegment(at: -1, existing: [
            Zoom(start: minimum, end: 1, amount: 2)], duration: 10)
        suite.expect(gap?.start == 0 && gap?.end == minimum, "an exact minimum gap is usable")
        suite.expect(RecorderTimeline.slotForNewSegment(at: 0.75, existing: occupied, duration: 9) == nil,
                     "a short first gap refuses insertion without skipping to a later gap")
        let tail = RecorderTimeline.slotForNewSegment(at: 6, existing: occupied, duration: 9)
        suite.expect(tail?.start == 6 && tail?.end == 8, "a free tail uses the default length")
    }
}
