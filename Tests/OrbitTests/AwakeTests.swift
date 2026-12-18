import Foundation
import Testing

@testable import Orbit

@MainActor struct AwakeTests {
  @Test func liveDisplaySwitchKeepsOriginalTimerAndSystemAssertion() throws {
    let state = OrbitState()
    defer { state.stopAwake() }
    state.choice = .minutes(15)
    state.toggleAwake()
    let session = try #require(state.awake)
    let end = try #require(session.end)
    let original = state.lease.id
    #expect(state.keepDisplayOn && state.lease.heldBySystem && state.displayLease.heldBySystem)
    for i in 0..<12 {
      let date = session.started.addingTimeInterval(Double(i))
      state.setKeepDisplayOn(false, at: date)
      #expect(state.lease.heldBySystem && !state.displayLease.active)
      state.setKeepDisplayOn(true, at: date)
      #expect(state.lease.id == original && state.displayLease.heldBySystem)
      #expect(state.awake?.end == end)
    }
    state.refresh(at: end)
    #expect(!state.displayLease.active && !state.lease.active && state.awake == nil)
  }

  @Test func displayPreferenceAloneDoesNotRestartStoppedSession() throws {
    let name = "Orbit.AwakeTests." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let first = OrbitState()
    first.restore(prefs)
    #expect(first.keepDisplayOn)
    first.setKeepDisplayOn(false)
    first.choice = .indefinite
    first.toggleAwake()
    defer { first.stopAwake() }
    #expect(first.lease.heldBySystem && !first.displayLease.active)
    first.checkAwake()
    #expect(first.lease.heldBySystem && !first.displayLease.active)
    first.stopAwake()
    let next = OrbitState()
    next.restore(prefs)
    #expect(!next.keepDisplayOn && next.awake == nil && !next.lease.active)
    next.setKeepDisplayOn(true)
    #expect(!next.displayLease.active && prefs.bool(forKey: "awakeKeepDisplayOn"))
  }

  @Test func recoveryOnlyDuringActiveSession() {
    let state = OrbitState()
    defer { state.stopAwake() }
    state.choice = .indefinite
    state.toggleAwake()
    let system = state.lease.id
    let display = state.displayLease.id
    state.checkAwake()
    #expect(state.lease.id == system && state.displayLease.id == display)
    state.displayLease.stop()
    state.checkAwake()
    #expect(state.lease.id == system && state.displayLease.heldBySystem)
    state.lease.stop()
    state.checkAwake()
    #expect(state.lease.heldBySystem && state.displayLease.heldBySystem)
    state.stopAwake()
    state.checkAwake()
    #expect(!state.lease.active && !state.displayLease.active)
  }

  @Test func lateToggleCannotStartAnIndefiniteLease() throws {
    let state = OrbitState()
    defer { state.stopAwake() }
    state.choice = .minutes(1)
    state.setKeepDisplayOn(false)
    state.toggleAwake()
    let end = try #require(state.awake?.end)
    state.setKeepDisplayOn(true, at: end)
    #expect(state.awake == nil && !state.lease.active && !state.displayLease.active)
    #expect(!state.displayLease.start(until: end, at: end))
  }
}
