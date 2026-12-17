import AppKit
import Testing

@testable import Orbit

struct BetaMatrixTests {
  @MainActor @Test func displayAndWindowMatrix() {
    let state = OrbitState()
    var cases = 0
    for size in [
      CGSize(width: 512, height: 384), CGSize(width: 640, height: 480),
      CGSize(width: 800, height: 600),
      CGSize(width: 1280, height: 720), CGSize(width: 1512, height: 982),
      CGSize(width: 1728, height: 1117),
      CGSize(width: 1080, height: 1920), CGSize(width: 3840, height: 2160),
    ] {
      for origin in [CGPoint.zero, CGPoint(x: -3840, y: 150), CGPoint(x: 1512, y: -1080)] {
        let screen = CGRect(origin: origin, size: size)
        for (gap, bar) in [(0, 22), (0, 24), (185, 32), (220, 38)] {
          let w = (screen.width - CGFloat(gap)) / 2
          let left = CGRect(
            x: origin.x, y: screen.maxY - CGFloat(bar), width: w, height: CGFloat(bar))
          let right = left.offsetBy(dx: w + CGFloat(gap), dy: 0)
          let geo = NotchGeometry(
            frame: screen, left: gap == 0 ? nil : left, right: gap == 0 ? nil : right,
            inset: gap == 0 ? 0 : CGFloat(bar), menuHeight: CGFloat(bar))
          state.panelLimit = geo.panelLimit
          let compact = geo.frame(expanded: false)
          #expect(compact.midX == screen.midX && compact.maxY == screen.maxY)
          for x in [screen.minX, screen.midX, screen.maxX] {
            let anchor = CGRect(x: x - 10, y: screen.maxY - 24, width: 20, height: 24)
            for drawer in [
              CGSize(width: 166, height: 47), CGSize(width: 275, height: 164),
              CGSize(width: 317, height: 754),
            ] {
              let frame = NotchGeometry.fit(drawer, below: anchor, on: screen, inset: CGFloat(bar))
              #expect(screen.contains(frame))
              #expect(frame.maxY <= screen.maxY - CGFloat(bar))
            }
          }
          for width: CGFloat in [404, 539, 540, 760] {
            for height: CGFloat in [215, 375, 376, 540] {
              state.width = width
              state.height = height
              for tab in Tab.allCases {
                state.tab = tab
                let panel = state.panelSize
                let expanded = CGRect(
                  x: geo.center - panel.width / 2, y: geo.top - panel.height - geo.height,
                  width: panel.width, height: panel.height + geo.height)
                #expect(screen.contains(expanded))
                #expect(expanded.midX == compact.midX && expanded.maxY == compact.maxY)
                #expect(state.width == width && state.height == height)
                cases += 1
              }
            }
          }
        }
      }
    }
    #expect(cases == 9216)
  }

  @Test func drawerEventSequences() {
    let events: [DrawerInteraction.Event] = [
      .enterCaret, .leaveCaret, .enterDrawer, .leaveDrawer, .click, .edit, .done, .dismiss,
    ]
    var checked = 0
    func visit(_ state: DrawerInteraction, _ depth: Int, _ hover: Bool) {
      if depth == 0 {
        checked += 1
        return
      }
      for step in 0...10 {
        var next = state
        if step < events.count {
          next.handle(events[step], hoverEnabled: hover)
        } else if let pending = state.pending {
          let places: [DrawerInteraction.Region] = [.outside, .caret, .drawer]
          next.fire(pending, pointer: places[step - 8], hoverEnabled: hover)
          if next.pending != nil {
            Issue.record("Resolved timer remained pending")
            return
          }
        }
        if let timer = next.pending {
          if (timer.action == .preview && (!hover || next.mode != .closed))
            || (timer.action == .dismiss && next.mode != .preview)
          {
            Issue.record("Invalid delay in \(next.mode)")
            return
          }
        }
        if let old = state.pending, old != next.pending {
          let current = next.mode
          next.fire(old, pointer: .outside, hoverEnabled: hover)
          if next.mode != current {
            Issue.record("Stale callback changed mode")
            return
          }
        }
        visit(next, depth - 1, hover)
      }
    }
    for hover in [false, true] { visit(DrawerInteraction(), 5, hover) }
    #expect(checked == 322102)
  }

