import Foundation
import os
import Testing

@testable import Orbit

struct LidWatchTests {
  private let laptop = LidHardware(
    lidClosed: false, sleepsOnClose: true, sleepDisabled: false, pluggedIn: true, tooHot: false)

  @Test func neverChangesExistingOrUnsupportedPolicies() {
    var machine = laptop
    var writes = [Bool]()
    let watch = LidWatch(end: nil, hardware: { machine }, request: { writes.append($0); return true })
    func attempt() -> LidResult { watch.run(connected: { $0 == 0 }, send: { _ in true }) }
    machine.lidClosed = nil
    #expect(attempt() == .unsupported)
    machine.lidClosed = true
    #expect(attempt() == .unsupported)
    machine = laptop
    machine.sleepsOnClose = nil
    #expect(attempt() == .unsupported)
    machine.sleepsOnClose = false
    #expect(attempt() == .managed)
    machine = laptop
    machine.sleepDisabled = true
    #expect(attempt() == .managed)
    machine = laptop
    machine.pluggedIn = false
    #expect(attempt() == .battery)
    machine = laptop
    machine.tooHot = true
    #expect(attempt() == .hot)
    #expect(writes.isEmpty)
  }

  @Test func parentLostBeforeDuringOrAfterHandshake() {
    for stage in 0...3 {
      var writes = [Bool]()
      let watch = LidWatch(end: nil, hardware: { laptop }, request: { writes.append($0); return true })
      _ = watch.run(connected: { stage != 0 && $0 == 0 }, send: { $0 < stage })
      #expect(writes == (stage < 2 ? [] : [true, false]))
    }
  }

  @Test func failedRequestsAndCleanupAreReported() {
    for enable in [true, false] {
      var writes = [Bool]()
      let watch = LidWatch(end: nil, hardware: { laptop }, request: {
        writes.append($0)
        return $0 == enable
      })
      let result = watch.run(connected: { $0 == 0 }, send: { _ in true })
      #expect(writes == (enable ? [true, false] : [true]))
      #expect(result == (enable ? .restoreFailed : .unsupported))
    }
  }

  @Test func deadlineDuringStartupCannotReportReady() {
    for stage in 0...2 {
      var time = Date(timeIntervalSince1970: 100)
      var writes = [Bool]()
      var messages = [UInt8]()
      let watch = LidWatch(end: time.addingTimeInterval(0.1), hardware: {
        if stage == 0 { time.addTimeInterval(0.2) }
        return laptop
      }, request: { disabled in
        writes.append(disabled)
        time.addTimeInterval(0.2)
        return true
      }, now: { time })
      let result = watch.run(connected: { $0 == 0 }, send: { byte in
        messages.append(byte)
        if stage == 1 { time.addTimeInterval(0.2) }
        return true
      })
      #expect(result == .stopped)
      #expect(writes == (stage == 2 ? [true, false] : []))
      #expect(!messages.contains(2))
    }
  }

  @Test func independentDeadlineAndSafetyStops() {
    let start = Date(timeIntervalSince1970: 100)
    for reason in [LidResult.stopped, .battery, .hot, .managed, .unsupported] {
      var machine = laptop
      var writes = [Bool]()
      var time = start
      let watch = LidWatch(end: start.addingTimeInterval(2.5), hardware: { machine },
        request: { writes.append($0); return true }, now: { time })
      var waits = [Int32]()
      let result = watch.run { milliseconds in
        waits.append(milliseconds)
        time.addTimeInterval(Double(milliseconds) / 1000)
        if milliseconds > 0 {
          machine.pluggedIn = reason != .battery
          machine.tooHot = reason == .hot
          if reason == .managed { machine.sleepDisabled = true }
          if reason == .unsupported { machine.lidClosed = nil }
        }
        return waits.count < 5
      } send: { _ in true }
      #expect(result == reason)
      #expect(writes == [true, false])
      #expect(waits == (reason == .stopped ? [0, 2000, 500] : [0, 2000]))
    }
  }
}

