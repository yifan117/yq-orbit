import Foundation
import Testing

@testable import Orbit

@MainActor struct OrbitTests {
  @Test func notchDismissalBounds() {
    for x: CGFloat in [-1440, 0, 1728] {
      let display = CGRect(x: x, y: -144, width: 1440, height: 900)
      let geometry = NotchGeometry(
        frame: display, left: nil, right: nil, inset: 0, menuHeight: 24)
      let cap = geometry.frame(expanded: false)
      #expect(geometry.containsHeader(CGPoint(x: cap.midX, y: display.maxY)))
      #expect(geometry.containsHeader(CGPoint(x: cap.maxX - 15, y: cap.midY)))
      #expect(!geometry.containsHeader(CGPoint(x: cap.maxX + 1, y: cap.midY)))
      #expect(!geometry.containsHeader(CGPoint(x: cap.midX, y: cap.minY - 1)))
    }
  }

  @Test func testInterruptedCollapse() {
    let state = OrbitState()
    state.expanded = true
    state.expanded = false
    let interrupted = state.presentationID
    #expect(state.panelMounted)
    state.expanded = true
    state.finishCollapse(interrupted)
    #expect(state.panelMounted)
    state.expanded = false
    state.finishCollapse(interrupted)
    #expect(state.panelMounted)
    state.finishCollapse(state.presentationID)
    #expect(!state.panelMounted)
  }

  @Test func testTabSlideDirection() {
    let state = OrbitState()
    for previous in Tab.allCases {
      for next in Tab.allCases {
        state.tab = previous
        state.tab = next
        #expect(state.tabSlide.sign == (next.position < previous.position ? .minus : .plus))
        #expect((state.tabSlide == 0) == (previous == next))
        #expect(state.tabSlide == -previous.slideOffset(from: next))
      }
    }
  }

  @Test func testCameraAttachment() {
    // The built-in display can sit to the left and above the primary screen.
    let display = CGRect(x: -1512, y: 300, width: 1512, height: 982)
    let geometry = NotchGeometry(
      frame: display,
      left: CGRect(x: -1512, y: 1250, width: 663.5, height: 32),
      right: CGRect(x: -663.5, y: 1250, width: 663.5, height: 32),
      inset: 32, menuHeight: 33)
    let compact = geometry.frame(expanded: false)
    let expanded = geometry.frame(expanded: true)
    #expect(compact.maxY == display.maxY)
    #expect(expanded.maxY == display.maxY)
    #expect(compact.midX == display.midX)
    #expect(expanded.midX == compact.midX)
    #expect(compact.height == 32)
    #expect(geometry.cutoutWidth == 185)
    #expect(compact.minX + NotchGeometry.wing == -848.5)
    #expect(compact.maxX - NotchGeometry.wing == -663.5)
    #expect(expanded.height == compact.height + NotchGeometry.bodyHeight)
  }

  @Test func testExternalDisplayFallback() {
    let display = CGRect(x: 1512, y: -240, width: 1920, height: 1080)
    let geometry = NotchGeometry(
      frame: display, left: nil, right: nil, inset: 0, menuHeight: 24)
    let compact = geometry.frame(expanded: false)
    #expect(compact.height == 24)
    #expect(compact.maxY == display.maxY)
    #expect(compact.midX == display.midX)
  }

  @Test func testArtworkBoundary() {
    let key = String(repeating: "a", count: 40)
    #expect(Player.coverURL("https://i.scdn.co/image/" + key) != nil)
    for url in [
      "file:///image/", "http://i.scdn.co/image/", "https://example.org/image/",
      "https://i.scdn.co:8080/image/", "https://i.scdn.co/image/subfolder/",
    ] {
      #expect(Player.coverURL(url + key) == nil)
    }
    #expect(Player.thumbnail(Data(count: 4_194_305)) == nil)
    #expect(Player.thumbnail(Data("plain text".utf8)) == nil)
  }

  @Test func testFileShelfBoundaries() {
    let state = OrbitState()
    for address in [
      "https://example.org/item", "file://example.org/share/test", "file:///tmp/name?query=1",
    ] {
      state.addFiles([URL(string: address)!])
    }
    #expect(state.files.isEmpty)
    let first = URL(fileURLWithPath: "/tmp/example.txt")
    state.addFiles([first, first])
    #expect(state.files == [first])
    state.addFiles((0..<30).map { URL(fileURLWithPath: "/tmp/example\($0)") })
    #expect(state.files.count == 24)
    #expect(OrbitState().files.isEmpty)
  }

  @Test func testReleaseOnTimeoutAndStop() {
    let state = OrbitState()
    defer { state.stopAwake() }
    state.choice = .minutes(0)
    state.toggleAwake()
    #expect(!state.lease.active)
    state.choice = .minutes(15)
    state.toggleAwake()
    #expect(state.lease.active)
    state.refresh(at: Date().addingTimeInterval(901))
    #expect(!state.lease.active)
    state.choice = .indefinite
    state.toggleAwake()
    #expect(state.lease.active)
    state.refresh(at: Date().addingTimeInterval(86400))
    #expect(state.lease.active)
    state.stopAwake()
    state.stopAwake()
    #expect(!state.lease.active)
    #expect(state.awake == nil)
  }

  @Test func testPlacementPersistenceAndEmptyDrawer() {
    let suite = "Orbit.Tests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set([String](), forKey: "apps")
    let model = Shortcuts(defaults: defaults)
    let item = model.items[0]
    model.place(item, .overflow)
    #expect(model.overflow.map(\.id) == [item.id])
    model.place(item, .bar)
    #expect(Shortcuts(defaults: defaults).placement(item) == .bar)
    #expect(model.overflow.isEmpty)
    model.place(item, .overflow)
    model.clearDrawer()
    #expect(Shortcuts(defaults: defaults).overflow.isEmpty)
  }

  @Test func testIndependentFocusTimer() {
    let state = OrbitState()
    state.toggleFocus()
    #expect(!state.lease.active)
    state.refresh(at: Date().addingTimeInterval(100))
    #expect((1399...1401).contains(state.focusLeft))
    state.resetFocus()
    #expect(state.focusEnd == nil)
    #expect(state.focusLeft == 1500)
  }

  @Test func testDurations() {
    for invalid in [-1, 0, 6000, Int.max] {
      #expect(!DurationChoice.minutes(invalid).valid)
    }
    #expect(DurationChoice.minutes(5999).valid)
    let now = Date()
    let timed = Session(duration: .minutes(2), started: now)
    #expect(timed.remaining(at: now.addingTimeInterval(119.1)) == 1)
    #expect(timed.remaining(at: now.addingTimeInterval(120)) == 0)
    #expect(Session(duration: .indefinite, started: now).end == nil)
  }
}
