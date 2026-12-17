import SwiftUI

// Only accept a unique pair of controls inside the same FaceTime window.
// Notification Center and unrelated apps are never searched.
enum CallControls {
  struct Pair {
    let answer: AXUIElement
    let decline: AXUIElement
    func same(as other: Pair) -> Bool {
      CFEqual(answer, other.answer) && CFEqual(decline, other.decline)
    }
  }
  static func read(_ element: AXUIElement, _ key: String) -> AnyObject? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else {
      return nil
    }
    return result
  }
  static func current() -> Pair? {
    guard AXIsProcessTrusted(),
      let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.FaceTime")
        .first,
      app.bundleURL?.resolvingSymlinksInPath().path == "/System/Applications/FaceTime.app"
    else { return nil }
    let owner = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(owner, 0.12)
    guard let windows = read(owner, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
    var matches = [Pair]()
    for window in windows.prefix(6) {
      var nodes = [window]
      var answers = [AXUIElement]()
      var declines = [AXUIElement]()
      for _ in 0..<80 {
        guard let node = nodes.popLast() else { break }
        if read(node, kAXRoleAttribute) as? String == kAXButtonRole,
          read(node, kAXEnabledAttribute) as? Bool == true
        {
          let name =
            (read(node, kAXTitleAttribute) as? String)
            ?? (read(node, kAXDescriptionAttribute) as? String)
          if name == "Answer" || name == "Accept" { answers.append(node) }
          if name == "Decline" { declines.append(node) }
        } else if let children = read(node, kAXChildrenAttribute) as? [AXUIElement] {
          nodes.append(contentsOf: children.prefix(40))
        }
      }
      if answers.count == 1 && declines.count == 1 && nodes.isEmpty {
        matches.append(.init(answer: answers[0], decline: declines[0]))
      }
    }
    return matches.count == 1 ? matches[0] : nil
  }
}

extension DesktopController {
  func checkCalls() {
    guard !checkingCalls else { return }
    checkingCalls = true
    Task { [weak self] in
      let result = await Task.detached(priority: .utility) { CallControls.current() }.value
      guard let self else { return }
      self.checkingCalls = false
      if self.prefs.bool(forKey: "calls") { self.presentCall(result) }
    }
  }

  private func presentCall(_ result: CallControls.Pair?) {
    guard let pair = result else {
      if callVisible {
        callPanel.orderOut(nil)
        callPanel.contentView = nil
      }
      callVisible = false
      return
    }
    guard !callVisible, let screen = app.screen else { return }
    callVisible = true
    let view = HStack(spacing: 20) {
      Label("FaceTime", systemImage: "phone.fill")
      Button("Decline") { [weak self] in self?.respond(pair, answer: false) }.foregroundStyle(.red)
      Button("Answer") { [weak self] in self?.respond(pair, answer: true) }.foregroundStyle(.green)
    }.padding(14).background(.black, in: Capsule()).foregroundStyle(.white).buttonStyle(.plain)
    let host = NSHostingView(rootView: view)
    callPanel.contentView = host
    let size = host.fittingSize
    callPanel.setFrame(
      CGRect(
        x: screen.frame.midX - size.width / 2, y: app.notch.frame.minY - size.height - 8,
        width: size.width, height: size.height), display: true)
    callPanel.orderFrontRegardless()
  }
  func respond(_ pair: CallControls.Pair, answer: Bool) {
    callVisible = false
    callPanel.orderOut(nil)
    callPanel.contentView = nil
    guard prefs.bool(forKey: "calls"), let fresh = CallControls.current(), pair.same(as: fresh),
      AXUIElementPerformAction(answer ? fresh.answer : fresh.decline, kAXPressAction as CFString)
        == .success
    else {
      show("phone", "Use FaceTime to respond")
      return
    }
  }
}
