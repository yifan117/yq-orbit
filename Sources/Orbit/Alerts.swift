import AVFoundation
import Carbon
import Intents
import SwiftUI

struct KeysView: View {
  @AppStorage("knock") var knock = false
  @AppStorage("caps") var caps = false
  @AppStorage("modifiers") var modifiers = false
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Toggle("Double-tap Control to open the palette", isOn: $knock)
      Toggle("Show Caps Lock changes", isOn: $caps)
      Toggle("Show modifier keys during demos", isOn: $modifiers)
      Text("No typed characters. Global key changes may need Accessibility.").font(.caption)
        .foregroundStyle(secondaryInk)
      Button("Clean keyboard · 30 seconds") {
        (NSApp.delegate as? OrbitDelegate)?.desktop.clean()
      }.buttonStyle(Chip())
      Text("Blocks typing in Orbit while focused. ⌘ Esc exits. System shortcuts still work.")
        .font(.caption).foregroundStyle(secondaryInk)
    }
  }
}

struct AlertsView: View {
  @AppStorage("chargeLevel") var level = 95
  @AppStorage("hudStyle") var style = 0
  @AppStorage("respectFocus") var focus = false
  @State var focusMessage = ""
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Picker("Alert position", selection: $style) {
          Text("Notch").tag(0)
          Text("Right edge").tag(1)
          Text("Gauge").tag(2)
        }.pickerStyle(.segmented)
        Option("systemHUD", "Volume and brightness keys")
        Option("deviceAlerts", "Audio output changes and connected AirPods")
        Option("powerAlerts", "Battery thresholds and low-battery sound")
        Stepper("Charge alert at \(level)%", value: $level, in: 50...100, step: 5)
        Option("cameraGuard", "Warn when another app uses a camera")
        Option("usb", "External drive mount with Eject")
        Option("downloads", "Watch Downloads for completed files")
        Option("screenshots", "Add new Desktop screenshots to Shelf")
        Option("calls", "Show FaceTime call controls when available (Accessibility)")
        Option("haptics", "Haptic feedback")
        Toggle(
          "Silence optional alerts during Focus",
          isOn: Binding(
            get: { focus },
            set: { value in
              if !value {
                focus = false
                return
              }
              INFocusStatusCenter.default.requestAuthorization { result in
                DispatchQueue.main.async {
                  focus = result == .authorized
                  focusMessage =
                    focus ? "" : "Focus sharing isn’t available for this build or account."
                }
              }
            }))
        if !focusMessage.isEmpty { Text(focusMessage).foregroundStyle(secondaryInk) }
        Option("developer", "Let local apps display plain text alerts")
        Text(
          "Local apps can send a 64-character message. Orbit labels it Local and accepts no links or actions."
        )
        .font(.caption).foregroundStyle(secondaryInk)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  struct Option: View {
    @AppStorage var flag: Bool
    let name: String
    init(_ key: String, _ name: String) {
      _flag = AppStorage(wrappedValue: false, key)
      self.name = name
    }
    var body: some View { Toggle(name, isOn: $flag) }
  }
}

enum Notice {
  static func local(_ text: String) -> String? {
    guard !text.isEmpty, text.utf8.count <= 256, text.count <= 64,
      text.unicodeScalars.allSatisfy({
        !$0.properties.isDefaultIgnorableCodePoint && !CharacterSet.controlCharacters.contains($0)
          && !CharacterSet.newlines.contains($0)
      })
    else { return nil }
    return "Local · " + text
  }
  static func finished(_ url: URL) -> Bool {
    !url.lastPathComponent.hasPrefix(".")
      && !["crdownload", "download", "part", "partial", "tmp", "opdownload"].contains(
        url.pathExtension.lowercased())
  }
}

struct AlertStrip: View {
  let symbol: String
  let label: String
  let gauge: Double?
  let click: (() -> Void)?
  let action: String
  var body: some View {
    HStack(spacing: 12) {
      if let gauge {
        Gauge(value: min(1, max(0, gauge))) { Image(systemName: symbol) }
          .gaugeStyle(.accessoryCircularCapacity).tint(peach).scaleEffect(0.8)
      } else {
        Image(systemName: symbol).foregroundStyle(peach)
      }
      Text(label).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
      if let click { Button(action, action: click).buttonStyle(.plain).foregroundStyle(peach) }
    }.padding(.horizontal, 18).frame(height: gauge == nil ? 42 : 60)
      .background(.black, in: Capsule()).foregroundStyle(.white).preferredColorScheme(.dark)
  }
}

