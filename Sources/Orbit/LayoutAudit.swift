#if DEBUG
  import SwiftUI

  // Runs against isolated UI fixtures. Only Orbit's own view hierarchy is rendered.
  @MainActor func auditUI() {
    let directory = URL(fileURLWithPath: ".build/layout-audit")
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let name = "Orbit.Layouts." + UUID().uuidString
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    prefs.set([String](), forKey: "apps")
    prefs.set(
      "Read this line at your own pace.\n\nNext, tell the team what changed.\nThis script stays local.",
      forKey: "note")
    let state = OrbitState()
    let model = Shortcuts(defaults: prefs, trusted: { false })
    let view = NSHostingView(
      rootView: IslandView(state: state, toggle: {}, quit: {}).defaultAppStorage(prefs))
    let window = OrbitPanel()
    window.contentView = view
    window.setFrameTopLeftPoint(.init(x: 50, y: 800))
    window.orderFrontRegardless()
    var captures = 0
    var samples = [Double]()
    func settle(_ seconds: TimeInterval) {
      RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
    func flush(_ target: NSView) {
      window.setContentSize(target.fittingSize)
      target.layoutSubtreeIfNeeded()
      window.display()
    }
    func capture(_ label: String, _ target: NSView? = nil) {
      let v = target ?? view
      if window.contentView !== v { window.contentView = v }
      settle(0.07)
      flush(v)
      let rect = v.bounds
      if v === view {
        let expected = NSSize(
          width: state.expanded ? state.panelSize.width : state.notchWidth + 2 * NotchGeometry.wing,
          height: state.barHeight + (state.expanded ? state.panelSize.height : 0))
        precondition(
          abs(rect.width - expected.width) < 1 && abs(rect.height - expected.height) < 1,
          "\(label) got \(rect.size) wanted \(expected)")
      }
      let rep = v.bitmapImageRepForCachingDisplay(in: rect)!
      v.cacheDisplay(in: rect, to: rep)
      if ["idle-current", "idle-update", "expanded-current", "expanded-update"].contains(label) {
        // macOS can replace a custom Menu label with a stock title. Check the actual pixels.
        let scale = CGFloat(rep.pixelsWide) / rect.width
        let edge = (rect.width - state.notchWidth) / 2
        func hasPeach(_ x: CGFloat, _ y: CGFloat) -> Bool {
          guard let c = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
          else { return false }
          return c.redComponent > 0.89 && c.greenComponent > 0.56 && c.blueComponent < 0.78
        }
        precondition(hasPeach(edge - 12.5, 7) == state.updateAvailable, "Badge: " + label)
        let markX = edge - (state.expanded ? 74 : 24.5)
        precondition((-3...3).contains { hasPeach(markX + CGFloat($0), 8) },
                     "Orbit notch: " + label)
        precondition(!hasPeach(markX, 16), "Orbit centre: " + label)
      }
      try! rep.representation(using: .png, properties: [:])!.write(
        to: directory.appendingPathComponent(label + ".png"))
      captures += 1
    }
    state.notchWidth = 185
    for available in [false, true] {
      state.updateAvailable = available
      capture(available ? "idle-update" : "idle-current")
    }
    state.expanded = true
    settle(0.32)
    state.tab = .focus
    capture("expanded-update")
    for (gap, bar) in [(140, 22), (185, 32), (220, 38)] {
      state.notchWidth = CGFloat(gap)
      state.barHeight = CGFloat(bar)
      for tab in Tab.allCases {
        state.tab = tab
        capture("update-\(gap)-" + tab.rawValue)
      }
    }
    state.notchWidth = 185
    state.barHeight = 32
    state.updateAvailable = false
    state.tab = .focus
    capture("expanded-current")
    for large in [false, true] {
      let prefix = large ? "large-" : "base-"
      state.width = large ? 760 : 404
      state.height = large ? 540 : 215
      for tab in Tab.allCases {
        state.tab = tab
        capture(prefix + tab.rawValue)
      }
      state.tab = .tools
      for (i, tool) in Tool.allCases.enumerated() {
        state.tool = tool
        capture(prefix + String(format: "%02d", i))
      }
      state.workbench.pad.text = "monthly = 12.50\nannual = monthly * 12\nannual - 15%\n2.5 km to mi"
      state.workbench.cleanup.input = "  Mango  \nPear\n\nApple\nPear"
      state.workbench.developer.input = #"{"project":"Orbit","builds":[26,27]}"#
      for tool in [Tool.math, .cleanup, .developer] {
        state.tool = tool
        settle(0.25)
        capture(prefix + "filled-" + tool.rawValue)
      }
      state.tool = .compare
      let pair = state.workbench.comparison
      pair.left = "Launch checklist\nSend preview to 5 testers\nPublish today"
      pair.right = "Launch checklist\nSend preview to 15 testers\nReview feedback\nPublish tomorrow"
      capture(prefix + "compare-input")
      pair.result = try! TextComparison(pair.left, pair.right)
      capture(prefix + "compare-result")
      pair.left = ""
      pair.right = ""
      state.workbench.developer.action = .uuid
      state.tool = .developer
      capture(prefix + "uuid")
      state.workbench.developer.action = .detect
      state.workbench.pad.text = ""
      state.workbench.cleanup.input = ""
      state.workbench.developer.input = ""
      state.tool = nil
    }
    state.width = 404
    state.height = 215
    state.tab = .tools
    state.tool = .appearance
    for name in OrbitHighlight.presets {
      OrbitHighlight.shared.choose(name, in: nil)
      capture("settings-" + name)
    }
    OrbitHighlight.shared.chooseCustom(.black, in: nil)
    capture("settings-dark-custom")
    OrbitHighlight.shared.choose("Peach", in: nil)
    state.tool = nil
    let savedTools = state.myTools
    state.myTools = []
    capture("tools-empty")
    state.search = "notes"
    capture("tools-hidden-result")
    state.myTools = savedTools
    state.search = ""
    for (width, height) in [(760, 215), (404, 377), (560, 340), (404, 540), (760, 540), (404, 215)] {
      state.width = CGFloat(width)
      state.height = CGFloat(height)
      state.tab = .focus
      capture("duration-\(width)x\(height)")
    }
    state.quickActionIDs = ["tab:audio", "tool:Clipboard", "tool:Quick notes", "tab:focus", "tab:tools"]
    state.tab = .audio
    capture("custom-bar-audio")
    state.quickActionIDs = []
    capture("custom-bar-empty")
    state.quickActionIDs = QuickAction.defaults
    state.tab = .tools
    state.search =
      "No matches for this very long query that would usually leave the grid completely empty"
    capture("search-empty")
    state.search = ""
    state.tab = .music
    state.player.preview(
      .init(
        connected: true, title: String(repeating: "Long title ", count: 12),
        artist: String(repeating: "Long artist name ", count: 10), duration: 7200, position: 5030,
        playing: true))
    capture("music-long")
    state.width = 560
    state.height = 340
    capture("medium-music-long")
    // Use a local fixture for artwork. Never use the user's current track in captures.
    let cover = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
      func color(_ hex: Int) -> NSColor {
        NSColor(
          srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: 1)
      }
      NSGradient(colors: [0x24233e, 0xb56378, 0xffad68, 0xee7969, 0x393572].map(color))!
        .draw(in: rect, angle: 90)
      color(0xffdd9b).setFill()
      NSBezierPath(ovalIn: NSRect(x: 208, y: 212, width: 176, height: 176)).fill()
      for i in 0...6 {
        let path = NSBezierPath()
        path.move(to: .zero)
        for x in 0...512 {
          let t = CGFloat(x) / 512
          let y =
            255 - CGFloat(i * 33) + 42 * sin(5 * t + CGFloat(i)) + 17 * sin(10 * t - CGFloat(i))
          path.line(to: NSPoint(x: CGFloat(x), y: y))
        }
        path.line(to: NSPoint(x: 512, y: 0))
        color([0xd56656, 0x983f59, 0x803654, 0x622e54, 0x412753, 0x2a2346, 0x201934][i]).setFill()
        path.fill()
      }
      return true
    }
    state.player.preview(
      .init(
        connected: true, title: "Afterglow", artist: "Sunday Coast",
        duration: 237, position: 84, playing: true, artwork: cover, volume: 65,
        shuffling: true, repeating: false))
    state.toggleFocus()
    state.toggleFocus(at: Date().addingTimeInterval(398))
    for (width, height) in [
      (404, 215), (560, 340), (760, 540), (404, 540), (760, 215),
      (518, 257), (404, 301), (404, 377), (594, 419), (493, 419),
    ] {
      state.width = CGFloat(width)
      state.height = CGFloat(height)
      for tab in [Tab.music, .focus] {
        state.tab = tab
        capture("controls-\(width)x\(height)-\(tab.rawValue)")
      }
    }
    state.width = 760
    state.height = 540
    state.extendInterval()
    state.autoAdvance = true
    capture("controls-extended")
    state.autoAdvance = false
    state.resetFocus()
    state.tab = .music
    capture("controls-start")
    state.width = 404
    state.height = 245
    state.tab = .shelf
    state.addFiles(
      ["Cover.png", "Notes.txt", "Storyboard.pdf"].map { URL(fileURLWithPath: "/tmp/" + $0) })
    capture("controls-shelf")
    state.files = []
    state.height = 215
    state.player.disconnect()
    state.tab = .awake
    state.custom = true
    state.hours = 99
    state.minutes = 59
    capture("custom-long")
    state.awake = Session(duration: .minutes(5999), started: Date())
    capture("session-long")
    state.awake = Session(duration: .indefinite, started: Date())
    state.setKeepDisplayOn(false)
    settle(0.2)
    capture("session-screen-off")
    // Exercise all lid UI states without changing the machine’s lid policy.
    var lidEvent: ClosedLid.Notify?
    let launch = state.closedLid.launch
    state.closedLid.launch = { _, notify in lidEvent = notify; return {} }
    state.closedLid.set(true, session: state.awake)
    lidEvent?(.ready)
    settle(0.2)
    capture("session-lid-on")
    lidEvent?(.finished(.battery))
    settle(0.2)
    capture("session-lid-battery")
    state.closedLid.set(false, session: state.awake)
    state.closedLid.launch = launch
    state.awake = nil
    state.setKeepDisplayOn(true)
    state.awake = Session(duration: .indefinite, started: Date())
    settle(0.2)
    capture("session-screen-on")
    state.expanded = false
    settle(0.3)
    for width in [140, 185, 210] {
      state.notchWidth = CGFloat(width)
      state.barHeight = width == 140 ? 24 : 32
      capture("compact-\(width)")
    }
    state.expanded = true
    state.awake = nil
    state.custom = false
    state.tab = .focus
    settle(0.35)
    state.selectInterval(minutes: 120)
    capture("focus-long")
    state.toggleFocus()
    state.toggleFocus()
    capture("focus-paused")
    state.resetFocus()
    state.switchInterval()
    capture("break-ready")
    state.selectInterval(minutes: 7)
    state.toggleFocus()
    capture("break-running")
    state.resetFocus()
    state.switchInterval()
    state.selectInterval(minutes: 25)
    state.tab = .shelf
    state.addFiles(
      (0..<24).map {
        URL(
          fileURLWithPath:
            "/tmp/Orbit Test \($0) very long file name with spaces in the middle and some numbers 123456789.jpg"
        )
      })
    settle(0.32)
    capture("shelf-full")
    for i in 0..<60 {
      let start = ProcessInfo.processInfo.systemUptime
      state.tab = Tab.allCases[i % Tab.allCases.count]
      flush(view)
      let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
      if i >= 10 {
        samples.append(ms)
        print("Tab", state.tab.rawValue, ms)
      }
      settle(0.01)
    }
    samples.sort()
    print(
      "Warm tab layout and display requests, ms, n=\(samples.count): median \(samples[25]), p95 \(samples[47]), max \(samples.last!)"
    )
    state.panelLimit = CGSize(width: 496, height: 342)
    for tab in Tab.allCases {
      state.tab = tab
      capture("small-" + tab.rawValue)
      state.updateAvailable = true
      capture("small-update-" + tab.rawValue)
      state.updateAvailable = false
    }
    let drawer = NSHostingView(rootView: DrawerView(model: model, quit: {}))
    model.editing = true
    model.accessAttempted = true
    model.checkAgain()
    model.syncEnabled = true
    model.movePinsToOverflow()
    capture("editor-denied", drawer)
    model.editorLimit = 342
    capture("editor-short", drawer)
    precondition(drawer.fittingSize.height <= 342)
    model.syncEnabled = false
    model.clearDrawer()
    model.movePinsToOverflow()
    model.editing = false
    capture("drawer", drawer)
    window.orderOut(nil)
    print("Rendered \(captures) layouts in \(directory.path)")
  }
#endif
