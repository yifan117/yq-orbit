#if DEBUG
  import AppKit
  import SwiftUI
  import UniformTypeIdentifiers

  private actor PlaybackProbe {
    var commands: [PlaybackBridge.Request] = []

    func handle(_ request: PlaybackBridge.Request) async -> PlaybackBridge.Result {
      if request == .read {
        try? await Task.sleep(for: .seconds(1))
        return .unavailable
      }
      commands.append(request)
      return .delivered
    }
  }

  extension OrbitDelegate {
    private func checkNotchDismissal() async {
      let original = notchPointer
      defer { notchPointer = original }
      let caret = NSPoint(
        x: notch.frame.midX + state.notchWidth / 2 + 13,
        y: notch.frame.maxY - state.barHeight / 2)
      notchPointer = { caret }
      precondition(!state.openNotchOnHover)
      defer { state.openNotchOnHover = false }
      // Deliver actual AppKit clicks to the hosting view without moving the system cursor.
      func clickHeader(left: Bool = false) {
        let target = left ? NSPoint(x: 2 * notch.frame.midX - caret.x, y: caret.y) : caret
        let point = notch.convertPoint(fromScreen: target)
        func event(_ type: NSEvent.EventType) -> NSEvent {
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: notch.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        }
        NSApp.postEvent(event(.leftMouseUp), atStart: true)
        NSApp.sendEvent(event(.leftMouseDown))
      }
      enterNotch()
      try? await Task.sleep(for: .milliseconds(350))
      precondition(!state.hovering && !state.panelMounted, "Hover opened the notch by default")
      clickHeader()
      try? await Task.sleep(for: .milliseconds(350))
      precondition(state.expanded && pinnedIsland)
      clickHeader()
      try? await Task.sleep(for: .milliseconds(50))
      precondition(!state.expanded, "Caret failed to start collapse")
      clickHeader(left: true)
      try? await Task.sleep(for: .milliseconds(350))
      precondition(state.expanded && pinnedIsland, "Rapid click during collapse was lost")
      clickHeader()
      try? await Task.sleep(for: .milliseconds(350))
      precondition(!state.panelMounted)
      notchPointer = { NSPoint(x: caret.x, y: caret.y - 100) }
      exitNotch()
      notchPointer = { caret }
      state.openNotchOnHover = true
      enterNotch()
      precondition(state.hovering)
      state.openNotchOnHover = false
      try? await Task.sleep(for: .milliseconds(350))
      precondition(!state.hovering && !state.panelMounted, "Pending hover ignored preference change")
      state.openNotchOnHover = true
      enterNotch()
      notchPointer = { NSPoint(x: caret.x, y: caret.y - 100) }
      try? await Task.sleep(for: .milliseconds(350))
      precondition(!state.hovering && !state.panelMounted, "Stale hover opened after pointer left")
      notchPointer = { caret }
      enterNotch()
      clickHeader(left: true)
      try? await Task.sleep(for: .milliseconds(350))
      precondition(state.expanded && pinnedIsland && !hoverIsland, "Hover overrode explicit click")
      dismissTransientPanels()
      try? await Task.sleep(for: .milliseconds(350))
      enterNotch()
      try? await Task.sleep(for: .milliseconds(480))
      precondition(state.expanded && hoverIsland)
      clickHeader()
      try? await Task.sleep(for: .milliseconds(350))
      for _ in 0..<3 {
        exitNotch()
        enterNotch()
      }
      try? await Task.sleep(for: .milliseconds(520))
      guard !state.expanded && !state.hovering && !state.panelMounted && !pinnedIsland else {
        print("FAIL: stationary pointer reopened the notch after caret dismissal")
        exit(1)
      }
      notchPointer = { NSPoint(x: caret.x, y: caret.y - 100) }
      exitNotch()
      notchPointer = { caret }
      enterNotch()
      try? await Task.sleep(for: .milliseconds(480))
      precondition(state.expanded && hoverIsland)
      // A drop can select Shelf while the hover dismissal is already pending.
      let outside = NSPoint(x: caret.x, y: notch.frame.minY - 50)
      notchPointer = { outside }
      exitNotch()
      state.select(.shelf, reduceMotion: true)
      try? await Task.sleep(for: .milliseconds(520))
      precondition(state.expanded && state.panelMounted, "Pointer exit closed Shelf")
      dismissTransientPanels()
      precondition(state.expanded, "Finder mouse-down closed Shelf")
      notchPointer = { caret }
      clickHeader()
      try? await Task.sleep(for: .milliseconds(350))
      guard !state.panelMounted else { print("FAIL: second caret click"); exit(1) }
      clickHeader()
      try? await Task.sleep(for: .milliseconds(350))
      guard state.expanded && pinnedIsland else { print("FAIL: compact header click"); exit(1) }
      dismissTransientPanels()
      precondition(state.expanded && pinnedIsland, "Outside click closed pinned Shelf")
      editFromNotch()
      try? await Task.sleep(for: .milliseconds(350))
      precondition(drawerOpen && state.expanded && !drawer.frame.intersects(notch.frame))
      dismissTransientPanels()
      precondition(!drawerOpen && state.expanded, "Drawer dismissal closed Shelf")
      state.select(.awake, reduceMotion: true)
      dismissTransientPanels()
      try? await Task.sleep(for: .milliseconds(350))
      precondition(!state.panelMounted, "Outside click failed after switching away from Shelf")
      print("Passed caret dismissal, hover re-entry, Shelf persistence and outside clicks.")
    }

    // Simulate boundary crossings in Orbit only. No global cursor movements.
    private func checkDrawer() async {
      func wait(_ ms: Int = 230) async { try? await Task.sleep(for: .milliseconds(ms)) }
      guard let button = status.button, let window = button.window
      else { preconditionFailure("No status button") }
      if let slot = caretFrame {
        print("Caret slot", slot, "button", button.bounds)
        precondition(slot.width >= button.bounds.width && slot.height >= button.bounds.height)
        precondition(slot.contains(window.convertToScreen(button.convert(button.bounds, to: nil))))
      } else {
        print("System hid slot, verifying notch fallback")
      }
      func checkVisible(_ mode: DrawerInteraction.Mode) async {
        // AppKit can defer its first animation frame during a cold launch.
        for _ in 0..<10 {
          if drawer.alphaValue > 0.98 { break }
          await wait(20)
        }
        precondition(interaction.mode == mode)
        precondition(
          drawer.isVisible && drawer.alphaValue > 0.98 && !drawer.ignoresMouseEvents,
          "Drawer \(mode), visible \(drawer.isVisible), alpha \(drawer.alphaValue), ignores events \(drawer.ignoresMouseEvents)"
        )
        precondition(drawer.frame.width > 48 && drawer.frame.height >= 42)
        let anchor = caretFrame ?? notch.frame
        precondition(drawer.frame.maxY <= anchor.minY + 1)
        if caretFrame == nil { precondition(abs(drawer.frame.midX - notch.frame.midX) <= 1) }
      }
      func checkClosed() {
        precondition(!drawer.isVisible && !drawerOpen && !shortcuts.editing)
        precondition(interaction.pending == nil)
      }
      if shortcuts.openOnHover {
        drawerEvent(.enterCaret)
        drawerEvent(.leaveCaret)
        await wait(320)
        checkClosed()
        drawerEvent(.enterCaret)
        guard let dwell = interaction.pending else { preconditionFailure("No hover timer") }
        resolveDrawerDelay(dwell, pointer: .caret)
        await wait()
        await checkVisible(.preview)
        drawerEvent(.leaveCaret)
        await wait(110)
        drawerEvent(.enterDrawer)
        await wait(410)
        await checkVisible(.preview)
        drawerEvent(.leaveDrawer)
        drawerEvent(.enterCaret)
        button.performClick(nil)
        drawerEvent(.leaveCaret)
        await wait(410)
        await checkVisible(.pinned)
        button.performClick(nil)
        await wait(320)
        checkClosed()
        drawerEvent(.leaveCaret)
      }
      drawerEvent(.enterCaret)
      button.performClick(nil)
      await wait(320)
      await checkVisible(.pinned)
      let regularHeight = drawer.frame.height
      shortcuts.edit()
      await wait()
      await checkVisible(.editor)
      precondition(drawer.frame.height > 245 && drawer.frame.width >= 310)
      shortcuts.done()
      await wait()
      await checkVisible(.pinned)
      precondition(drawer.frame.height == regularHeight)
      drawerEvent(.edit)
      await wait()
      closePanels()
      drawerEvent(.click)
      await wait()
      await checkVisible(.pinned)
      precondition(!shortcuts.editing && drawer.frame.height == regularHeight)
      for _ in 0..<12 {
        drawerEvent(.click)
        await wait(25)
        drawerEvent(.click)
        await wait(25)
      }
      await wait()
      await checkVisible(.pinned)
      closePanels()
      await wait()
      checkClosed()
      editFromNotch()
      await wait()
      await checkVisible(.editor)
      precondition(abs(drawer.frame.midX - notch.frame.midX) <= 1)
      closePanels()
      await wait()
      checkClosed()
      print("Drawer hover, crossing, click, editor, reversal and rapid fade checks passed")
    }

    // Interactive desktop required. Do not touch a user's shortcut preferences.
    // Exercise the visible, default-size controls through AppKit hit testing.
    private func clickPanel(_ window: NSWindow, x: CGFloat, fromTop: CGFloat, settle: Int = 140) async {
      func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type,
          location: NSPoint(x: x, y: window.frame.height - fromTop),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1,
          clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
      }
      NSApp.postEvent(event(.leftMouseUp), atStart: true)
      NSApp.sendEvent(event(.leftMouseDown))
      try? await Task.sleep(for: .milliseconds(settle))
    }

    // Hit the edges of the transport controls through AppKit. A slow metadata
    // reply must not hold up a press, even on the first click in a new panel.
    private func exercisePlaybackClicks() async {
      let panel = OrbitPanel()
      defer { panel.orderOut(nil) }
      for source in MusicApp.allCases {
        for big in [false, true] {
          let log = PlaybackProbe()
          let player = Player(isRunning: { _ in true }, run: { app, request in
            precondition(source == app)
            return await log.handle(request)
          })
          player.select(source)
          player.preview(.init(connected: true, title: "Afterglow", artist: "Sunday Coast",
            duration: 237, position: 84, playing: true, volume: big ? 65 : nil,
            shuffling: big ? true : nil, repeating: big ? false : nil))
          let layout = ControlLayout(width: big ? 522 : 366, height: big ? 263 : 138)
          let host = NSHostingView(rootView: Group {
            if big {
              ExpandedMusic(state: state, player: player, layout: layout)
            } else {
              MusicView(player: player, state: state)
            }
          }.buttonStyle(.plain).frame(width: layout.width, height: layout.height))
          panel.contentView = host
          panel.setContentSize(host.fittingSize)
          panel.orderFrontRegardless()
          try? await Task.sleep(for: .milliseconds(200))
          let y: CGFloat = big ? 179 : 85
          let xs: [CGFloat] = big ? [287, 382, 451, 362] : [95, 171, 227, 151]
          for x in xs {
            await clickPanel(panel, x: x, fromTop: y, settle: 45)
          }
          let commands = await log.commands
          precondition(commands == [.previous, .playPause, .next, .playPause],
            "Missed transport press: \(source) expanded=\(big) got \(commands)")
          precondition(player.playback.playing)
          panel.contentView = nil
          player.shutdown()
        }
      }
      print("Rapid Spotify and Music transport clicks passed in both layouts.")
    }

    private func exerciseAwakeSwitches() async {
      // Verify the live switches while substituting a simulated lid controller.
      let lid = state.closedLid
      let original = lid.launch
      defer { lid.launch = original }
      var notify: ClosedLid.Notify?
      lid.launch = { _, event in
        notify = event
        return {}
      }
      func click(_ x: CGFloat, _ y: CGFloat) async {
        await clickPanel(notch, x: x, fromTop: state.barHeight + y)
      }
      precondition(state.tab == .awake && state.awake == nil && state.keepDisplayOn)
      await click(366, 164)
      precondition(lid.status == .selected && state.keepDisplayOn)
      await click(171, 164)
      precondition(lid.selected && !state.keepDisplayOn)
      await click(347, 83)
      precondition(lid.status == .starting && state.awake != nil)
      notify?(.ready)
      await click(288, 164)
      precondition(lid.status == .stopping && state.awake != nil)
      notify?(.finished(.stopped))
      await click(171, 164)
      precondition(!lid.selected && state.keepDisplayOn)
      await click(347, 83)
      precondition(state.awake == nil && lid.status == .off)
      print("Independent display and simulated closed-lid switches passed.")
    }

    private func exerciseFocusControls() async {
      func click(_ x: CGFloat, _ y: CGFloat) async {
        await clickPanel(notch, x: x, fromTop: state.barHeight + 51 + y)
      }
      await click(331, 65) // one minute more
      precondition(state.focusLength == 26, "Custom interval control did not respond")
      await click(30, 65)
      precondition(state.focusLength == 25, "One minute less")
      await click(331, 65)
      await click(105, 125)
      precondition(state.focusEnd != nil, "Start focus")
      await click(105, 125)
      precondition(state.pausedSeconds != nil, "Pause")
      await click(105, 125)
      precondition(state.focusEnd != nil, "Resume")
      await click(204, 125)
      precondition(!state.intervalBusy && state.focusLeft == 1560, "Reset")
      await click(311, 125)
      precondition(state.onBreak, "Switch to break")
      await click(150, 95)
      precondition(state.intervalMinutes == 10)
      await click(105, 125)
      precondition(state.focusEnd != nil)
      await click(204, 125)
      await click(311, 125)
      precondition(!state.onBreak && state.intervalMinutes == 26 && !state.intervalBusy)
      print("Focus, custom time, pause, resume, reset and break clicks passed")
    }

    private func exerciseSharedControls() async {
      func settle() async { try? await Task.sleep(for: .milliseconds(360)) }
      func click(_ x: CGFloat, _ y: CGFloat) async {
        await clickPanel(notch, x: x, fromTop: state.barHeight + 51 + y)
      }
      state.width = 760
      state.height = 540
      state.select(.music, reduceMotion: true)
      state.selectInterval(minutes: 25)
      await settle()
      precondition(state.player.viewers.count == 1)
      await click(675, 433)
      precondition(state.focusEnd != nil, "Music timer start")
      await click(88, 433)
      await settle()
      precondition(state.tab == .focus && state.player.viewers.count == 1)
      await click(633, 302)
      precondition(state.sessionMinutes == 30 && state.focusLength == 25, "Add five minutes")
      await click(455, 302)
      guard let seconds = state.pausedSeconds else { preconditionFailure("Pause from Focus") }
      state.width = 560
      state.height = 340
      await settle()
      precondition(state.pausedSeconds == seconds && state.player.viewers.isEmpty)
      state.width = 760
      state.height = 540
      await settle()
      await click(705, 302)
      precondition(!state.intervalBusy && state.focusLeft == 1500, "Restore original duration")
      await click(100, 433)
      await settle()
      precondition(state.tab == .music && state.player.viewers.count == 1)
      state.width = 404
      state.height = 215
      state.select(.awake, reduceMotion: true)
      await settle()
      precondition(state.player.viewers.isEmpty)
      print("Shared timer, player visibility, resizing and cross-tab clicks passed")
    }

    private func exerciseLocalTools() async {
      func editors(_ view: NSView) -> [NSTextView] {
        if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return [text] }
        return view.subviews.flatMap { editors($0) }
      }
      func settle() async { try? await Task.sleep(for: .milliseconds(340)) }
      let bench = state.workbench
      for (tool, inputs) in [(Tool.math, ["x = 5\nx + 10%"]), (.cleanup, [" a \na\nb"]),
        (.developer, [#"{"key":"value"}"#]), (.compare, ["apple", "orange"])] {
        state.tool = tool
        await settle()
        let fields = editors(notch.contentView!)
        precondition(fields.count == inputs.count, "Missing editor on \(tool)")
        for (index, value) in inputs.enumerated() {
          let field = fields[index]
          precondition(notch.makeFirstResponder(field))
          field.insertText(value, replacementRange: NSRange(location: 0, length: 0))
        }
        await settle()
        switch tool {
        case .math: precondition(bench.pad.answers.last?.text == "5.5")
        case .cleanup:
          precondition(bench.cleanup.input == inputs[0])
          await clickPanel(notch, x: 385, fromTop: state.barHeight + 51 + 301)
          precondition(bench.cleanup.input == "a\nb", "Use result did not apply the cleaned text")
        case .developer: precondition(bench.developer.input == inputs[0])
        case .compare:
          await clickPanel(notch, x: 490, fromTop: state.barHeight + 51 + 301)
          await settle()
          precondition(bench.comparison.result?.added == 1 && bench.comparison.result?.removed == 1)
        default: break
        }
      }
      state.tool = .world
      await settle()
      await clickPanel(notch, x: 275, fromTop: state.barHeight + 51 + 83)
      precondition(bench.planner.instant != nil, "World time slider did not update")
      state.tool = .math
      await settle()
      precondition(editors(notch.contentView!).first?.string == bench.pad.text)
      print("Native tool editors, cleanup preview, comparison, world slider and draft retention passed")
    }

    private func checkFilePanels() async {
      let panels = OrbitFilePanels.shared
      let originalFiles = state.files
      let originalTab = state.tab
      func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 {
          if condition() { return }
          try? await Task.sleep(for: .milliseconds(50))
        }
        preconditionFailure("File panel did not settle")
      }
      state.select(.shelf, reduceMotion: true)
      toggleIsland()
      await waitFor { state.panelMounted }
      state.pickFiles()
      guard let open = panels.active as? NSOpenPanel else { preconditionFailure("No Shelf picker") }
      await waitFor { open.isVisible }
      precondition(NSApp.modalWindow == nil && open.allowsMultipleSelection && open.canChooseDirectories)
      shortcuts.addApplication()
      precondition(panels.active === open && open.message.contains("Shelf"))
      toggleIsland()
      await waitFor { !state.panelMounted }
      precondition(open.isVisible)
      toggleIsland()
      await waitFor { state.panelMounted }
      open.cancel(nil)
      await waitFor { panels.active == nil }
      precondition(state.files == originalFiles && state.expanded)

      let input = URL(fileURLWithPath: "example.txt")
      state.export(input, as: .zip)
      guard let save = panels.active else { preconditionFailure("No export picker") }
      await waitFor { save.isVisible }
      precondition(NSApp.modalWindow == nil && save.nameFieldStringValue == "example copy.zip")
      toggleIsland()
      await waitFor { !state.panelMounted }
      save.cancel(nil)
      await waitFor { panels.active == nil }
      precondition(state.files == originalFiles)
      state.select(originalTab, reduceMotion: true)
      print("Open and Save panels stayed modeless through duplicate requests, collapse and cancellation")
    }

    func smokeTest() async {
      func settle() async { try? await Task.sleep(for: .milliseconds(350)) }
      precondition(!state.expanded && !state.panelMounted, "Notch should launch collapsed")
      closePanels()
      await settle()
      precondition(
        notch.isVisible && notch.frame.height == state.barHeight,
        "Compact frame: \(notch.frame), bar \(state.barHeight)")
      func checkAttachment() {
        guard let screen else { preconditionFailure("No screen") }
        let expected = NotchGeometry(screen: screen).frame(expanded: state.expanded)
        let frame = notch.frame
        print("Orbit frame", frame, "level", notch.level.rawValue, "screen", screen.frame)
        precondition(frame.maxY == screen.frame.maxY)
        precondition(abs(frame.midX - expected.midX) <= 0.5)
        precondition(notch.level > .statusBar)
      }
      checkAttachment()
      await checkFilePanels()
      if CommandLine.arguments.contains("--dialogs-only") {
        NSApp.terminate(nil)
        return
      }
      precondition(responds(to: NSSelectorFromString("mouseEntered:")))
      precondition(responds(to: NSSelectorFromString("mouseExited:")))
      state.hovering = true
      try? await Task.sleep(for: .milliseconds(150))
      toggleIsland()
      await settle()
      checkAttachment()
      precondition(notch.frame.height == state.barHeight + NotchGeometry.bodyHeight)
      let initial = notch.frame
      let updates = OrbitUpdates.shared
      var reviews = 0
      updates.reviewProbe = { reviews += 1 }
      updates.previewOffer("0.2.6 (build 30)")
      await settle()
      precondition(state.updateAvailable && notch.frame.maxY == initial.maxY)
      precondition(notch.frame.height == initial.height + NotchGeometry.updateRow)
      await clickPanel(notch, x: notch.frame.width - 55, fromTop: notch.frame.height - 33)
      precondition(reviews == 1, "The review strip didn't reach the updater")
      precondition(!state.expanded && !state.panelMounted && notch.frame.height == state.barHeight)
      updates.standardUserDriverWillFinishUpdateSession()
      updates.reviewProbe = nil
      toggleIsland()
      await settle()
      // The state change and the window resize land on separate run loop turns.
      for _ in 0..<20 where state.updateAvailable || notch.frame != initial {
        try? await Task.sleep(for: .milliseconds(25))
      }
      precondition(!state.updateAvailable && notch.frame == initial, "Update strip did not restore panel")
      print("Live offer, review click and panel restoration passed")
      state.width = 760
      state.height = 540
      await settle()
      let previousTab = state.tab
      precondition(notch.frame.height >= 540)
      updates.standardUserDriverWillShowModalAlert()
      precondition(notch.frame.height == state.barHeight && !state.panelMounted && !pinnedIsland)
      let alert = NSAlert()
      alert.messageText = "Orbit update window test"
      alert.addButton(withTitle: "OK")
      let modal = NSApp.beginModalSession(for: alert.window)
      _ = NSApp.runModalSession(modal)
      precondition(notch.worksWhenModal && NSApp.modalWindow === alert.window)
      enterNotch()
      toggleIsland()
      _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
      precondition(!state.expanded && !state.hovering && !notch.frame.intersects(alert.window.frame))
      NSApp.endModalSession(modal)
      alert.window.orderOut(nil)
      state.width = 404
      state.height = 215
      toggleIsland()
      await settle()
      precondition(state.expanded && state.tab == previousTab && notch.frame == initial)
      precondition(!notch.worksWhenModal)
      print("Maximum notch clears modal alert, suppresses hover and reopens after dismissal")
      for tab in [Tab.music, .focus, .awake] {
        state.select(tab, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        await settle()
        precondition(state.tab == tab && state.departingTab == nil)
        if tab == .focus { await exerciseFocusControls() }
        checkAttachment()
      }
      await exerciseSharedControls()
      await exercisePlaybackClicks()
      await exerciseAwakeSwitches()
      state.select(.tools, reduceMotion: true)
      await settle()
      precondition(
        notch.frame.width >= 540 && notch.frame.height == state.barHeight + state.bodyHeight)
      checkAttachment()
      await clickPanel(notch, x: 438, fromTop: state.barHeight + 24)
      await settle()
      precondition(state.tool == .appearance, "Settings gear")
      for enabled in [true, false] {
        await clickPanel(notch, x: notch.frame.width - 47, fromTop: state.barHeight + 192)
        precondition(state.openNotchOnHover == enabled, "Open notch on hover switch")
      }
      await clickPanel(notch, x: 330, fromTop: state.barHeight + 149)
      precondition(OrbitHighlight.shared.choice == "Mint", "Mint highlight")
      await clickPanel(notch, x: 467, fromTop: state.barHeight + 149)
      await clickPanel(notch, x: 467, fromTop: state.barHeight + 187)
      precondition(OrbitHighlight.shared.choice == "Custom", "Custom highlight apply")
      precondition(!NSApp.windows.contains { $0 is NSColorPanel && $0.isVisible })
      print("Custom palette applied inline without a floating colour panel")
      OrbitHighlight.shared.choose("Peach", in: nil)
      await clickPanel(notch, x: 374, fromTop: state.barHeight + 113)
      await settle()
      precondition(state.tool == nil, "Edit My tools")
      await clickPanel(notch, x: 85, fromTop: state.barHeight + 162)
      precondition(!state.myTools.contains(.apps), "Remove from My tools")
      await clickPanel(notch, x: 85, fromTop: state.barHeight + 162)
      precondition(state.myTools.last == .apps, "Add to My tools")
      await clickPanel(notch, x: 401, fromTop: state.barHeight + 121)
      precondition(state.myTools == Tool.starterTools, "Restore tools")
      await clickPanel(notch, x: 506, fromTop: state.barHeight + 121)
      print("Settings, highlight, add, remove and restore My tools passed")
      for item in Tool.allCases {
        precondition(
          NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) != nil,
          item.rawValue)
        state.tool = item
        try? await Task.sleep(for: .milliseconds(110))
      }
      await exerciseLocalTools()
      state.tool = nil
      for tab in Tab.allCases {
        desktop.detach(tab)
        await settle()
        precondition(desktop.detached.isVisible)
        precondition(NSScreen.screens.contains { $0.visibleFrame.contains(desktop.detached.frame) })
        if tab == .focus {
          let panel = desktop.detached
          let width = panel.frame.width
          if let view = panel.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(
              to: URL(fileURLWithPath: ".build/layout-audit/detached-focus.png"))
          }
          // Centre of Stats & stopwatch with the slider and presets both visible.
          await clickPanel(panel, x: width * 0.63, fromTop: panel.frame.height * 0.373)
          await settle()
          precondition(panel.isVisible && panel.frame.width > width, "Detached stats navigation")
          precondition(state.tool == nil && !state.expanded, "Stats leaked to the notch")
          print("Detached Focus to Stats & stopwatch passed")
        }
        desktop.closeDetached()
        precondition(!desktop.detached.isVisible && desktop.detached.contentView == nil)
      }
      let previousPins = state.quickActionIDs
      state.quickActionIDs = ["tab:music"]
      OrbitAccount.shared.draft = "Unsent feedback"
      for tab in Tab.allCases {
        state.select(tab, reduceMotion: true)
        state.search = "previous search"
        state.tool = .clock
        state.expanded = true
        let presentation = state.presentationID
        pinnedIsland = false
        hoverIsland = true
        exitNotch()
        state.openTools(.suggestions)
        try? await Task.sleep(for: .milliseconds(470))
        precondition(state.expanded && state.presentationID == presentation && pinnedIsland)
        precondition(state.tab == .tools && state.tool == .suggestions && state.search.isEmpty)
        precondition(OrbitAccount.shared.draft == "Unsent feedback")
        precondition(state.quickActionIDs == ["tab:music"])
      }
      state.quickActionIDs = previousPins
      OrbitAccount.shared.draft = ""
      print("Suggestions from all tabs, hidden Tools, hover exit and draft retention passed")
      state.openTools(nil)
      await settle()
      precondition(state.expanded && state.tab == .tools && state.tool == nil)
      precondition(notch.firstResponder is NSTextView, "Search field missed palette focus")
      print("Tools pages, symbols, layout, popover and palette passed")
      state.select(.shelf, reduceMotion: true)
      precondition(state.tab == .shelf && state.departingTab == nil)
      state.select(.awake, reduceMotion: true)
      toggleIsland()
      try? await Task.sleep(for: .milliseconds(60))
      toggleIsland()
      await settle()
      precondition(state.expanded && state.panelMounted)
      toggleIsland()
      await settle()
      precondition(!state.panelMounted && notch.frame.height == state.barHeight)
      checkAttachment()
      toggleIsland()
      await settle()
      toggleIsland()
      try? await Task.sleep(for: .milliseconds(40))
      // The pending completion is stale even though SwiftUI observes no
      // net change in expanded after these two events.
      toggleIsland()
      closePanels()
      await settle()
      precondition(!state.panelMounted && notch.frame.height == state.barHeight,
                   "Interrupted close left an invisible panel")
      await checkNotchDismissal()
      await checkDrawer()
      state.choice = .indefinite
      state.toggleAwake()
      precondition(state.lease.heldBySystem && state.displayLease.heldBySystem)
      state.setKeepDisplayOn(false)
      displayChanged()
      precondition(state.lease.heldBySystem && !state.displayLease.active)
      state.setKeepDisplayOn(true)
      // Deliver to this observer directly without posting a system sleep event.
      suspend()
      displayChanged()
      precondition(!state.lease.active && !state.displayLease.active)
      precondition(!drawer.isVisible && !state.expanded)
      print("Passed panel, tab, interrupted close, drawer and sleep cancellation checks.")
      NSApp.terminate(nil)
    }
  }
#endif
