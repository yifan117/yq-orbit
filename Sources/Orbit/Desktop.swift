import Carbon
import Lottie
import SwiftUI

struct IdleAnimation: View {
  // Apply the same limits at import and when restoring saved preferences.
  static func validated(_ data: Data) -> Data? {
    guard data.count <= 512_000,
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["assets"] == nil || (object["assets"] as? [Any])?.isEmpty == true,
      let layers = object["layers"] as? [Any], layers.count <= 80,
      let width = object["w"] as? Int, (1...4096).contains(width),
      let height = object["h"] as? Int, (1...4096).contains(height),
      let fps = object["fr"] as? Double, (1...120).contains(fps),
      let animation = try? LottieAnimation.from(data: data), animation.duration.isFinite,
      (0.05...60).contains(animation.duration)
    else { return nil }
    return data
  }
  let data: Data
  @State var animation: LottieAnimation?
  var body: some View {
    LottieView(animation: animation).looping()
      .task(id: data) { animation = try? LottieAnimation.from(data: data) }
  }
}

struct AppearanceView: View {
  @ObservedObject var state: OrbitState
  @State var error = ""
  var editTools: (() -> Void)? = nil
  @ObservedObject private var updates = OrbitUpdates.shared
  var body: some View {
    ScrollView {
      VStack(spacing: 9) {
        HStack(spacing: 8) {
          Button { QuickBarEditor.shared.show(state) } label: {
            Label("Customise tabs", systemImage: "pin")
          }.buttonStyle(Chip())
          if let editTools {
            Button(action: editTools) { Label("Edit My tools", systemImage: "square.grid.2x2") }
              .buttonStyle(Chip())
          }
        }
        HighlightPicker(state: state)
        Divider()
        Toggle(isOn: $state.openNotchOnHover) {
          HStack {
            Text("Open notch on hover")
            Spacer()
          }
        }.toggleStyle(.switch).controlSize(.small)
          .help("Click either side of the notch to open Orbit. Turn this on to also open it by hovering.")
        appearance
        if updates.enabled {
          Divider()
          HStack {
            Button(updates.waitingForCheck ? "Checking…" : "Check for Updates…") { updates.checkNow() }
              .buttonStyle(.plain).disabled(updates.waitingForCheck)
              .foregroundStyle(peach)
            Spacer()
            Toggle("Check on launch and daily", isOn: Binding(get: { updates.checks }, set: updates.setChecks))
          }
          Toggle("Install automatically on quit", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }.padding(.horizontal, 6).padding(.bottom, 8)
    }
  }

  private var appearance: some View {
    VStack(spacing: 8) {
      HStack {
        Text("Width · \(Int(state.width))").frame(width: 118, alignment: .leading)
        Slider(value: $state.width, in: 404...760, step: 2)
      }
      HStack {
        Text("Height · \(Int(state.height))").frame(width: 118, alignment: .leading)
        Slider(value: $state.height, in: 215...540, step: 1)
      }
      Text("Tools uses at least 540 × 376 points.").font(.caption).foregroundStyle(secondaryInk)
      Toggle("Hide the camera cutout against a black menu bar", isOn: $state.maskNotch)
      HStack {
        Button("Choose idle animation…") {
          let panel = NSOpenPanel()
          panel.allowedContentTypes = [.json]
          OrbitFilePanels.shared.present(panel, message: "Choose an idle animation for Orbit") { panel in
            guard let url = panel.url else { return }
            guard let data = try? LimitedFile.read(url, max: 512000),
              IdleAnimation.validated(data) != nil
            else {
              error = "Choose a vector Lottie JSON under 512 KB without linked assets."
              return
            }
            error = ""
            state.idleData = data
            state.preferences?.set(data, forKey: "idleData")
          }
        }.buttonStyle(Chip())
        Button("Reset appearance") {
          OrbitHighlight.shared.choose("Peach", in: state.preferences)
          state.idleData = nil
          state.preferences?.removeObject(forKey: "idleData")
          state.width = 404
          state.height = 215
          state.maskNotch = false
          error = ""
        }.buttonStyle(Chip())
      }
      if !error.isEmpty { Text(error).font(.caption) }
    }
  }
}

enum Tiling: String, CaseIterable {
  case left = "Left"
  case fill = "Fill"
  case right = "Right"
  func frame(_ visible: CGRect, top: CGFloat) -> CGRect {
    let width = self == .fill ? visible.width : floor(visible.width / 2)
    return CGRect(
      x: self == .right ? visible.maxX - width : visible.minX, y: top - visible.maxY, width: width,
      height: visible.height)
  }
  @MainActor static func focused() -> AXUIElement? {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != getpid()
    else { return nil }
    let owner = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(owner, 0.2)
    var window: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(owner, kAXFocusedWindowAttribute as CFString, &window)
        == .success,
      let window, CFGetTypeID(window) == AXUIElementGetTypeID()
    else { return nil }
    return (window as! AXUIElement)
  }
  static func position(_ window: AXUIElement) -> CGPoint? {
    var value: CFTypeRef?
    var point = CGPoint.zero
    guard
      AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success,
      let value, CFGetTypeID(value) == AXValueGetTypeID(),
      AXValueGetValue(value as! AXValue, .cgPoint, &point)
    else { return nil }
    return point
  }
  private static func size(_ window: AXUIElement) -> CGSize? {
    var value: CFTypeRef?
    var size = CGSize.zero
    guard
      AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success,
      let value, CFGetTypeID(value) == AXValueGetTypeID(),
      AXValueGetValue(value as! AXValue, .cgSize, &size)
    else { return nil }
    return size
  }
  @MainActor func apply(_ window: AXUIElement?, screen: NSScreen?) -> Bool {
    guard let window, let screen, let main = NSScreen.screens.first,
      var original = Self.size(window), var origin = Self.position(window)
    else { return false }
    var rect = frame(screen.visibleFrame, top: main.frame.maxY)
    let bounds = Self.fill.frame(screen.visibleFrame, top: main.frame.maxY)
    guard let size = AXValueCreate(.cgSize, &rect.size),
      let point = AXValueCreate(.cgPoint, &rect.origin),
      AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size) == .success
    else { return false }

    // AppKit can limit a resize to the remaining screen space, reserving a point at the Dock.
    func fits(_ measured: CGSize, at position: CGPoint) -> Bool {
      func fitsAxis(_ length: CGFloat, target: CGFloat, room: CGFloat) -> Bool {
        length == target || (length < target && (0...1).contains(room - length))
      }
      return fitsAxis(measured.width, target: rect.width, room: bounds.maxX - position.x)
        && fitsAxis(measured.height, target: rect.height, room: bounds.maxY - position.y)
    }

    let actual = Self.size(window)
    if let actual {
      let ready = fits(actual, at: rect.origin)
      // Retry after positioning only when a real resize stopped at the screen edge.
      if ready || (actual != original && fits(actual, at: origin)),
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point) == .success
      {
        if ready { return true }
        if AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size) == .success,
          let final = Self.size(window), fits(final, at: rect.origin)
        { return true }
        if let previous = AXValueCreate(.cgPoint, &origin) {
          _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, previous)
        }
      }
    }
    if actual != original, let restore = AXValueCreate(.cgSize, &original) {
      _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, restore)
    }
    return false
  }
}