extension DesktopController {
  func show(
    _ icon: String, _ text: String, _ url: URL? = nil, percent: Int? = nil,
    optional: Bool = false, action: String = "Show", run: (() -> Void)? = nil
  ) {
    guard let screen = app.screen, unlockTime == nil else { return }
    if optional, prefs.bool(forKey: "respectFocus"),
      INFocusStatusCenter.default.focusStatus.isFocused == true
    {
      return
    }
    if prefs.bool(forKey: "haptics") {
      NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
    let style = prefs.integer(forKey: "hudStyle")
    let reveal: (() -> Void)? = url.map { item in
      { NSWorkspace.shared.activateFileViewerSelecting([item]) }
    }
    let click = (run ?? reveal).map { work in
      { [weak self] in
        self?.hud.orderOut(nil)
        work()
      }
    }
    let host = NSHostingView(
      rootView: AlertStrip(
        symbol: icon, label: text,
        gauge: style == 2 ? percent.map { Double($0) / 100 } : nil, click: click, action: action))
    hud.ignoresMouseEvents = click == nil
    hud.contentView = host
    let size = host.fittingSize
    let w = min(460, size.width)
    let x = style == 1 ? screen.frame.maxX - w - 14 : app.notch.frame.midX - w / 2
    let y = style == 1 ? screen.frame.midY : app.notch.frame.minY - size.height - 6
    hud.setFrame(CGRect(x: x, y: y, width: w, height: size.height), display: true)
    hud.orderFrontRegardless()
    hideWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.hud.orderOut(nil)
      self?.hud.contentView = nil
    }
    hideWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (click == nil ? 2 : 6), execute: work)
  }

  func clean() {
    guard lockMonitor == nil else { return }
    let end = Date().addingTimeInterval(30)
    unlockTime = end
    app.pinnedIsland = true
    app.notch.makeKey()
    lockMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) {
      [weak self] event in
      guard let self else { return event }
      if Date() >= end {
        self.endCleaning()
        return event
      }
      if event.modifierFlags.contains(.command) && event.keyCode == 53 { self.endCleaning() }
      return nil
    }
    Task {
      while unlockTime == end && Date() < end && app.notch.isKeyWindow {
        unlockTime = nil
        show("keyboard", "Cleaning · \(Int(ceil(end.timeIntervalSinceNow)))s · ⌘ Esc to unlock")
        unlockTime = end
        try? await Task.sleep(for: .milliseconds(500))
      }
      if unlockTime == end { endCleaning() }
    }
  }
  func endCleaning() {
    if let lockMonitor {
      NSEvent.removeMonitor(lockMonitor)
      hud.orderOut(nil)
    }
    lockMonitor = nil
    unlockTime = nil
  }

  func handle(_ event: NSEvent) {
    if event.type == .flagsChanged {
      guard !IsSecureEventInputEnabled() else {
        lastControl = 0
        return
      }
      let flags = event.modifierFlags
      if flags.contains(.capsLock) != lastCaps {
        lastCaps = flags.contains(.capsLock)
        if prefs.bool(forKey: "caps") {
          show("capslock", "Caps Lock " + (lastCaps ? "on" : "off"), optional: true)
        }
      }
      if prefs.bool(forKey: "knock"), flags.contains(.control), [59, 62].contains(event.keyCode) {
        if event.timestamp - lastControl < 0.4 && lastControl > 0 {
          lastControl = 0
          palette()
        } else {
          lastControl = event.timestamp
        }
      }
      if prefs.bool(forKey: "modifiers") {
        let symbols = [
          (NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
        ]
        .filter { flags.contains($0.0) }.map(\.1).joined()
        if !symbols.isEmpty { show("keyboard", symbols, optional: true) }
      }
    } else if event.type == .systemDefined, event.subtype.rawValue == 8,
      prefs.bool(forKey: "systemHUD")
    {
      let key = (event.data1 >> 16) & 0xffff
      guard (event.data1 >> 8) & 0xff == 10 else { return }
      if [0, 1, 7].contains(key) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
          let level = AudioDevices.level
          self.show(
            "speaker.wave.2", level.map { "Volume · \($0)%" } ?? "Volume", percent: level,
            optional: true)
        }
      } else if key == 2 || key == 3 {
        show("sun.max", key == 2 ? "Brightness up" : "Brightness down", optional: true)
      }
    } else if event.type == .leftMouseDown {
      movedWindow = nil
      if prefs.bool(forKey: "tileDrag"), let win = Tiling.focused(),
        let origin = Tiling.position(win)
      {
        movedWindow = (win, origin)
      }
    } else if event.type == .leftMouseUp {
      defer { movedWindow = nil }
      let mouse = NSEvent.mouseLocation
      guard let (window, start) = movedWindow, let screen = app.screen,
        NotchGeometry(screen: screen).frame(expanded: false).contains(mouse),
        let end = Tiling.position(window), hypot(start.x - end.x, start.y - end.y) > 15
      else { return }
      let dx = mouse.x - app.notch.frame.midX
      let target: Tiling = dx < -40 ? .left : dx > 40 ? .right : .fill
      if target.apply(window, screen: screen) { show("rectangle", target.rawValue) }
    }
  }

  func installAlerts() {
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(local(_:)),
      name: .init("com.yifan117.Orbit.notice"), object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(mount(_:)), name: NSWorkspace.didMountNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(configureTimer), name: UserDefaults.didChangeNotification,
      object: nil)
    configureTimer()
  }
  @objc func configureTimer() {
    monitor("screenshots", directory: .desktopDirectory)
    monitor("downloads", directory: .downloadsDirectory)
    let needed = [
      "cameraGuard", "deviceAlerts", "powerAlerts", "calls",
    ].contains { prefs.bool(forKey: $0) }
    guard needed else {
      timer?.invalidate()
      timer = nil
      previousLevels.removeAll()
      previousOutput = 0
      previousCamera = false
      if callVisible {
        callPanel.orderOut(nil)
        callPanel.contentView = nil
        callVisible = false
      }
      return
    }
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.check() }
    }
    timer?.tolerance = 0.45
  }
  @objc func local(_ note: Notification) {
    guard prefs.bool(forKey: "developer"), let raw = note.object as? String,
      let text = Notice.local(raw),
      Date().timeIntervalSince(lastNotice) >= 3
    else { return }
    lastNotice = Date()
    show("chevron.left.forwardslash.chevron.right", text, optional: true)
  }
  @objc func mount(_ note: Notification) {
    guard prefs.bool(forKey: "usb"),
      let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
      Batteries.drives.contains(url)
    else { return }
    show("externaldrive", url.lastPathComponent, optional: true, action: "Eject") { [weak self] in
      guard Batteries.drives.contains(url) else { return }
      do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch {
        self?.show("exclamationmark.triangle", "Couldn’t eject drive")
      }
    }
  }

  func check() {
    ticks &+= 1
    if prefs.bool(forKey: "cameraGuard") {
      let used = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified
      )
      .devices.contains { $0.isInUseByAnotherApplication }
      if used && !previousCamera { show("video", "Camera in use by another app", optional: true) }
      previousCamera = used
    }
    if prefs.bool(forKey: "deviceAlerts") {
      let output = AudioDevices.output
      if previousOutput != 0 && previousOutput != output {
        show("headphones", AudioDevices.name(output), optional: true)
      }
      previousOutput = output
      let connected = Set(
        AudioDevices.devices(kAudioDevicePropertyScopeOutput).map(AudioDevices.name).filter {
          $0.localizedCaseInsensitiveContains("AirPods")
        })
      if let new = connected.subtracting(previousApps).first {
        show("airpodspro", new + " connected", optional: true)
      }
      previousApps = connected
    }
    if prefs.bool(forKey: "powerAlerts"), ticks % 15 == 1 {
      let levels = Batteries.read()
      let high = prefs.object(forKey: "chargeLevel") as? Int ?? 95
      for (name, n) in levels {
        guard let old = previousLevels[name] else { continue }
        if (n >= high && old < high) || (n <= 15 && old > 15) {
          show("battery.50", name + " · \(n)%", percent: n, optional: true)
          if n <= 15
            && !(prefs.bool(forKey: "respectFocus")
              && INFocusStatusCenter.default.focusStatus.isFocused == true)
          {
            NSSound.beep()
          }
        }
      }
      previousLevels = levels
    }
    if prefs.bool(forKey: "calls") {
      checkCalls()
    } else if callVisible {
      callPanel.orderOut(nil)
      callPanel.contentView = nil
      callVisible = false
    }
  }

  private func monitor(_ key: String, directory: FileManager.SearchPathDirectory) {
    guard prefs.bool(forKey: key) else {
      folders.removeValue(forKey: key)?.stop()
      return
    }
    guard folders[key] == nil,
      let root = FileManager.default.urls(for: directory, in: .userDomainMask).first
    else { return }
    let monitor = FolderMonitor(root: root, screenshots: key == "screenshots") {
      [weak self] current, files in
      guard let self, self.folders[key] === current, self.prefs.bool(forKey: key) else { return }
      guard let last = files.last else {
        self.prefs.set(false, forKey: key)
        self.show(
          "folder.badge.questionmark",
          "Couldn’t watch " + root.lastPathComponent + ". Check folder access.")
        return
      }
      if key == "downloads" {
        self.show(
          "arrow.down.circle",
          files.count == 1 ? last.lastPathComponent : "\(files.count) new downloads", optional: true
        ) {
          NSWorkspace.shared.activateFileViewerSelecting(files)
        }
      } else {
        let before = self.state.files.count
        self.state.addFiles(files)
        let n = self.state.files.count - before
        let message =
          n == 0
          ? "Shelf full · Saved on Desktop"
          : n == 1 ? "Screenshot added to Shelf" : "\(n) screenshots added to Shelf"
        self.show("camera", message, last, optional: true)
      }
    }
    folders[key] = monitor
    monitor.start()
  }
}
