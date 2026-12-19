import Foundation
import IOKit.ps
import IOKit.pwr_mgt

// A normal idle assertion cannot override lid sleep. This SDK selector controls
// a volatile, shared powerd bit, not a per-process assertion. Only request it
// once, on an open, undocked laptop, and never try to outvote a later OS change.
// No writes to pmset or to the saved Awake session.
struct LidHardware {
  var lidClosed: Bool?
  var sleepsOnClose: Bool?
  var sleepDisabled: Bool?
  var pluggedIn: Bool
  var tooHot: Bool

  var refusal: LidResult? {
    guard lidClosed == false, sleepsOnClose != nil, sleepDisabled != nil else { return .unsupported }
    guard sleepsOnClose == true, sleepDisabled == false else { return .managed }
    return interruption
  }

  var interruption: LidResult? {
    if !pluggedIn { return .battery }
    if tooHot { return .hot }
    if lidClosed == nil || sleepsOnClose == nil { return .unsupported }
    if sleepDisabled != false || (lidClosed == true && sleepsOnClose == true) { return .managed }
    return nil
  }

  static func read() -> Self {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    defer { if root != 0 { IOObjectRelease(root) } }
    func flag(_ key: String) -> Bool? {
      guard root != 0 else { return nil }
      return IORegistryEntryCreateCFProperty(root, key as CFString, nil, 0)?.takeRetainedValue() as? Bool
    }
    let source = IOPSCopyPowerSourcesInfo().flatMap {
      IOPSGetProvidingPowerSourceType($0.takeRetainedValue())?.takeUnretainedValue() as String?
    }
    return Self(
      lidClosed: flag(kAppleClamshellStateKey), sleepsOnClose: flag(kAppleClamshellCausesSleepKey),
      sleepDisabled: flag("SleepDisabled"), pluggedIn: source == kIOPSACPowerValue,
      tooHot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
  }

  static func request(_ disabled: Bool) -> Bool {
    let connection = IOPMFindPowerManagement(kIOMainPortDefault)
    guard connection != 0 else { return false }
    defer { IOServiceClose(connection) }
    var value: UInt64 = disabled ? 1 : 0
    return IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState), &value, 1, nil, nil)
      == kIOReturnSuccess
  }
}

enum LidResult: Int32 {
  case stopped = 0, unsupported, managed, battery, hot, interrupted, restoreFailed

  var message: String? {
    switch self {
    case .stopped: nil
    case .unsupported: "Closed-lid mode unavailable. Keep the lid open."
    case .managed: "Lid sleep unavailable. Reconnect power and try again."
    case .battery: "Plug in your Mac to keep it awake with the lid closed."
    case .hot: "Closed-lid mode off. Let your Mac cool down."
    case .interrupted: "Closed-lid mode stopped. Keep the lid open."
    case .restoreFailed: "Lid sleep may still be off. Restart your Mac."
    }
  }
}

// Run in a second copy of this executable, before NSApplication starts.
// Pipe EOF covers stop, quit and loss of the parent, including force quit.
// The deadline is enforced independently of the UI process and its run loop.
struct LidWatch {
  static let argument = "--orbit-lid-watch"
  let end: Date?
  var hardware = LidHardware.read
  var request = LidHardware.request
  var now: () -> Date = Date.init

  func run(connected: (Int32) -> Bool, send: (UInt8) -> Bool) -> LidResult {
    var hasTime: Bool { end.map { $0 > now() } ?? true }
    guard connected(0), hasTime else { return .stopped }
    if let refusal = hardware().refusal { return refusal }
    // Tell the parent before touching the kernel, so it can restore the
    // setting even if this process dies between the call and the ready byte.
    guard hasTime, send(1), hasTime else { return .stopped }
    guard request(true) else { return .unsupported }
    var result = LidResult.stopped
    if hasTime, send(2) {
      while true {
        let remaining = end?.timeIntervalSince(now()) ?? 2
        guard remaining > 0, connected(Int32(ceil(min(2, remaining) * 1000))) else { break }
        if let reason = hardware().interruption {
          result = reason
          break
        }
      }
    }
    return request(false) ? result : .restoreFailed
  }