struct TileView: View {
  @AppStorage("tileDrag") var drag = false
  @State var message = "Requires Accessibility. Select the window first, then click the notch."
  var body: some View {
    VStack(spacing: 14) {
      Text(message).font(.caption)
      HStack {
        ForEach(Tiling.allCases, id: \.self) { choice in
          Button(choice.rawValue) {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            message =
              choice.apply(Tiling.focused(), screen: screen)
              ? "Window moved" : "Window unavailable or cannot resize"
          }.buttonStyle(Chip())
        }
      }
      Toggle("Tile on drop at the notch", isOn: $drag)
      Text("Drop on the left, center or right third to choose the layout.").foregroundStyle(
        secondaryInk)
    }
  }
}

@MainActor final class DesktopController: NSObject {
  unowned let app: OrbitDelegate
  var state: OrbitState { app.state }
  let prefs = UserDefaults.standard
  let mask = OrbitPanel(wrapsCamera: true)
  let detached = OrbitPanel()
  let hud = OrbitPanel(wrapsCamera: true)
  var hideWork: DispatchWorkItem?
  var hotKey: EventHotKeyRef?
  var keyHandler: EventHandlerRef?
  var movedWindow: (AXUIElement, CGPoint)?
  var lastControl = 0.0
  var lastCaps = NSEvent.modifierFlags.contains(.capsLock)
  var timer: Timer?
  var previousOutput: UInt32 = 0
  var previousLevels = [String: Int]()
  var previousCamera = false
  var folders = [String: FolderMonitor]()
  var checkingCalls = false
  var ticks = 0
  var lastNotice = Date.distantPast
  let callPanel = OrbitPanel(wrapsCamera: true)
  var callVisible = false
  var lockMonitor: Any?
  var unlockTime: Date?
  var previousApps = Set<String>()
  init(_ app: OrbitDelegate) { self.app = app }

