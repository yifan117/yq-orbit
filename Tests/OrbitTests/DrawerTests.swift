import Foundation
import Testing
@testable import Orbit

struct DrawerTests {
  typealias Event = DrawerInteraction.Event
  typealias Region = DrawerInteraction.Region

  private func preview() throws -> DrawerInteraction {
    var state = DrawerInteraction()
    state.handle(.enterCaret)
    let delay = try #require(state.pending)
    state.fire(delay, pointer: .caret)
    #expect(state.mode == .preview)
    return state
  }

  @Test func quickPassDoesNotOpen() throws {
    var state = DrawerInteraction()
    state.handle(.enterCaret)
    let first = try #require(state.pending)
    state.handle(.leaveCaret)
    state.handle(.enterCaret)
    let second = try #require(state.pending)
    state.fire(first, pointer: .caret)
    #expect(!state.isOpen)
    state.fire(second, pointer: .outside)
    #expect(!state.isOpen)
  }

  @Test func crossingGapInBothDirections() throws {
    var state = try preview()
    state.handle(.leaveCaret)
    let toDrawer = try #require(state.pending)
    state.handle(.enterDrawer)
    state.fire(toDrawer, pointer: .outside)
    #expect(state.mode == .preview)
    state.handle(.leaveDrawer)
    let toCaret = try #require(state.pending)
    state.handle(.enterCaret)
    state.fire(toCaret, pointer: .outside)
    #expect(state.mode == .preview)
    state.handle(.leaveCaret)
    let away = try #require(state.pending)
    state.fire(away, pointer: .outside)
    #expect(!state.isOpen)
  }

  @Test func missedEntryDoesNotDismissOverEitherSurface() throws {
    for region in [Region.caret, .drawer] {
      var state = try preview()
      state.handle(.leaveCaret)
      let delay = try #require(state.pending)
      state.fire(delay, pointer: region)
      #expect(state.mode == .preview)
    }
  }

  @Test func clickBeforeDwellAndClickToClose() throws {
    var state = DrawerInteraction()
    state.handle(.enterCaret)
    let pending = try #require(state.pending)
    state.handle(.click)
    state.fire(pending, pointer: .caret)
    #expect(state.mode == .pinned)
    state.handle(.click)
    state.handle(.enterCaret)
    #expect(!state.isOpen && state.pending == nil)
    state.handle(.leaveCaret)
    state.handle(.enterCaret)
    #expect(state.pending?.action == .preview)
  }

  @Test func pinAndEditCancelDelayedDismissal() throws {
    for event in [Event.click, .edit] {
      var state = try preview()
      state.handle(.leaveCaret)
      let pending = try #require(state.pending)
      state.handle(event)
      state.fire(pending, pointer: .outside)
      #expect(state.mode == (event == .edit ? .editor : .pinned))
      state.handle(.done)
      state.handle(.leaveDrawer)
      #expect(state.mode == .pinned && state.pending == nil)
      state.handle(.click)
      #expect(!state.isOpen)
    }
  }

  @Test func outsideClickAndEscapeInvalidateTimers() throws {
    var state = DrawerInteraction()
    state.handle(.enterCaret)
    let pending = try #require(state.pending)
    state.handle(.dismiss)
    state.fire(pending, pointer: .caret)
    #expect(!state.isOpen)
    for event in [Event.edit, .click] {
      state.handle(event)
      state.handle(.dismiss)
      #expect(!state.isOpen && state.pending == nil)
    }
  }

  @Test func clickOnlyStillSupportsEditor() {
    var state = DrawerInteraction()
    state.handle(.enterCaret, hoverEnabled: false)
    #expect(state.pending == nil)
    state.handle(.click, hoverEnabled: false)
    #expect(state.mode == .pinned)
    state.handle(.edit, hoverEnabled: false)
    #expect(state.mode == .editor)
    state.handle(.done)
    #expect(state.mode == .pinned)
  }

  @Test func caretPaddingAndNegativeDisplayCoordinates() {
    let caret = CGRect(x: -323, y: 949, width: 38, height: 33)
    let drawer = CGRect(x: -421, y: 895, width: 234, height: 50)
    func hit(_ x: CGFloat, _ y: CGFloat) -> Region {
      DrawerInteraction.region(at: CGPoint(x: x, y: y), caret: caret, drawer: drawer)
    }
    #expect(hit(-322, 981.5) == .caret)
    #expect(hit(-286, 950) == .caret)
    #expect(hit(-284, 950) == .outside)
    #expect(hit(-304, 947) == .outside)
    #expect(hit(-304, 944) == .drawer)
  }

  @Test func repeatedClicksAndStaleCallbacks() throws {
    var state = DrawerInteraction()
    for _ in 0..<500 {
      state.handle(.enterCaret)
      let delayed = try #require(state.pending)
      state.handle(.click)
      state.handle(.click)
      state.handle(.leaveCaret)
      state.fire(delayed, pointer: .caret)
      #expect(!state.isOpen && state.pending == nil)
    }
  }

  @MainActor @Test func moveAllIncludesEveryItemAndPreservesPreferences() {
    let name = "Orbit.DrawerTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set([String](), forKey: "apps")
    let model = Shortcuts(defaults: defaults)
    #expect(model.openOnHover)
    model.openOnHover = false
    model.place(model.items[0], .bar)
    model.place(model.items[1], .overflow)
    model.place(model.items[2], .bar)
    var updates = 0
    model.changed = { updates += 1 }
    model.movePinsToOverflow()
    model.movePinsToOverflow()
    let restored = Shortcuts(defaults: defaults)
    #expect(updates == 1)
    #expect(!restored.openOnHover)
    #expect(restored.pinned.isEmpty)
    #expect(restored.overflow.count == 4)
    #expect(restored.placement(model.items[3]) == .overflow)
  }
}