  static func main(_ arguments: [String]) -> Never {
    guard arguments.count == 4, let parent = Int32(arguments[2]), parent > 1,
      let deadline = Double(arguments[3]), deadline.isFinite, deadline >= 0,
      deadline <= Date().timeIntervalSince1970 + 5999 * 60,
      getppid() == parent, isatty(STDIN_FILENO) == 0
    else { exit(LidResult.unsupported.rawValue) }
    // Separate app copies and a quick relaunch must not compete for the bit.
    // Keep the advisory lock until this worker exits, including during cleanup.
    let lock = FileManager.default.temporaryDirectory.appendingPathComponent("orbit-lid.lock")
    let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { exit(LidResult.managed.rawValue) }
    signal(SIGPIPE, SIG_IGN)
    let watch = Self(end: deadline == 0 ? nil : Date(timeIntervalSince1970: deadline))
    let result = watch.run { timeout in
      var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
      return poll(&input, 1, timeout) == 0 && getppid() == parent
    } send: { byte in
      var value = byte
      return write(STDOUT_FILENO, &value, 1) == 1
    }
    exit(result.rawValue)
  }
}

@MainActor final class ClosedLid: ObservableObject {
  enum Status: Equatable {
    case off, selected, starting, active, stopping, failed(LidResult)
  }
  @Published private(set) var status = Status.off
  var selected: Bool { [.selected, .starting, .active].contains(status) }
  var hint: String {
    switch status {
    case .off: "Plug in to use closed-lid mode for this session."
    case .selected: "Plug in and keep vents clear. Don’t put your Mac in a bag."
    case .starting: "Checking closed-lid support. Keep the lid open."
    case .active: "Keep vents clear. Unplugging turns closed-lid mode off."
    case .stopping: "Restoring normal lid sleep…"
    case .failed(let reason): reason.message ?? ""
    }
  }

  enum Event {
    case ready, finished(LidResult)
  }
  typealias Notify = @MainActor (Event) -> Void
  typealias Launch = (Date?, @escaping Notify) throws -> (() -> Void)
  var launch: Launch = ClosedLid.startWatch
  private var cancel: (() -> Void)?
  deinit { cancel?() }

  func set(_ enabled: Bool, session: Session?, at date: Date = Date()) {
    guard status != .stopping, status != .failed(.restoreFailed) else { return }
    guard enabled else {
      status = cancel == nil ? .off : .stopping
      cancel?()
      return
    }
    guard cancel == nil else { return }
    guard let session else { status = .selected; return }
    guard session.remaining(at: date) != 0 else { status = .off; return }
    status = .starting
    do {
      cancel = try launch(session.end) { [weak self] event in
        guard let self else { return }
        switch event {
        case .ready:
          if status == .starting { status = .active }
        case .finished(let reason):
          cancel = nil
          status = reason == .stopped || (status == .stopping && reason != .restoreFailed)
            ? .off : .failed(reason)
        }
      }
    } catch {
      status = .failed(.unsupported)
    }
  }

  private static func startWatch(end: Date?, notify: @escaping Notify) throws -> () -> Void {
    let process = Process()
    process.executableURL = Bundle.main.executableURL
    process.arguments = [LidWatch.argument, String(getpid()), String(end?.timeIntervalSince1970 ?? 0)]
    return try monitor(process, restore: { LidHardware.request(false) }, notify: notify)
  }

  static func monitor(_ process: Process, restore: @escaping () -> Bool, notify: @escaping Notify)
    throws -> () -> Void {
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    DispatchQueue.global(qos: .utility).async {
      let reader = output.fileHandleForReading
      let attempted = reader.readData(ofLength: 1) == Data([1])
      if attempted, reader.readData(ofLength: 1) == Data([2]) {
        DispatchQueue.main.async { notify(.ready) }
      }
      process.waitUntilExit()
      var result = process.terminationReason == .exit
        ? LidResult(rawValue: process.terminationStatus) ?? .interrupted : .interrupted
      if attempted && (result == .interrupted || result == .restoreFailed) {
        result = restore() ? .interrupted : .restoreFailed
      }
      DispatchQueue.main.async { [result] in notify(.finished(result)) }
    }
    let writer = input.fileHandleForWriting
    return { try? writer.close() }
  }
}
