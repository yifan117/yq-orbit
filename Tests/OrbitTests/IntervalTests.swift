import Foundation
import Testing

@testable import Orbit

@MainActor struct IntervalTests {
  let start = Date(timeIntervalSince1970: 1_775_000_000)

  @Test func extensionsKeepPresetsAndPausedFractions() {
    let s = OrbitState()
    s.selectInterval(minutes: 110)
    s.toggleFocus(at: start)
    s.extendInterval(at: start.addingTimeInterval(30))
    #expect(s.focusLeft == 6870 && s.focusEnd == start.addingTimeInterval(6900))
    s.toggleFocus(at: start.addingTimeInterval(31.25))
    s.extendInterval()
    #expect(s.pausedSeconds == 7168.75 && s.focusLeft == 7169)
    s.extendInterval()
    #expect(!s.canExtend && s.sessionMinutes == 120 && s.intervalMinutes == 110)
    s.toggleFocus(at: start.addingTimeInterval(120))
    #expect(s.focusEnd == start.addingTimeInterval(7288.75))
    s.resetFocus()
    #expect(s.sessionMinutes == 110 && s.focusLeft == 6600)
    s.switchInterval()
    s.selectInterval(minutes: 55)
    s.extendInterval()
    #expect(s.breakLength == 60 && !s.canExtend)
  }

  @Test func automaticRoundsStartOnceAndResetStopsThem() {
    let s = OrbitState()
    #expect(!s.autoAdvance)
    s.selectInterval(minutes: 1)
    s.autoAdvance = true
    s.toggleFocus(at: start)
    let wake = start.addingTimeInterval(1800)
    s.toggleFocus(at: wake)  // Expired while the pause event was queued.
    #expect(s.onBreak && s.focusLeft == 300 && s.pausedSeconds == nil)
    #expect(s.completions == [start.addingTimeInterval(60)])
    s.refresh(at: wake)
    s.extendInterval(at: wake.addingTimeInterval(300))
    #expect(!s.onBreak && s.focusEnd == wake.addingTimeInterval(360))
    #expect(s.completions.count == 1 && s.extraMinutes == 0)
    s.resetFocus()
    s.refresh(at: wake.addingTimeInterval(1500))
    #expect(!s.intervalBusy && s.completions.count == 1)
  }

  @Test func sharedControlsNeedRoomAndNeverChangeTheClock() {
    let s = OrbitState()
    #expect(!s.controlLayout.expanded)
    s.toggleFocus(at: start)
    s.width = 560
    s.height = 340
    #expect(s.controlLayout.expanded && !s.controlLayout.shared)
    s.height = 540
    s.width = 760
    #expect(s.controlLayout.shared && s.controlLayout.roomy)
    s.height = 215
    #expect(s.controlLayout.expanded && s.controlLayout.short && !s.controlLayout.shared)
    s.height = 540
    s.width = 404
    #expect(s.controlLayout.shared && s.controlLayout.stacked)
    s.panelLimit.height = 215
    #expect(!s.controlLayout.expanded && s.focusEnd == start.addingTimeInterval(1500))
    s.resetFocus()
  }

  @Test func separateDurationsSurviveRelaunchWithoutStarting() {
    let name = "Orbit.Intervals." + UUID().uuidString
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    let state = OrbitState()
    state.restore(prefs)
    state.selectInterval(minutes: 37)
    state.switchInterval()
    state.selectInterval(minutes: 7)
    state.toggleFocus(at: start)
    state.selectInterval(minutes: 3)
    state.switchInterval()
    #expect(state.onBreak && state.focusLeft == 420)
    state.resetFocus()
    let next = OrbitState()
    next.restore(prefs)
    #expect(next.focusLeft == 2220 && !next.intervalBusy && !next.onBreak)
    next.switchInterval()
    #expect(next.focusLeft == 420 && next.onBreak)
    #expect(!next.lease.active && !next.displayLease.active)
  }

  @Test func rangeAndCompactLabels() {
    let s = OrbitState()
    for n in [Int.min, -1, 0, 121, Int.max] { s.selectInterval(minutes: n) }
    #expect(s.focusLength == 25)
    s.selectInterval(minutes: 120)
    #expect(s.compactInterval == "120m")
    s.switchInterval()
    s.selectInterval(minutes: 61)
    #expect(s.intervalMinutes == 5)
    s.selectInterval(minutes: 1)
    #expect(s.compactInterval == "1:00")
    s.switchInterval()
    #expect(s.intervalMinutes == 120)
  }

  @Test func pauseDoesNotRoundOrAllowAccidentalChanges() {
    let s = OrbitState()
    s.selectInterval(minutes: 1)
    s.toggleFocus(at: start)
    s.toggleFocus(at: start.addingTimeInterval(0.25))
    #expect(s.intervalBusy && s.focusLeft == 60 && s.pausedSeconds == 59.75)
    s.switchInterval()
    s.selectInterval(minutes: 2)
    #expect(!s.onBreak && s.intervalMinutes == 1)
    s.toggleFocus(at: start.addingTimeInterval(8))
    #expect(s.focusEnd == start.addingTimeInterval(67.75))
    s.resetFocus()
    #expect(!s.intervalBusy && s.focusLeft == 60)
  }

  @Test func onlyWorkCountsAndExpiryFiresOnce() {
    let s = OrbitState()
    var messages: [String] = []
    s.notify = { _, message, _ in messages.append(message) }
    s.selectInterval(minutes: 1)
    s.toggleFocus(at: start)
    s.toggleFocus(at: start.addingTimeInterval(60))
    s.refresh(at: start.addingTimeInterval(61))
    #expect(!s.intervalBusy && s.focusLeft == 0)
    s.switchInterval()
    s.toggleFocus(at: start.addingTimeInterval(62))
    s.refresh(at: start.addingTimeInterval(900))
    s.refresh(at: start.addingTimeInterval(901))
    #expect(s.completions == [start.addingTimeInterval(60)])
    #expect(messages == ["Focus complete", "Break complete"])
    #expect(!s.intervalBusy && !s.lease.active && s.onBreak)
    s.switchInterval()
    #expect(s.focusLeft == 60)
  }

  @Test func rejectsRemoteShareWithoutOpeningPicker() {
    let s = OrbitState()
    var message = ""
    s.notify = { _, text, _ in message = text }
    s.shelfSharing.chooseRecipient(for: URL(string: "https://example.test")!, state: s)
    #expect(message.contains("unavailable"))
  }
}
