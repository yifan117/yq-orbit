import Foundation
import Testing

@testable import Orbit

@MainActor struct SessionResumeTests {
  private func isolated(_ test: (UserDefaults) throws -> Void) rethrows {
    let name = "OrbitTests.\(UUID())"
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    try test(prefs)
  }

  @Test(arguments: [true, false])
  func indefiniteSurvivesRepeatedRestarts(display: Bool) {
    isolated { prefs in
      let initial = OrbitState()
      initial.restore(prefs)
      #expect(initial.awake == nil)
      initial.choice = .indefinite
      initial.setKeepDisplayOn(display)
      initial.toggleAwake()
      let saved = initial.awake
      #expect(saved != nil)
      initial.prepareForExit()
      #expect(!initial.lease.active && !initial.displayLease.active)
      for _ in 0..<3 {
        let restored = OrbitState()
        restored.restore(prefs)
        #expect(restored.awake == saved && restored.choice == .indefinite)
        #expect(restored.lease.heldBySystem)
        #expect(restored.displayLease.heldBySystem == display)
        let id = restored.lease.id
        restored.restore(prefs)
        #expect(restored.lease.id == id)
        restored.prepareForExit()
      }
      let last = OrbitState()
      last.restore(prefs)
      last.toggleAwake()
      last.prepareForExit()
      let clean = OrbitState()
      clean.restore(prefs)
      #expect(clean.awake == nil && !clean.lease.active && !clean.displayLease.active)
      #expect(prefs.object(forKey: OrbitState.awakeKey) == nil)
    }
  }

  @Test(arguments: [1, 15, 73, 5999])
  func timerUsesOriginalDeadline(minutes: Int) throws {
    try isolated { prefs in
      let a = OrbitState()
      a.restore(prefs)
      a.choice = .minutes(minutes)
      a.toggleAwake()
      a.setKeepDisplayOn(false)
      let end = try #require(a.awake?.end)
      a.prepareForExit()
      let b = OrbitState()
      b.restore(prefs, at: end.addingTimeInterval(-12))
      #expect(b.awake?.end == end)
      #expect(b.awake?.remaining(at: b.now) == 12)
      #expect(b.lease.heldBySystem && !b.displayLease.active)
      b.setKeepDisplayOn(true, at: b.now)
      #expect(b.displayLease.heldBySystem)
      b.refresh(at: end)
      #expect(b.awake == nil && !b.lease.active && !b.displayLease.active)
      #expect(prefs.object(forKey: OrbitState.awakeKey) == nil)
    }
  }

  @Test func expiredOrInvalidNeverStarts() throws {
    try isolated { prefs in
      let now = Date()
      for session in [
        Session(duration: .minutes(1), started: now.addingTimeInterval(-65)),
        Session(duration: .minutes(0), started: now),
        Session(duration: .minutes(Int.max), started: now),
        Session(duration: .indefinite, started: now.addingTimeInterval(10)),
      ] {
        prefs.set(try JSONEncoder().encode(session), forKey: OrbitState.awakeKey)
        let b = OrbitState()
        b.restore(prefs, at: now)
        #expect(b.awake == nil && !b.lease.active && !b.displayLease.active)
        #expect(prefs.object(forKey: OrbitState.awakeKey) == nil)
      }
      prefs.set(Data("{}".utf8), forKey: OrbitState.awakeKey)
      let clean = OrbitState()
      clean.restore(prefs)
      #expect(clean.awake == nil && prefs.object(forKey: OrbitState.awakeKey) == nil)
    }
  }

  @Test func sleepClearsSessionButDisplaySleepDoesNot() {
    isolated { prefs in
      let a = OrbitState()
      a.restore(prefs)
      a.choice = .indefinite
      a.toggleAwake()
      a.checkAwake()
      #expect(a.lease.heldBySystem && prefs.data(forKey: OrbitState.awakeKey) != nil)
      a.stopAwake()
      a.prepareForExit()
      let b = OrbitState()
      b.restore(prefs)
      #expect(b.awake == nil && !b.lease.active)
    }
  }
}
