import AppKit
import ApplicationServices

// Only address the menu bar pane inside Apple's System Settings process.
// A missing, duplicated or disabled switch must never result in a guessed click.
enum MenuBarSettings {
  static let pane = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!
  static let requiredControlIDs = ["sound", "wifi", "battery", "bluetooth"]
  static let controlIDs = requiredControlIDs + ["nowPlaying", "userSwitcher"]

  enum Lookup { case control(AXUIElement), absent, uncertain }

  struct Pane {
    let controls: [String: [AXUIElement]]
    let apps: [String: [AXUIElement]]

    func lookup(_ item: Shortcut) -> Lookup {
      if MenuBarSettings.controlIDs.contains(item.id) {
        guard let matches = controls[item.id], matches.count == 1 else { return .uncertain }
        return .control(matches[0])
      }
      guard !apps.isEmpty, let url = item.url, url.isFileURL,
        Shortcut.application(at: url)?.id == item.id, item.name != "Orbit" else { return .uncertain }
      let labels = Set([item.name, url.deletingPathExtension().lastPathComponent])
      let matches = labels.flatMap { apps[$0] ?? [] }
      guard !matches.isEmpty else { return .absent }
      guard matches.count == 1 else { return .uncertain }
      return .control(matches[0])
    }
  }

  private static func read(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
    return result
  }

  private static func children(_ node: AXUIElement) -> [AXUIElement] {
    read(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
  }

  private static func role(_ node: AXUIElement) -> String {
    read(node, kAXRoleAttribute) as? String ?? ""
  }

  nonisolated static func statusItems(pid: pid_t) -> [AXUIElement] {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.15)
    guard let bar = read(app, kAXExtrasMenuBarAttribute),
      CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
    let items = children(bar as! AXUIElement)
    guard items.allSatisfy({ item in
      var owner: pid_t = 0
      return AXUIElementGetPid(item, &owner) == .success && owner == pid
    }) else { return [] }
    return items
  }

  nonisolated static func hasStatusItem(pid: pid_t) -> Bool {
    statusItems(pid: pid).contains { role($0) == kAXMenuBarItemRole }
  }

  nonisolated static func systemItems(pid: pid_t) -> Set<String> {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.15)
    guard let bar = read(app, kAXExtrasMenuBarAttribute),
      CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
    let groups = children(bar as! AXUIElement)
    return Set((groups + groups.flatMap(children)).compactMap { node in
      guard role(node) == kAXMenuBarItemRole else { return nil }
      return read(node, kAXIdentifierAttribute) as? String
    })
  }

  static func value(_ node: AXUIElement) -> Bool? {
    guard let n = read(node, kAXValueAttribute) as? NSNumber,
      n.intValue == 0 || n.intValue == 1 else { return nil }
    return n.boolValue
  }

  static func settingsPID() -> pid_t? {
    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
      .first { $0.bundleURL?.path == "/System/Applications/System Settings.app" }?.processIdentifier
  }

  static func snapshot(pid: pid_t) -> Pane? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.45)
    guard let window = read(app, kAXMainWindowAttribute),
      CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
    let root = window as! AXUIElement
    func content(_ node: AXUIElement, depth: Int = 0) -> [AXUIElement] {
      children(node).flatMap { child -> [AXUIElement] in
        if depth < 4 && read(child, kAXSubroleAttribute) as? String == "AXHostingView" {
          return content(child, depth: depth + 1)
        }
        return [child]
      }
    }
    guard let split = content(root).first(where: { role($0) == kAXSplitGroupRole }),
      let pane = content(split).last(where: { role($0) == kAXScrollAreaRole })
    else { return nil }
    var controls: [String: [AXUIElement]] = [:]
    var apps: [String: [AXUIElement]] = [:]
    for group in children(pane).prefix(32) where role(group) == kAXGroupRole {
      var switches: [String: [AXUIElement]] = [:]
      for node in children(group).prefix(256) {
        guard role(node) == kAXCheckBoxRole else { continue }
        let identifier = read(node, kAXIdentifierAttribute) as? String ?? ""
        if let key = controlIDs.first(where: { "controlcenter-" + $0 + "-id" == identifier }) {
          controls[key, default: []].append(node)
        } else if read(node, kAXSubroleAttribute) as? String == "AXSwitch",
          identifier.isEmpty,
          let label = read(node, kAXTitleUIElementAttribute),
          CFGetTypeID(label) == AXUIElementGetTypeID(),
          let name = read(label as! AXUIElement, kAXValueAttribute) as? String,
          !name.isEmpty
        {
          switches[name, default: []].append(node)
        }
      }
      if switches["Orbit"]?.count == 1 { apps = switches }
    }
    guard requiredControlIDs.allSatisfy({ controls[$0] != nil }) else { return nil }
    return Pane(controls: controls, apps: apps)
  }

  static func set(_ node: AXUIElement, pid: pid_t, to desired: Bool) async -> Bool {
    var owner: pid_t = 0
    guard !Task.isCancelled, settingsPID() == pid, AXUIElementGetPid(node, &owner) == .success, owner == pid,
      let current = value(node) else { return false }
    if current == desired { return true }
    guard (read(node, kAXEnabledAttribute) as? NSNumber)?.boolValue == true,
      AXUIElementPerformAction(node, kAXPressAction as CFString) == .success else { return false }
    for _ in 0..<12 {
      if value(node) == desired { return true }
      try? await Task.sleep(for: .milliseconds(60))
    }
    return false
  }
}