  @MainActor @Test func placementsAcrossAllEightSlots() {
    let name = "Orbit.Settings." + UUID().uuidString
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    let ids = ["wifi", "sound", "battery", "bluetooth", "app1", "app2", "app3", "app4"]
    for mask in 0..<256 {
      var journal = VisibilityJournal(prefs)
      for (index, id) in ids.enumerated() {
        let destination: Placement = mask & (1 << index) == 0 ? .bar : .overflow
        journal.request([id], destination)
        journal.finish(id, destination, proxy: false)
      }
      let restored = VisibilityJournal(prefs)
      #expect(restored.pending.isEmpty && restored.proxies.isEmpty)
      #expect(ids.filter { restored.placement($0) == .overflow }.count == mask.nonzeroBitCount)
      #expect(ids.filter { restored.placement($0) == .bar }.count == 8 - mask.nonzeroBitCount)
    }
  }

  @MainActor @Test func rapidTabChangesAndViewerOwnership() async {
    let state = OrbitState()
    for reduced in [true, false] {
      for a in Tab.allCases {
        for b in Tab.allCases {
          for c in Tab.allCases {
            state.select(a, reduceMotion: reduced)
            state.select(b, reduceMotion: reduced)
            state.select(c, reduceMotion: reduced)
            #expect(state.tab == c)
          }
        }
      }
    }
    try? await Task.sleep(for: .milliseconds(400))
    #expect(state.departingTab == nil)
    let music = UUID()
    let lyrics = UUID()
    state.player.visible(music, true)
    state.player.visible(lyrics, true)
    state.player.visible(music, false)
    state.player.visible(music, false)
    #expect(state.player.viewers == [lyrics])
    state.player.visible(lyrics, false)
    #expect(state.player.viewers.isEmpty)
  }

  @Test func incompleteDownloadsAndScreenshots() {
    let old = URL(fileURLWithPath: "/tmp/old.txt")
    let part = URL(fileURLWithPath: "/tmp/new.crdownload")
    let complete = URL(fileURLWithPath: "/tmp/new.pdf")
    let image = URL(fileURLWithPath: "/tmp/Screen Shot 2026-12-14.png")
    var tracker = FolderChanges(screenshots: false)
    tracker.accept([old])
    tracker.accept([old, part])
    #expect(tracker.waiting.isEmpty)
    tracker.accept([old, complete])
    let now = Date()
    #expect(tracker.settled(at: now) { _ in (15, now) }.isEmpty)
    #expect(tracker.settled(at: now.addingTimeInterval(4)) { _ in (35, now) }.isEmpty)
    #expect(tracker.settled(at: now.addingTimeInterval(6)) { _ in (35, now) } == [complete])
    tracker.accept([old, complete])
    #expect(tracker.waiting.isEmpty)
    var screenshots = FolderChanges(screenshots: true)
    screenshots.accept([])
    screenshots.accept([old, complete, image])
    #expect(Set(screenshots.waiting.keys) == [image])
    screenshots.accept([old, complete])
    #expect(screenshots.waiting.isEmpty)
  }

  @MainActor @Test func realFolderEvents() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let old = dir.appendingPathComponent("old.txt")
    try Data([0]).write(to: old)
    var results = [URL]()
    let watcher = FolderMonitor(root: dir, screenshots: false) { _, files in results += files }
    watcher.start()
    defer { watcher.stop() }
    try await Task.sleep(for: .milliseconds(300))
    let part = dir.appendingPathComponent("batch.part")
    let complete = dir.appendingPathComponent("batch.txt")
    try Data([1, 2, 3]).write(to: part)
    try FileManager.default.moveItem(at: part, to: complete)
    for _ in 0..<70 {
      if !results.isEmpty { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    #expect(results.map(\.lastPathComponent) == ["batch.txt"])
  }

  @MainActor @Test func batchShelfAndTimerRange() {
    for minutes in 0...6000 {
      let choice = DurationChoice.minutes(minutes)
      #expect(choice.valid == (1...5999).contains(minutes))
      if choice.valid {
        let start = Date()
        let session = Session(duration: choice, started: start)
        #expect(session.remaining(at: start) == minutes * 60)
        #expect(session.remaining(at: start.addingTimeInterval(Double(minutes) * 60)) == 0)
      }
    }
    let state = OrbitState()
    state.addFiles((0..<30).map { URL(fileURLWithPath: "/tmp/\($0)") })
    #expect(state.files.count == 24)
    let full = state.files
    state.addFiles(full)
    #expect(state.files == full)
  }
}
