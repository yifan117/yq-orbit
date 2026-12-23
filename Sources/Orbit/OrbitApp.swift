import AppKit
import Combine
import SwiftUI

@main enum OrbitApp {
  // The licence window needs standard text shortcuts before the notch unlocks.
  @MainActor private static func installEditMenu() {
    let menu = NSMenu()
    let edit = NSMenu(title: "Edit")
    for (name, selector, key) in [
      ("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
      ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: name, action: NSSelectorFromString(selector), keyEquivalent: key)
    }
    let application = NSMenu(title: "Orbit")
    let quit = application.addItem(withTitle: "Quit Orbit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    quit.target = NSApp
    menu.addItem(withTitle: "Orbit", action: nil, keyEquivalent: "").submenu = application
    let file = NSMenu(title: "File")
    file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    menu.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file
    menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    NSApp.mainMenu = menu
  }

  @MainActor static func main() {
    if CommandLine.arguments.dropFirst().first == LidWatch.argument {
      LidWatch.main(CommandLine.arguments)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    installEditMenu()
    #if DEBUG
      if CommandLine.arguments.contains("--check-menu-settings") {
        guard AXIsProcessTrusted(), let pid = MenuBarSettings.settingsPID(),
          let pane = MenuBarSettings.snapshot(pid: pid)
        else {
          print("Menu Bar unavailable", AXIsProcessTrusted(), MenuBarSettings.settingsPID() as Any)
          return
        }
        for item in Shortcuts().items {
          switch pane.lookup(item) {
          case .control(let c): print(item.name, MenuBarSettings.value(c) as Any)
          case .absent: print(item.name, "no switch")
          case .uncertain: print(item.name, "unresolved")
          }
        }
        return
      }
      if CommandLine.arguments.contains("--audit-notch") {
        auditNotch()
        return
      }
      if CommandLine.arguments.contains("--audit-ui") {
        auditUI()
        return
      }
      if CommandLine.arguments.contains("--screenshots") {
        captureScreenshots()
        return
      }
    #endif
    let lock: LaunchLock?
    if Bundle.main.object(forInfoDictionaryKey: "OrbitBuildChannel") as? String == "customer",
      Bundle.main.bundleIdentifier == "com.yifan117.Orbit" {
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("com.yifan117.Orbit.launch")
      guard let acquired = LaunchLock(file: file) else { return }
      lock = acquired
    } else {
      lock = nil
    }
    let delegate = OrbitDelegate()
    app.delegate = delegate
    withExtendedLifetime((delegate, lock)) { app.run() }
  }
}

final class OrbitPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  private let wrapsCamera: Bool

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    if wrapsCamera { return frameRect }
    return super.constrainFrameRect(frameRect, to: screen)
  }

  init(wrapsCamera: Bool = false) {
    self.wrapsCamera = wrapsCamera
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    becomesKeyOnlyIfNeeded = true
    isOpaque = false
    backgroundColor = .clear
    hasShadow = !wrapsCamera
    hidesOnDeactivate = false
    // isFloatingPanel resets the window level. Set our final level last.
    isFloatingPanel = true
    level =
      wrapsCamera ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) : .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    animationBehavior = .none
    isReleasedWhenClosed = false
  }
}

@MainActor final class OrbitDelegate: NSObject, NSApplicationDelegate {
  let state = OrbitState()
  lazy var desktop = DesktopController(self)
  let shortcuts = Shortcuts()
  let notch = OrbitPanel(wrapsCamera: true), drawer = OrbitPanel()
  let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  var pins = [String: NSStatusItem]()
  private weak var caretView: NSView?
  var subscriptions = Set<AnyCancellable>()
  var tracking = [Any]()
  var pendingOpen: DispatchWorkItem?
  var pendingClose: DispatchWorkItem?
  private(set) var interaction = DrawerInteraction()
  private var drawerDelay: DispatchWorkItem?
  var drawerOpen: Bool { interaction.isOpen }
  private var drawerTransitionID = 0
  private var anchoredToNotch = false
  private var dismissedAtNotch = false
  var notchPointer: () -> NSPoint = { NSEvent.mouseLocation }
  var hoverIsland = false
  var pinnedIsland = false
  private var shelfOpen: Bool { state.expanded && state.tab == .shelf }
  var layoutScheduled = false

