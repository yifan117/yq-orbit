// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

import Foundation
import CoreGraphics

struct Activity {
    struct Snapshot { var days: [AgentBucket] }
    var snapshot: Snapshot
    // Insert AgentsView
}

func checkActivity(_ suite: TestSuite) {
    func day(_ index: Int, tokens: Int, cost: Double) -> AgentBucket {
        let totals = AgentTotals(tokens: AgentTokens(input: tokens), cost: cost, requests: 1)
        return AgentBucket(start: Date(timeIntervalSince1970: Double(index) * 86400), byProvider: [.codex: totals])
    }
    let empty = AgentBucket(start: .distantPast)
    let cursor = AgentBucket(start: .distantFuture, observedCursorActivity: true)
    var card = Activity(snapshot: .init(days: [empty, cursor]))
    let unmetered = card.activitySummary(byCost: true, selection: nil)
    suite.expect(unmetered.active == 1 && unmetered.day == nil, "Cursor activity alone has no measured peak")

    let first = day(1, tokens: 2, cost: 4)
    let tied = day(2, tokens: 3, cost: 4)
    let largest = day(3, tokens: 9, cost: 1)
    card.snapshot.days = [empty, first, tied, largest, cursor]
    let cost = card.activitySummary(byCost: true, selection: nil)
    suite.expect(cost.active == 4 && cost.day?.start == first.start, "the first cost peak wins ties")
    let tokens = card.activitySummary(byCost: false, selection: day(4, tokens: 0, cost: 0).start)
    suite.expect(tokens.day?.start == largest.start, "a stale hover falls back to the token peak")
    let hovered = card.activitySummary(byCost: true, selection: empty.start)
    suite.expect(hovered.active == 4 && hovered.day?.total.requests == 0,
                 "hovering an empty day takes priority without truncating the activity count")
    suite.expect(card.activitySummary(byCost: true, selection: cursor.start).day?.total.hasPartialCost == true,
                 "an unmetered hover retains partial-cost information")
}

final class Rig {
    var mood = NotchMascotMood.idle
    var dozed = false, reduceMotion = false
    var size = 20, blinks = 0
    enum Step: Equatable {
        case face(NotchMascotExpression, Bool), bulb(Bool, Bool), pop, wobble, beat, sync
    }
    var steps: [Step] = []
    func apply(_ expression: NotchMascotExpression, animated: Bool) { steps.append(.face(expression, animated)) }
    func lightBulb(_ lit: Bool, animated: Bool) { steps.append(.bulb(lit, animated)) }
    func pop() { steps.append(.pop) }
    func wobble() { steps.append(.wobble) }
    func heartbeat() { steps.append(.beat) }
    func syncBlinking() { steps.append(.sync) }
    // Insert MascotView
}

func checkMood(_ suite: TestSuite) {
    let rig = Rig()
    rig.blinks = 3
    rig.setMood(.sleepy, animated: true)
    suite.expect(rig.blinks == 3 && rig.steps == [.face(rig.mood.expression, true), .bulb(false, true), .sync],
                 "falling asleep preserves the blink count and dims the bulb")
    rig.dozed = true
    rig.steps = []
    rig.setMood(.sleepy, animated: true)
    suite.expect(rig.dozed && rig.steps.isEmpty, "a repeated mood cannot disturb a doze")
    rig.setMood(.idle, animated: true)
    suite.expect(!rig.dozed && rig.blinks == 0 && rig.steps == [.face(NotchMascotMood.idle.expression, true),
                 .bulb(true, true), .pop, .sync], "waking pops before blinking resumes")
    for (mood, motion) in [(NotchMascotMood.love, Rig.Step.beat), (.surprised, .pop), (.confused, .wobble)] {
        rig.steps = []
        rig.setMood(mood, animated: true)
        suite.expect(rig.steps == [.face(mood.expression, true), .bulb(true, true), motion, .sync],
                     "each animated reaction precedes a single blink sync")
    }
    rig.steps = []
    rig.size = 0
    rig.setMood(.love, animated: true)
    suite.expect(rig.steps == [.face(NotchMascotMood.love.expression, true), .bulb(true, true), .sync],
                 "a zero-size rig still updates its face without playing the gesture")
    rig.steps = []
    rig.size = 20
    rig.reduceMotion = true
    rig.setMood(.surprised, animated: true)
    suite.expect(rig.steps == [.face(NotchMascotMood.surprised.expression, false), .bulb(true, false), .sync],
                 "reduced motion updates both layers immediately and still synchronises blinking")
}

enum NotchEvent: String { case volume, brightness, keyboardLight, timer, battery }
enum NotchControlItem: String {
    case volume, brightness, keyboardLight, timer
    // Insert isLevel
}
struct NotchNotice {
    let event: NotchEvent
    let title, detail, symbol: String
    let level: Double?
}
enum NotchCompactTests {
    final class Service {
        enum Module { case controls, music }
        var selected = Module.controls
        var showingSections = false
        var modules: [Module] = []
        var notice: NotchNotice?
    }
    struct Page {
        let service = Service()
        var controls: [NotchControlItem] = []
        var showsDetail = false, brightnessSlider = true
        // Insert View
    }
}

let suite = TestSuite()
checkActivity(suite)
checkMood(suite)
OrbitWidgetsRegressionTests.run(suite)
suite.finish()