  func install() {
    state.notify = { [weak self] icon, text, url in self?.show(icon, text, url) }
    state.detach = { [weak self] tab in self?.detach(tab) }
    state.$maskNotch.sink { [weak self] value in
      self?.prefs.set(value, forKey: "maskNotch")
      self?.app.scheduleLayout()
    }.store(in: &app.subscriptions)
    mask.ignoresMouseEvents = true
    mask.backgroundColor = .black
    mask.isOpaque = true
    mask.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, context in
        guard let context else { return OSStatus(eventNotHandledErr) }
        let controller = Unmanaged<DesktopController>.fromOpaque(context).takeUnretainedValue()
        DispatchQueue.main.async { controller.palette(deliberate: true) }
        return noErr
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &keyHandler)
    let key = EventHotKeyID(signature: 0x4F52_4254, id: 1)
    let result = RegisterEventHotKey(
      UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey), key, GetApplicationEventTarget(), 0,
      &hotKey)
    if result != noErr { show("keyboard", "⌃⌥K is in use · open Tools from Orbit") }
    let events: NSEvent.EventTypeMask = [
      .flagsChanged, .systemDefined, .leftMouseDown, .leftMouseUp,
    ]
    if let monitor = NSEvent.addGlobalMonitorForEvents(
      matching: events, handler: { [weak self] event in self?.handle(event) })
    {
      app.tracking.append(monitor)
    }
    if let monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.flagsChanged, .systemDefined, .keyDown],
      handler: { [weak self] event in
        if event.type == .keyDown {
          let flags = event.modifierFlags.intersection([.control, .option, .command, .shift])
          if flags == [.control, .option], event.keyCode == kVK_ANSI_K,
            NSApp.modalWindow == nil, self?.unlockTime == nil
          {
            if !event.isARepeat { self?.palette(deliberate: true) }
            return nil
          }
          return event
        }
        self?.handle(event)
        return event
      })
    {
      app.tracking.append(monitor)
    }
    installAlerts()
  }

  func palette(tool: Tool? = nil, deliberate: Bool = false, tab: Tab = .tools) {
    guard NSApp.modalWindow == nil, unlockTime == nil else { return }
    // Keep the existing notch mounted when a menu selection opens a tool.
    app.pendingOpen?.cancel()
    app.pendingClose?.cancel()
    app.closeDrawer()
    state.hovering = false
    app.hoverIsland = false
    app.pinnedIsland = true
    state.search = ""
    state.tool = tool
    if deliberate { state.prepareFirstOpen(hasCompanion: OrbitUtilities.shared.bundle != nil) }
    state.select(tab, reduceMotion: true)
    state.expanded = true
    app.layout()
    app.notch.orderFrontRegardless()
    app.notch.makeKey()
    guard tab == .tools, tool == nil else { return }
    // Mount the search field before requesting focus, including on a cold open.
    app.notch.contentView?.layoutSubtreeIfNeeded()
    DispatchQueue.main.async { [weak self] in
      guard let self, self.state.expanded, self.state.tab == .tools, self.state.tool == nil else { return }
      NotificationCenter.default.post(name: .orbitSearch, object: nil)
    }
  }

  func detach(_ tab: Tab) {
    let anchor = app.caretFrame ?? app.notch.frame
    guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? app.screen
    else { return }
    let bounds = screen.visibleFrame
    let width: CGFloat = tab == .tools ? 560 : 420
    let height: CGFloat = tab == .tools ? 384 : 225
    let scale = min(1, max(1, bounds.width - 16) / width, max(1, bounds.height - 14) / height)
    let page = IslandView(state: state, toggle: {}, quit: {}).page(tab, detached: true)
    let detail = tab == .tools ? state.tool : nil
    let content = VStack {
      HStack {
        Label(detail?.displayTitle ?? tab.rawValue, systemImage: detail?.symbol ?? tab.symbol)
          .foregroundStyle(peach)
        Spacer()
        Button("Close") { [weak self] in self?.closeDetached() }
      }
      if let detail {
        ToolsView(state: state).detail(detail).tint(peach)
      } else if tab == .tools {
        ToolsView(state: state, detached: true)
      } else if tab == .focus {
        FocusView(state: state) { [weak self] in
          self?.state.tool = .clock
          self?.detach(.tools)
        }
      } else {
        page
      }
    }.padding(16).frame(width: width, height: height)
      .background(Color.black, in: RoundedRectangle(cornerRadius: 20))
      .foregroundStyle(.white).buttonStyle(.plain).preferredColorScheme(.dark)
      .scaleEffect(scale, anchor: .top)
      .frame(width: ceil(width * scale), height: ceil(height * scale), alignment: .top)
    let host = NSHostingView(rootView: content)
    app.closePanels()
    detached.contentView = host
    if tab == .tools && detail != nil {
      state.tool = nil
      state.search = ""
    }
    detached.isMovableByWindowBackground = true
    detached.setFrame(
      NotchGeometry.fit(host.fittingSize, below: anchor, on: bounds, inset: 2), display: true)
    detached.orderFrontRegardless()
  }
  func closeDetached() {
    detached.orderOut(nil)
    detached.contentView = nil
  }
  func updateMask() {
    guard state.maskNotch, let screen = app.screen else {
      if mask.isVisible { mask.orderOut(nil) }
      return
    }
    let h = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top)
    let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - h, width: screen.frame.width, height: h)
    if mask.frame != frame { mask.setFrame(frame, display: true) }
    if !mask.isVisible { mask.orderFrontRegardless() }
  }
  func hide() {
    closeDetached()
    endCleaning()
    hud.orderOut(nil)
    callVisible = false
    callPanel.orderOut(nil)
    callPanel.contentView = nil
  }
  func shutdown() {
    hide()
    if let hotKey { UnregisterEventHotKey(hotKey) }
    if let keyHandler { RemoveEventHandler(keyHandler) }
    folders.values.forEach { $0.stop() }
    folders.removeAll()
    timer?.invalidate()
    NotificationCenter.default.removeObserver(self)
    DistributedNotificationCenter.default().removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }
}