  // Launch Services can deliver an open event before the panel is mounted.
  private var pendingDestination: IslandDestination?

  func application(_ application: NSApplication, open urls: [URL]) {
    guard urls.count == 1, let destination = IslandDestination(url: urls[0]) else { return }
    if !didFinishSetup {
      pendingDestination = destination
    } else {
      navigate(to: destination)
    }
  }

  private var didFinishSetup = false

  private func navigate(to destination: IslandDestination) {
    switch destination {
    case .appearance: desktop.palette(tool: .appearance)
    case .tabs: QuickBarEditor.shared.show(state)
    case .tools: desktop.palette()
    case .clipboard: state.openTools(.clipboard)
    case .tiling: desktop.palette(tool: .windows)
    case .capture: state.openTools(.capture) // Show the button. Only its click starts capture.
    case .bar:
      guard NSApp.modalWindow == nil, desktop.unlockTime == nil else { return }
      editFromNotch()
    case .shelf: desktop.palette(tab: .shelf)
    case .audio: desktop.palette(tool: .sound)
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    OrbitUpdates.shared.prepareForUpdateWindow = { [weak self] in
      self?.prepareForModalWindow()
    }
    OrbitUpdates.shared.reportBlockedCheck = { [weak self] in
      self?.desktop.show("arrow.triangle.2.circlepath", "Update check busy. Try again in a moment.")
    }
    OrbitUpdates.shared.start()
    drawer.level = .statusBar
    status.autosaveName = "OrbitCaret"
    status.isVisible = true
    if let button = status.button {
      button.target = self
      button.action = #selector(toggleDrawer)
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
      button.toolTip = "Click to pin or close · Right-click to edit shortcuts"
      // The icon is inset within the slot. Include its padding and the top
      // edge of the display, but never track a shared menu bar container.
      let slot = button.window?.contentView
      let target: NSView
      if let slot, slot.bounds.width >= button.bounds.width,
        slot.bounds.width <= 2 * NSStatusBar.system.thickness,
        slot.bounds.height <= 2 * NSStatusBar.system.thickness
      {
        target = slot
      } else {
        target = button
      }
      caretView = target
      track(target, name: "caret")
    }
    state.openTools = { [weak self] tool in self?.desktop.palette(tool: tool, deliberate: tool == nil) }
    let islandView = NSHostingView(
      rootView: IslandView(
        state: state, toggle: { [weak self] in self?.toggleIsland() },
        quit: { NSApp.terminate(nil) }, editShortcuts: { [weak self] in self?.editFromNotch() }))
    let drawerView = NSHostingView(
      rootView: DrawerView(model: shortcuts, quit: { NSApp.terminate(nil) }))
    islandView.sizingOptions = []
    islandView.safeAreaRegions = []
    notch.contentView = islandView
    drawer.contentView = drawerView
    track(islandView, name: "island")
    track(drawerView, name: "drawer")
    shortcuts.syncEnabled = true
    shortcuts.changed = { [weak self] in self?.syncPins() }
    shortcuts.edit = { [weak self] in self?.drawerEvent(.edit) }
    shortcuts.done = { [weak self] in self?.drawerEvent(.done) }
    shortcuts.dismiss = { [weak self] in self?.dismissTransientPanels() }
    shortcuts.accessReady = { [weak self] in
      self?.desktop.show("checkmark.circle", "Menu bar access granted", action: "Review") {
        [weak self] in
        self?.editFromNotch()
      }
    }
    state.$panelMounted.removeDuplicates().sink { [weak self] _ in self?.scheduleLayout() }.store(
      in: &subscriptions)
    OrbitUpdates.shared.$ready.map { $0 != nil }.removeDuplicates().sink { [weak self] available in
      guard let self, self.state.updateAvailable != available else { return }
      self.state.updateAvailable = available
      self.scheduleLayout()
    }.store(in: &subscriptions)
    shortcuts.objectWillChange.sink { [weak self] in self?.scheduleLayout() }.store(
      in: &subscriptions)
    let workspace = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.willSleepNotification,
      NSWorkspace.sessionDidResignActiveNotification,
    ] {
      workspace.addObserver(self, selector: #selector(suspend), name: name, object: nil)
    }
    workspace.addObserver(
      self, selector: #selector(powerOff), name: NSWorkspace.willPowerOffNotification, object: nil)
    for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
      workspace.addObserver(self, selector: #selector(playerChanged(_:)), name: name, object: nil)
    }
    workspace.addObserver(
      self, selector: #selector(pauseHistory), name: NSWorkspace.screensDidSleepNotification,
      object: nil)
    workspace.addObserver(
      self, selector: #selector(resumeHistory), name: NSWorkspace.screensDidWakeNotification,
      object: nil)
    for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
      workspace.addObserver(self, selector: #selector(resumeSession), name: name, object: nil)
    }
    for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification] {
      workspace.addObserver(self, selector: #selector(displayChanged), name: name, object: nil)
    }
    workspace.addObserver(
      self, selector: #selector(screenChanged), name: NSWorkspace.didWakeNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    if let monitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown],
      handler: { [weak self] _ in
        guard let self,
          self.drawerOpen || self.interaction.pending != nil || self.state.expanded
            || self.state.hovering, self.pointerRegion() == .outside
        else { return }
        self.dismissTransientPanels()
      })
    {
      tracking.append(monitor)
    }
    if let monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown],
      handler: { [weak self] event in
        // A press that starts before the hover delay expires owns the click,
        // even if the user holds the button beyond the delay.
        if let self, event.window === self.notch, self.state.hovering {
          self.pendingOpen?.cancel()
          self.state.hovering = false
        }
        if let self, event.window === self.notch, self.state.expanded {
          self.pinnedIsland = true
          self.hoverIsland = false
          self.pendingClose?.cancel()
        }
        if let self, self.drawerOpen, NSApp.modalWindow == nil,
          event.window === self.notch
        {
          self.closeDrawer()
        }
        return event
      })
    {
      tracking.append(monitor)
    }
    if let monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown],
      handler: { [weak self] event in
        guard let self, event.keyCode == 53, self.desktop.unlockTime == nil, NSApp.modalWindow == nil,
          event.window === self.drawer || event.window === self.notch
        else { return event }
        if self.shelfOpen && !self.drawerOpen { return event }
        if self.state.tab == .tools, self.state.tool == .terminal, self.state.expanded {
          return event
        }
        self.dismissTransientPanels()
        return nil
      })
    {
      tracking.append(monitor)
    }
    #if DEBUG
      let isSmokeTest = CommandLine.arguments.contains("--smoke-test")
    #else
      let isSmokeTest = false
    #endif
    if !isSmokeTest {
      state.restore(.standard)
      OrbitHighlight.shared.restore(.standard)
      if CommandLine.arguments.contains("--awake-indefinitely"), state.awake?.duration != .indefinite {
        if state.awake != nil { state.stopAwake() }
        state.choice = .indefinite
        state.toggleAwake()
      }
      desktop.install()
    }
    state.$showingUtilitiesIntro.removeDuplicates().sink { [weak self] _ in self?.scheduleLayout() }
      .store(in: &subscriptions)
    state.$tab.sink { [weak self] _ in self?.scheduleLayout() }.store(in: &subscriptions)
    state.$width.sink { [weak self] w in
      self?.state.preferences?.set(Int(w), forKey: "panelWidth")
      self?.scheduleLayout()
    }.store(in: &subscriptions)
    state.$height.sink { [weak self] h in
      self?.state.preferences?.set(Int(h), forKey: "panelHeight")
      self?.scheduleLayout()
    }.store(in: &subscriptions)
    syncPins()
    screenChanged()
    layout()
    notch.orderFrontRegardless()
    didFinishSetup = true
    if let pendingDestination {
      self.pendingDestination = nil
      navigate(to: pendingDestination)
    }
    #if DEBUG
      if isSmokeTest {
        Task { await self.smokeTest() }
      }
    #endif
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    if focusModalWindow() { return true }
    closeDrawer()
    pinnedIsland = true
    if !state.expanded { state.prepareFirstOpen(hasCompanion: OrbitUtilities.shared.bundle != nil) }
    state.expanded = true
    notch.orderFrontRegardless()
    return true
  }

  func applicationWillTerminate(_ notification: Notification) {
    shortcuts.accessTask?.cancel()
    shortcuts.syncTask?.cancel()
    desktop.shutdown()
    state.prepareForExit()
    tracking.forEach { NSEvent.removeMonitor($0) }
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }

  private var screenOff = false
  private var suspended = false
  @objc func pauseHistory() {
    screenOff = true
    state.clipboard.setPaused(true)
  }
  @objc func resumeHistory() {
    screenOff = false
    if !suspended { state.clipboard.setPaused(false) }
  }
  @objc func resumeSession() {
    suspended = false
    if !screenOff { state.clipboard.setPaused(false) }
  }
  @objc func displayChanged() { state.checkAwake() }

  @objc private func playerChanged(_ notification: Notification) {
    guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      app.bundleIdentifier == MusicApp.spotify.id else { return }
    state.player.spotifyAvailabilityChanged()
  }

  @objc private func powerOff() {
    state.prepareForExit()
    pauseHistory()
  }

  @objc func suspend() {
    desktop.hide()
    suspended = true
    state.clipboard.setPaused(true)
    if state.awake != nil || state.closedLid.selected { state.stopAwake() }
    closePanels()
  }

  var screen: NSScreen? {
    NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
  }

  @objc func screenChanged() {
    guard let screen else { return }
    let geometry = NotchGeometry(screen: screen)
    state.panelLimit = geometry.panelLimit
    state.notchWidth = geometry.cutoutWidth
    state.barHeight = geometry.height
    scheduleLayout()
  }

  func scheduleLayout() {
    guard !layoutScheduled else { return }
    layoutScheduled = true
    DispatchQueue.main.async { [weak self] in self?.layout() }
  }

  func layout() {
    layoutScheduled = false
    guard let screen else { return }
    let geometry = NotchGeometry(screen: screen)
    var frame = geometry.frame(expanded: state.panelMounted)
    if state.panelMounted {
      frame.size = NSSize(
        width: state.panelSize.width, height: state.panelSize.height + geometry.height)
      frame.origin = NSPoint(x: geometry.center - frame.width / 2, y: geometry.top - frame.height)
    }
    // Only the compact header may receive clicks during a required system prompt.
    // Its sole action in that case is to bring the prompt back to the front.
    notch.worksWhenModal = !state.panelMounted
    if !state.panelMounted { rearmHoverIfOutside() }
    if notch.frame != frame { notch.setFrame(frame, display: true) }
    desktop.updateMask()
    updateArrow()
    guard drawerOpen else { return }
    positionDrawer()
  }

  var caretFrame: NSRect? {
    guard let view = caretView ?? status.button, let window = view.window else { return nil }
    let slot = window.convertToScreen(view.convert(view.bounds, to: nil))
    // macOS may collapse a status item to a zero-height rectangle at (0,0).
    guard !slot.isEmpty, NSScreen.screens.contains(where: { $0.frame.intersects(slot) }) else {
      return nil
    }
    return slot
  }

  private func pointerRegion() -> DrawerInteraction.Region {
    DrawerInteraction.region(
      at: NSEvent.mouseLocation, caret: caretFrame, drawer: drawerOpen ? drawer.frame : nil)
  }

  func editFromNotch() {
    dismissTransientPanels()
    anchoredToNotch = true
    drawerEvent(.edit)
  }

  func positionDrawer() {
    let slot = anchoredToNotch ? nil : caretFrame
    let anchor = slot ?? notch.frame
    guard let screen = slot == nil ? self.screen : (status.button?.window?.screen ?? self.screen)
    else { return }
    guard let view = drawer.contentView else { return }
    var inset = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top)
    // A shortcut preview near the notch must leave the Shelf drop target accessible.
    if shelfOpen,
      NotchGeometry.fit(view.fittingSize, below: anchor, on: screen.frame, inset: inset)
        .intersects(notch.frame)
    {
      inset = screen.frame.maxY - notch.frame.minY
    }
    let limit = max(100, screen.frame.height - inset - 12)
    if shortcuts.editorLimit != limit { shortcuts.editorLimit = limit }
    view.layoutSubtreeIfNeeded()
    let size = view.fittingSize
    guard size.width > 0, size.height > 0 else { return }
    let frame = NotchGeometry.fit(size, below: anchor, on: screen.frame, inset: inset)
    if drawer.frame != frame {
      drawer.setFrame(frame, display: true)
      drawer.invalidateShadow()
    }
    if state.expanded && !shelfOpen && notch.frame.intersects(drawer.frame) {
      state.expanded = false
      pinnedIsland = false
      hoverIsland = false
    }
  }

  private func track(_ view: NSView, name: String) {
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag],
      owner: self, userInfo: ["region": name])
    view.addTrackingArea(area)
  }

  @objc(mouseEntered:) func mouseEntered(with event: NSEvent) {
    guard let region = event.trackingArea?.userInfo?["region"] as? String else { return }
    if region == "drawer" || region == "caret" {
      drawerEvent(region == "caret" ? .enterCaret : .enterDrawer)
    } else {
      enterNotch()
    }
  }

  func enterNotch() {
    guard NSApp.modalWindow == nil else { return }
    if state.expanded {
      pendingClose?.cancel()
      return
    }
    guard state.openNotchOnHover, !dismissedAtNotch, !drawerOpen, !state.panelMounted else { return }
    state.hovering = true
    delayedOpen { [weak self] in
      guard let self, self.state.hovering else { return }
      self.state.hovering = false
      guard NSApp.modalWindow == nil, self.state.openNotchOnHover,
        !self.state.panelMounted, !self.drawerOpen, let screen = self.screen,
        NotchGeometry(screen: screen).containsHeader(self.notchPointer()) else { return }
      self.hoverIsland = true
      self.state.expanded = true
    }
  }

  private func delayedOpen(_ action: @escaping () -> Void) {
    pendingOpen?.cancel()
    let work = DispatchWorkItem(block: action)
    pendingOpen = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
  }

  @objc(mouseExited:) func mouseExited(with event: NSEvent) {
    guard let region = event.trackingArea?.userInfo?["region"] as? String else { return }
    if region == "drawer" || region == "caret" {
      drawerEvent(region == "caret" ? .leaveCaret : .leaveDrawer)
      return
    }
    exitNotch()
  }

  // AppKit can send exit/enter pairs when the panel shrinks beneath a stationary
  // pointer. A click wins until the pointer actually leaves the compact header.
  private func rearmHoverIfOutside() {
    guard dismissedAtNotch else { return }
    guard let screen, NotchGeometry(screen: screen).containsHeader(notchPointer()) else {
      dismissedAtNotch = false
      return
    }
  }

  func exitNotch() {
    rearmHoverIfOutside()
    pendingOpen?.cancel()
    if state.hovering { state.hovering = false }
    guard hoverIsland, !pinnedIsland, !shelfOpen else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self, NSApp.modalWindow == nil, !self.shelfOpen else { return }
      if self.hoverIsland && !self.pinnedIsland && !self.notch.frame.contains(self.notchPointer())
      {
        self.state.expanded = false
        self.hoverIsland = false
      }
    }
    pendingClose?.cancel()
    pendingClose = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
  }

  private func focusModalWindow() -> Bool {
    guard let modal = NSApp.modalWindow else { return false }
    NSApp.activate(ignoringOtherApps: true)
    modal.makeKeyAndOrderFront(nil)
    return true
  }

  func toggleIsland() {
    if focusModalWindow() { return }
    pendingOpen?.cancel()
    pendingClose?.cancel()
    if state.hovering { state.hovering = false }
    closeDrawer()
    dismissedAtNotch = state.expanded
    rearmHoverIfOutside()
    pinnedIsland = !state.expanded
    hoverIsland = false
    if pinnedIsland { state.prepareFirstOpen(hasCompanion: OrbitUtilities.shared.bundle != nil) }
    state.expanded = pinnedIsland
  }

  // The mouse-down that starts a drag in Finder is also an outside click.
  func dismissTransientPanels() {
    guard NSApp.modalWindow == nil else { return }
    if shelfOpen {
      closeDrawer()
    } else {
      closePanels()
    }
  }

  func closePanels() {
    guard NSApp.modalWindow == nil else { return }
    collapsePanels()
  }

  func prepareForModalWindow() {
    // Our panel sits above modal alerts. A normal animated close can leave
    // its full window covering the alert until the modal loop exits.
    collapsePanels()
    dismissedAtNotch = true
    state.finishCollapse(state.presentationID)
    layout()
  }

  private func collapsePanels() {
    pendingOpen?.cancel()
    pendingClose?.cancel()
    closeDrawer()
    if state.hovering { state.hovering = false }
    pinnedIsland = false
    hoverIsland = false
    if state.expanded { state.expanded = false }
  }

  @objc func toggleDrawer() {
    drawerEvent(NSApp.currentEvent?.type == .rightMouseUp ? .edit : .click)
  }

  func closeDrawer() { drawerEvent(.dismiss) }

  func drawerEvent(_ event: DrawerInteraction.Event) {
    let old = interaction
    interaction.handle(event, hoverEnabled: shortcuts.openOnHover)
    if old.pending != interaction.pending {
      drawerDelay?.cancel()
      drawerDelay = nil
      if let delay = interaction.pending {
        let work = DispatchWorkItem { [weak self] in
          guard let self else { return }
          self.resolveDrawerDelay(delay, pointer: self.pointerRegion())
        }
        drawerDelay = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay.seconds, execute: work)
      }
    }
    renderDrawer(from: old)
  }

  func resolveDrawerDelay(_ delay: DrawerInteraction.Delay, pointer: DrawerInteraction.Region) {
    let old = interaction
    interaction.fire(
      delay, pointer: pointer,
      hoverEnabled: shortcuts.openOnHover && NSApp.modalWindow == nil)
    renderDrawer(from: old)
  }

  private func renderDrawer(from old: DrawerInteraction) {
    guard old.mode != interaction.mode else { return }
    if drawerOpen {
      pendingOpen?.cancel()
      state.hovering = false
      let editing = interaction.mode == .editor
      if shortcuts.editing != editing { shortcuts.editing = editing }
      if editing { shortcuts.discoverMenuBarApps() }
      drawer.ignoresMouseEvents = false
      positionDrawer()
      if !drawer.isVisible { drawer.alphaValue = 0 }
      drawer.orderFrontRegardless()
      if interaction.mode != .preview { drawer.makeKey() }
      scheduleLayout()
    } else {
      drawer.ignoresMouseEvents = true
      anchoredToNotch = false
    }
    if old.isOpen != drawerOpen { fadeDrawer() }
    status.button?.toolTip =
      drawerOpen ? nil : "Click to pin or close · Right-click to edit shortcuts"
    updateArrow()
  }

  private func fadeDrawer() {
    drawerTransitionID &+= 1
    let id = drawerTransitionID
    let open = drawerOpen
    // A status-level, nonactivating panel may never receive AppKit's
    // implicit animation completion. Drive only the brief transition and
    // take the current alpha as the start if the user reverses direction.
    let initial = drawer.alphaValue
    let target: CGFloat = open ? 1 : 0
    let duration =
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      ? 0.0 : (open ? 0.14 : 0.10)
    let start = ProcessInfo.processInfo.systemUptime
    Task { @MainActor [weak self] in
      while let self, self.drawerTransitionID == id, self.drawerOpen == open {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        if elapsed >= duration || initial == target {
          self.drawer.alphaValue = target
          if !open {
            self.drawer.orderOut(nil)
            if self.shortcuts.editing { self.shortcuts.editing = false }
          }
          return
        }
        let remaining = 1 - elapsed / duration
        self.drawer.alphaValue = target + (initial - target) * remaining * remaining
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
  }

  private var lastSymbol = ""

  func updateArrow() {
    let symbol = drawerOpen ? "chevron.up" : "chevron.down"
    guard symbol != lastSymbol else { return }
    lastSymbol = symbol
    status.button?.image = NSImage(
      systemSymbolName: symbol,
      accessibilityDescription: "Orbit overflow")
  }

  func syncPins() {
    for item in shortcuts.items {
      if !shortcuts.shouldPin(item) {
        if let pin = pins.removeValue(forKey: item.id) { NSStatusBar.system.removeStatusItem(pin) }
        continue
      }
      guard pins[item.id] == nil else { continue }
      let pin = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      pin.autosaveName = "Orbit." + item.id
      pin.isVisible = true
      let image = item.image.copy() as? NSImage
      image?.size = NSSize(width: 17, height: 17)
      pin.button?.image = image
      pin.button?.toolTip = item.name
      pin.button?.target = self
      pin.button?.action = #selector(launchPin(_:))
      pins[item.id] = pin
    }
  }

  @objc func launchPin(_ sender: NSStatusBarButton) {
    guard let item = shortcuts.items.first(where: { pins[$0.id]?.button === sender }) else {
      return
    }
    shortcuts.launch(item)
  }
}
