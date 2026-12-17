import Foundation

/// The notch and the overflow drawer have independent hover lifetimes.
/// Only a preview may dismiss itself when the pointer leaves.
struct DrawerInteraction {
  enum Mode { case closed, preview, pinned, editor }
  enum Event { case enterCaret, enterDrawer, leaveCaret, leaveDrawer, click, edit, done, dismiss }
  enum Region { case caret, drawer, outside }

  struct Delay: Equatable {
    enum Action { case preview, dismiss }
    let action: Action
    let sequence: UInt
    var seconds: Double { action == .preview ? 0.24 : 0.34 }
  }

  private(set) var mode: Mode = .closed
  private(set) var pending: Delay?
  private var sequence: UInt = 0
  private var suppressHover = false
  var isOpen: Bool { mode != .closed }

  mutating func handle(_ event: Event, hoverEnabled: Bool = true) {
    switch event {
    case .enterCaret:
      if mode == .preview { pending = nil }
      if mode == .closed && hoverEnabled && !suppressHover && pending == nil {
        schedule(.preview)
      }
    case .enterDrawer:
      if mode == .preview { pending = nil }
    case .leaveCaret:
      suppressHover = false
      if mode == .closed { pending = nil }
      if mode == .preview { schedule(.dismiss) }
    case .leaveDrawer:
      if mode == .preview { schedule(.dismiss) }
    case .click:
      pending = nil
      mode = (mode == .closed || mode == .preview) ? .pinned : .closed
      suppressHover = mode == .closed
    case .edit:
      pending = nil
      mode = .editor
    case .done:
      if mode == .editor { mode = .pinned }
    case .dismiss:
      pending = nil
      mode = .closed
    }
  }

  private mutating func schedule(_ action: Delay.Action) {
    sequence &+= 1
    pending = Delay(action: action, sequence: sequence)
  }

  mutating func fire(_ delay: Delay, pointer: Region, hoverEnabled: Bool = true) {
    guard pending == delay else { return }
    pending = nil
    switch delay.action {
    case .preview:
      if mode == .closed && pointer == .caret && hoverEnabled { mode = .preview }
    case .dismiss:
      if mode == .preview && pointer == .outside { mode = .closed }
    }
  }

  static func region(at point: CGPoint, caret: CGRect?, drawer: CGRect?) -> Region {
    if let caret, caret.contains(point) { return .caret }
    if let drawer, drawer.contains(point) { return .drawer }
    return .outside
  }
}