@MainActor struct ClosedLidTests {
  @Test func optInResetsOnStopAndQuitWithoutChangingSessionDeadline() throws {
    for quit in [true, false] {
      let state = OrbitState()
      var deadline: Date?
      var finish: ClosedLid.Notify?
      var cancellations = 0
      state.closedLid.launch = { end, notify in
        deadline = end
        finish = notify
        return { cancellations += 1 }
      }
      let lid = state.closedLid
      #expect(!lid.selected)
      lid.set(true, session: nil)
      #expect(lid.status == .selected && finish == nil)
      state.choice = .minutes(1)
      state.toggleAwake()
      let end = try #require(state.awake?.end)
      #expect(deadline == end && lid.status == .starting)
      finish?(.ready)
      #expect(lid.status == .active)
      state.setKeepDisplayOn(false)
      #expect(state.awake?.end == end && lid.selected)
      if quit { state.prepareForExit() } else { state.refresh(at: end) }
      #expect(!lid.selected && cancellations == 1)
      finish?(.finished(.stopped))
      #expect(lid.status == .off)
    }
  }

  @Test func savedSessionNeverRearmsClosedLid() throws {
    let key = "Orbit.LidResume." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: key))
    defer { prefs.removePersistentDomain(forName: key) }
    let state = OrbitState()
    defer { state.stopAwake() }
    let session = Session(duration: .indefinite, started: Date())
    prefs.set(try JSONEncoder().encode(session), forKey: OrbitState.awakeKey)
    state.closedLid.launch = { _, _ in Issue.record("Unexpected lid activation"); return {} }
    state.closedLid.set(true, session: nil)
    state.restore(prefs)
    #expect(state.awake == session && state.closedLid.status == .off)
  }

  @Test func liveSwitchCancellationFailureAndRetry() {
    let lid = ClosedLid(), session = Session(duration: .indefinite, started: Date())
    var finish: ClosedLid.Notify?
    var launches = 0
    lid.launch = { _, notify in
      launches += 1
      finish = notify
      return {}
    }
    lid.set(true, session: session)
    lid.set(false, session: session)
    finish?(.ready)
    lid.set(true, session: session)
    #expect(!lid.selected && launches == 1)
    finish?(.finished(.battery))
    #expect(lid.status == .off)
    lid.set(true, session: session)
    finish?(.finished(.battery))
    #expect(lid.status == .failed(.battery))
    lid.set(true, session: session)
    finish?(.ready)
    finish?(.finished(.restoreFailed))
    lid.set(false, session: nil)
    lid.set(true, session: session)
    #expect(lid.status == .failed(.restoreFailed) && launches == 3)
  }

  @Test func noLaunchForExpiredSessionOrFailedProcessStart() {
    let session = Session(duration: .minutes(1), started: Date())
    let lid = ClosedLid()
    lid.launch = { _, _ in throw CocoaError(.fileNoSuchFile) }
    lid.set(true, session: session, at: session.started.addingTimeInterval(60))
    #expect(lid.status == .off)
    lid.set(true, session: session, at: session.started)
    #expect(lid.status == .failed(.unsupported))
  }

  @Test func realPipeEOFAndUnexpectedHelperDeath() async throws {
    // A stand-in subprocess can exercise the full IPC path without ever
    // invoking the kernel selector or changing the host's power policy.
    for crash in [false, true] {
      let lid = ClosedLid()
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", "printf '\\001\\002'; " + (crash ? "exit 77" : "read line; exit 0")]
      let restored = OSAllocatedUnfairLock(initialState: false)
      lid.launch = { _, notify in
        try ClosedLid.monitor(process, restore: { restored.withLock { $0 = true }; return true }, notify: notify)
      }
      lid.set(true, session: Session(duration: .indefinite, started: Date()))
      defer { if process.isRunning { process.terminate() } }
      for _ in 0..<200 {
        if !crash && lid.status == .active { lid.set(false, session: nil) }
        if lid.status == .off || lid.status == .failed(.interrupted) { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(lid.status == (crash ? .failed(.interrupted) : .off))
      #expect(restored.withLock { $0 } == crash)
    }
  }
}
