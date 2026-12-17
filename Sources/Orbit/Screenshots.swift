#if DEBUG
  import SwiftUI

  // Capture only Orbit's own views using isolated preferences and no user files.
  @MainActor func captureScreenshots() {
    let state = OrbitState()
    let island = NSHostingView(rootView: IslandView(state: state, toggle: {}, quit: {}))
    let name = "Orbit.Preview." + UUID().uuidString
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    prefs.set([String](), forKey: "apps")
    let shortcuts = Shortcuts(defaults: prefs)
    for item in shortcuts.items { shortcuts.place(item, .overflow) }
    let drawer = NSHostingView(rootView: DrawerView(model: shortcuts, quit: {}))
    let directory = URL(fileURLWithPath: "docs/screenshots")
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let window = OrbitPanel()
    func capture(_ view: NSView, _ filename: String) {
      window.contentView = view
      window.setContentSize(view.fittingSize)
      window.setFrameTopLeftPoint(NSPoint(x: 40, y: 600))
      window.orderFrontRegardless()
      RunLoop.current.run(until: Date().addingTimeInterval(0.36))
      window.setContentSize(view.fittingSize)
      view.layoutSubtreeIfNeeded()
      window.display()
      let rect = view.bounds
      print(filename, rect.size)
      let rep = view.bitmapImageRepForCachingDisplay(in: rect)!
      view.cacheDisplay(in: rect, to: rep)
      try! rep.representation(using: .png, properties: [:])!.write(
        to: directory.appendingPathComponent(filename + ".png"))
      window.orderOut(nil)
    }
    if CommandLine.arguments.contains("--caret-only") {
      // Render the real drawer with isolated placements and only built-in items.
      // Avoid enumerating running apps or changing the Mac's status bar.
      shortcuts.mergeMenuBarApps(Shortcut.menuExtras.map(\.item))
      for item in shortcuts.items {
        shortcuts.place(item, ["sound", "bluetooth", "nowPlaying"].contains(item.id) ? .overflow : .bar)
      }
      capture(drawer, "caret-overflow")
      shortcuts.editing = true
      capture(drawer, "caret-editor")
      return
    }
    state.notchWidth = 185
    state.awake = Session(duration: .indefinite, started: Date())
    capture(island, "compact")
    state.awake = nil
    state.expanded = true
    capture(island, "awake")
    state.tab = .focus
    capture(island, "focus")
    state.tab = .music
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    state.player.preview(
      .init(
        connected: true, title: "Sunset Lover", artist: "Petit Biscuit",
        duration: 237, position: 84, playing: true))
    capture(island, "music")
    state.player.disconnect()
    state.tab = .shelf
    capture(island, "shelf")
    state.tab = .tools
    capture(island, "tools")
    state.width = 560
    state.height = 540
    capture(island, "tools-coffee")
    state.width = 404
    state.height = 215
    OrbitAccount.shared.draft = "Could I start a Focus timer by dropping a task onto the notch?"
    state.tool = .suggestions
    capture(island, "suggestions")
    state.tool = .clock
    state.completions = [1, 1, 3, 4, 4, 4, 5, 5, 6, 6, 6, 6, 7].map {
      Date().addingTimeInterval(Double($0 - 7) * 86400)
    }
    capture(island, "progress")
    capture(drawer, "overflow")
    shortcuts.editing = true
    capture(drawer, "placement")
    shortcuts.clearDrawer()
    shortcuts.editing = false
    capture(drawer, "empty")
  }
#endif
