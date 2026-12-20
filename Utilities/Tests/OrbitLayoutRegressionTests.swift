// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ Software Solutions added these regression checks on 2026-12-20.

import ApplicationServices
import CoreGraphics
import Foundation

enum OrbitLayoutRegressionTests {
    static func run(_ suite: TestSuite) {
        let square = CGRect(x: -450, y: 20, width: 300, height: 300)
        for point in [CGPoint(x: -300, y: 170), CGPoint(x: -350, y: 120)] {
            suite.expect(WindowGestureSupport.resizeEdges(at: point, in: square) == .left,
                         "a diagonal tie in the centre third favours the left edge")
        }
        let clamped = WindowGestureSupport.resizedFrame(
            from: square, pointerStart: square.origin, pointerNow: CGPoint(x: 20, y: 420),
            edges: [.left, .top])
        suite.expect(clamped == CGRect(x: -270, y: 240, width: 120, height: 80),
                     "minimum size preserves both far edges on a negative-origin display")

        var hold = WindowDirectionalModifierHold(expected: [.command, .option])
        let chord: GlobalShortcutModifiers = [.command, .option]
        let began = hold.update(chord)
        let first = hold.ownership
        let cancelled = hold.update(chord.union(.shift))
        let blocked = hold.update(chord)
        _ = hold.update([])
        let resumed = hold.update(chord)
        suite.expect(began == .begin && cancelled == .cancel && blocked == .none
                     && resumed == .begin && hold.ownership != first,
                     "a cancelled hold needs a full release and fresh ownership")
        suite.expect(WindowGestureSupport.modifiers(from: "+option++shift+") == .option
                     && WindowDirectionalTrigger(storageValue: "modifiers:option++command") == nil,
                     "only the move preference tolerates empty modifier fields")

        let layout = WindowEdgeSnapLayout(storageValue:
            "left=topHalf+bottomHalf,left=leftThird++rightThird,topLeft=topHalf+bottomHalf")
        suite.expect(layout.storageValue == "left=topHalf+bottomHalf"
                     && layout.action(for: .left, along: 0.5) == .bottomHalf,
                     "bad duplicate assignments and split corners leave the last valid edge intact")

        var trail = WindowEdgeSnapPointerTrail()
        for i in 0...WindowEdgeSnapPointerTrail.capacity {
            trail.append(CGPoint(x: i, y: 0), at: 1)
        }
        suite.expect(trail.velocity(at: 1).dx == CGFloat(WindowEdgeSnapPointerTrail.capacity - 1) / 0.02,
                     "a burst at one timestamp retains only the newest samples")
        trail.append(.zero, at: 0)
        suite.expect(trail.velocity(at: 0) == .zero, "a reversed clock starts a new trail")

        let strip = CGRect(x: -225, y: 25, width: 75, height: 80)
        let reserved = WindowStageManagerSupport.adjustedFrame(
            visibleFrame: square, screenFrame: square, enabled: true, stageManagerEnabled: true,
            autoHide: false, dockPosition: "left",
            stripFrames: [strip, strip.offsetBy(dx: -24, dy: 0), strip.offsetBy(dx: -25, dy: 0)])
        suite.expect(reserved.minX == square.minX && reserved.maxX == -257,
                     "the furthest eligible right strip sets the boundary at the 24 point limit")

        suite.expect(SpaceHopSupport.arrowSteps(orderedSpacesPerDisplay: [[5, 6], [7, 5]],
                                               visibleSpaces: [7], target: 5) == nil,
                     "a repeated target cannot borrow the visible Space from a later display")
        suite.expect(SpaceHopSupport.windowsHiddenWithApp(windowTags: [1: 0, 2: 1]) == [],
                     "an answered query with no hidden windows differs from withheld tags")

        let queue = OperationQueue()
        queue.isSuspended = true
        let pending = WindowEnumeratorAccessibilityPrefetch<Int>(pid: 77) {
            suite.expect(false, "the queue must never run a relinquished prefetch")
            return .init(windows: [1], error: .success)
        }
        pending.start(on: queue)
        let handle = pending.operation
        let answer = pending.answer()
        pending.start(on: queue)
        queue.isSuspended = false
        queue.waitUntilAllOperationsAreFinished()
        suite.expect(answer == nil && handle?.isCancelled == true && pending.operation === handle,
                     "an immediate fallback cancels the queued read and prevents a second start")
    }
}
