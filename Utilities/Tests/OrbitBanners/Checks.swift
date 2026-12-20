// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

let suite = TestSuite()
OrbitBannersRegressionTests.run(suite)

func visitor(_ kind: NotchMascotVisit.Kind) -> Companion {
    Clock.DispatchQueue.main = Clock.Scheduler()
    let visitor = Companion()
    visitor.mascotVisit = NotchMascotVisit(id: UUID(), kind: kind, greeting: .idle, start: 0)
    visitor.mascotVisitWork = DispatchWorkItem {}
    return visitor
}

let landed = visitor(.linger(.celebrate))
let old = landed.mascotVisitWork
landed.mascotReturnedToRest()
Clock.DispatchQueue.main.advance(0.05)
suite.expect(old?.isCancelled == true && landed.finishes == 1, "a lingering reaction skips the arrival flight")

let interrupted = visitor(.cameo(.celebrate))
let duration = interrupted.mascotVisit!.duration
interrupted.mascotReturnedToRest()
let clock = Clock.DispatchQueue.main
clock.advance(NotchMascotMotion.cameoArrival)
suite.expect(interrupted.finishes == 0, "the mascot must finish landing before it settles")
interrupted.mascotRestsInView = false
clock.advance(0.05)
clock.advance(duration - clock.now - 0.01)
suite.expect(interrupted.finishes == 0 && clock.pending == 1, "new activity restores the original departure")
clock.advance(0.02)
suite.expect(interrupted.finishes == 1 && clock.pending == 0, "time spent landing is counted exactly once")

let late = visitor(.linger(.celebrate))
let departure = late.mascotVisitWork
Clock.DispatchQueue.main.advance(NotchMascotMotion.cameoHold(.celebrate) - 0.05)
late.mascotReturnedToRest()
suite.expect(late.mascotVisitWork === departure && departure?.isCancelled == false,
             "the departure boundary belongs to the original visit")

let replaced = visitor(.cameo(.celebrate))
replaced.mascotReturnedToRest()
replaced.mascotVisit = NotchMascotVisit(id: UUID(), kind: .lap, greeting: .idle, start: 0)
Clock.DispatchQueue.main.advance(1)
suite.expect(replaced.finishes == 0 && Clock.DispatchQueue.main.pending == 0,
             "the old landing cannot end a replacement visit")
suite.finish()
