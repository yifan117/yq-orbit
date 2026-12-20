import AppKit

// Two processes share only a test-specific named board. Never accept an arbitrary board name.
private let token = UUID(uuidString: CommandLine.arguments[2])!.uuidString
private let suite = "Orbit.Discover.Clipboard.Lifecycle." + token
typealias TestBoard = NSPasteboard
let fixtureBoard = TestBoard(name: .init(suite))
let fixtureDefaults = UserDefaults(suiteName: suite)!

// The runner extracts Orbit's observer registrations and handlers into ClipboardHost.
// AppKit terminates this windowless fixture. Never terminate the installed application.
@main @MainActor
final class ClipboardLifecycle: NSObject, NSApplicationDelegate {
  let host = ClipboardHost()
  var store: ClipboardStore { host.clipboard }

  static func main() {
    let test = ClipboardLifecycle()
    fixtureDefaults.register(defaults: ["history": true])
    test.host.restore(fixtureDefaults)
    precondition(test.store.active && test.store.entries.isEmpty)
    switch CommandLine.arguments[1] {
    case "exercise":
      defer { test.store.stop(); fixtureBoard.releaseGlobally() }
      test.checkNotifications()
      test.checkRecognition()
    case "quit":
      let app = NSApplication.shared
      if app.activationPolicy() != .prohibited { _ = app.setActivationPolicy(.prohibited) }
      precondition(app.activationPolicy() == .prohibited)
      app.delegate = test
      withExtendedLifetime(test) { app.run() }
    case "relaunch":
      defer { test.store.stop(); fixtureBoard.releaseGlobally() }
      precondition(fixtureBoard.string(forType: .string) == "last copy before quit")
      test.store.poll()
      precondition(test.store.entries.isEmpty)
      test.copy("new copy after relaunch")
      precondition(test.store.entries.map(\.text) == ["new copy after relaunch"])
      print("PASS fresh process starts empty despite previous pasteboard content and opt-in")
    default:
      fatalError("Invalid fixture mode")
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    copy("earlier copy")
    copy("last copy before quit")
    precondition(store.entries.count == 2)
    NSApplication.shared.terminate(nil)
  }

  func applicationWillTerminate(_ notification: Notification) {
    precondition(store.entries.count == 2)
    // Do not call clear() or stop(). History must disappear with the process itself.
    print("PASS AppKit reached termination with populated in-memory history")
  }

  func copy(_ value: String) {
    ClipboardStore.copy(value)
    precondition(fixtureBoard.string(forType: .string) == value)
    store.poll()
  }

  func checkNotifications() {
    let center = NotificationCenter()
    host.observe(center)
    defer { center.removeObserver(host) }
    let sleep = NSWorkspace.willSleepNotification, wake = NSWorkspace.didWakeNotification
    let dark = NSWorkspace.screensDidSleepNotification, light = NSWorkspace.screensDidWakeNotification
    let inactive = NSWorkspace.sessionDidResignActiveNotification
    let active = NSWorkspace.sessionDidBecomeActiveNotification
    let scenarios = [
      ([sleep], [wake]), ([dark], [light]), ([inactive], [active]),
      ([sleep, dark], [wake, light]), ([dark, sleep], [light, wake]),
      ([inactive, dark], [light, active]),
    ]
    for (down, up) in scenarios {
      copy("visible")
      precondition(!store.entries.isEmpty)
      for event in down {
        center.post(name: event, object: nil)
        precondition(store.active && store.entries.isEmpty)
        copy("while asleep")
        precondition(store.entries.isEmpty)
      }
      for (index, event) in up.enumerated() {
        center.post(name: event, object: nil)
        store.poll()
        precondition(store.entries.isEmpty)
        if index + 1 < up.count {
          copy("partly awake")
          precondition(store.entries.isEmpty)
        }
      }
      copy("awake")
      precondition(store.entries.map(\.text) == ["awake"])
    }
    print("PASS six private sleep, screen, session and overlapping wake sequences")
  }

  func checkRecognition() {
    store.clear()
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1400, pixelsHigh: 220,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.white.setFill()
    NSRect(origin: .zero, size: bitmap.size).fill()
    let phrase = "ORBIT MAPLE RIVER"
    (phrase as NSString).draw(at: NSPoint(x: 65, y: 50), withAttributes: [
      .font: NSFont.systemFont(ofSize: 102, weight: .medium), .foregroundColor: NSColor.black,
    ])
    NSGraphicsContext.restoreGraphicsState()
    let png = bitmap.representation(using: .png, properties: [:])!
    fixtureBoard.clearContents()
    precondition(fixtureBoard.setData(png, forType: .png))
    // Allow the actual store timer, Vision worker and main actor update to run.
    let start = ProcessInfo.processInfo.systemUptime
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline && store.entries.first?.text != phrase {
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    precondition(store.entries.count == 1 && store.entries.first?.image == png)
    let result = store.entries[0].text
    precondition(result == phrase && result.localizedCaseInsensitiveContains("maple"), result)
    print("PASS native timer and searchable OCR in", ProcessInfo.processInfo.systemUptime - start, "seconds")
    waitForWorker(store, timeout: 150)
    precondition(store.entries.first?.text == phrase)
    print("Native accurate pass completed successfully:", store.fixtureAccurateReady,
          "elapsed", ProcessInfo.processInfo.systemUptime - start)
    checkRecovery(png)
  }

  func waitForWorker(_ model: ClipboardStore, timeout: TimeInterval = 5) {
    let worker = model.fixtureWorker!
    var done = false
    Task {
      await worker.value
      done = true
    }
    let deadline = Date().addingTimeInterval(timeout)
    while !done && Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(done, "OCR worker did not finish")
  }

  func checkRecovery(_ png: Data) {
    // Exercise failure paths deterministically, without changing the system Vision cache.
    enum FixtureError: Error { case compute }
    let model = ClipboardStore()
    let entry = ClipboardStore.Entry(text: "Image", image: png)
    model.entries = [entry]
    model.recognizeImage(png, id: entry.id) { _, level in
      if level == .accurate { throw FixtureError.compute }
      return "early text"
    }
    waitForWorker(model)
    precondition(model.entries[0].text == "early text" && !model.fixtureAccurateReady)

    model.recognizeImage(png, id: entry.id) { _, level in
      level == .fast ? "preview" : "refined"
    }
    waitForWorker(model)
    precondition(model.entries[0].text == "refined" && model.fixtureAccurateReady)

    model.recognizeImage(png, id: entry.id) { _, level in
      precondition(level == .accurate, "Unexpected fallback for a successful blank result")
      return ""
    }
    waitForWorker(model)
    let failed = DispatchSemaphore(value: 0)
    model.recognizeImage(png, id: entry.id) { _, level in
      if level == .accurate {
        failed.signal()
        throw FixtureError.compute
      }
      precondition(failed.wait(timeout: .now()) == .success)
      return "recovered"
    }
    waitForWorker(model)
    precondition(model.entries[0].text == "recovered")

    let started = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
    model.recognizeImage(png, id: entry.id) { _, level in
      precondition(level == .accurate, "Cancelled OCR must not start a fallback")
      started.signal()
      precondition(resume.wait(timeout: .now() + 5) == .success)
      throw FixtureError.compute
    }
    precondition(started.wait(timeout: .now() + 5) == .success)
    model.clear()
    resume.signal()
    waitForWorker(model)
    precondition(model.entries.isEmpty)
    print("PASS cold error, refinement, warm blank, warm fallback and clear during OCR")
  }
}
