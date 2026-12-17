import Foundation
import Testing
@testable import Orbit

@MainActor struct VisibilityTests {
  private func isolated(_ work: (UserDefaults) -> Void) {
    let suite = "Orbit.VisibilityTests." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set([String](), forKey: "apps")
    work(preferences)
  }

  @Test func everyItemHasExactlyOneHome() {
    isolated { prefs in
      let model = Shortcuts(defaults: prefs)
      #expect(Placement.allCases == [.bar, .overflow])
      for item in model.items {
        for destination in [Placement.overflow, .bar, .overflow] {
          model.place(item, destination)
          let bar = Set(model.pinned.map(\.id))
          let drawer = Set(model.overflow.map(\.id))
          #expect(bar.isDisjoint(with: drawer))
          #expect(bar.union(drawer) == Set(model.items.map(\.id)))
          #expect(drawer.contains(item.id) == (destination == .overflow))
          #expect(!model.shouldPin(item))
        }
      }
      model.clearDrawer()
      let restored = Shortcuts(defaults: prefs)
      #expect(restored.overflow.isEmpty)
      #expect(restored.pinned.count == restored.items.count)
    }
  }

  @Test func removalAlwaysRequestsVisibleEvenIfPreviouslyHidden() {
    isolated { prefs in
      prefs.set(["sound": false], forKey: "originalVisibility")
      prefs.set(["sound": "Overflow"], forKey: "placements")
      let model = Shortcuts(defaults: prefs)
      model.clearDrawer()
      #expect(model.placement(model.items[0]) == .bar)
      #expect(model.journal.native.contains("sound"))
      #expect(prefs.object(forKey: "originalVisibility") == nil)
    }
  }

  @Test func formerOffMovesToBarAndExistingLayoutSurvives() {
    isolated { prefs in
      prefs.set(["sound": "Off", "wifi": "Bar", "battery": "Overflow"], forKey: "placements")
      let state = VisibilityJournal(prefs)
      #expect(state.placement("sound") == .bar)
      #expect(state.requested("sound") == .bar)
      #expect(state.placement("wifi") == .bar)
      #expect(state.placement("battery") == .overflow)
      #expect(state.pending.count == 1)
    }
  }

  @Test func interruptedNativeMoveRetainsConfirmedCopy() {
    isolated { prefs in
      var state = VisibilityJournal(prefs)
      state.request(["wifi"], .overflow)
      #expect(state.placement("wifi") == .bar)
      state.finish("wifi", .overflow, proxy: false)
      state.request(["wifi"], .bar)
      var retry = VisibilityJournal(prefs)
      #expect(retry.placement("wifi") == .overflow)
      #expect(retry.requested("wifi") == .bar)
      retry.finish("wifi", .bar, proxy: true)
      #expect(retry.placement("wifi") == .overflow)
      #expect(retry.proxies.isEmpty)
      retry.finish("wifi", .bar, proxy: false)
      #expect(retry.placement("wifi") == .bar)
      #expect(retry.pending.isEmpty)
    }
  }

  @Test func staleCompletionCannotUndoReversal() {
    isolated { prefs in
      var state = VisibilityJournal(prefs)
      state.request(["wifi", "sound"], .overflow)
      state.request(["sound"], .bar)
      state.finish("sound", .overflow, proxy: false)
      #expect(state.placement("sound") == .bar)
      #expect(state.requested("sound") == .bar)
      state.finish("wifi", .overflow, proxy: false)
      #expect(state.placement("wifi") == .overflow)
      #expect(state.pending == ["sound": "Bar"])
    }
  }

  @Test func proxyAndNativeBarIconsAreMutuallyExclusive() {
    isolated { prefs in
      let model = Shortcuts(defaults: prefs)
      let item = Shortcut(id: "test.launcher", name: "Launcher", symbol: "app")
      model.journal.request([item.id], .bar)
      model.journal.finish(item.id, .bar, proxy: true)
      #expect(model.shouldPin(item))
      model.journal.request([item.id], .overflow)
      #expect(model.shouldPin(item))
      model.journal.finish(item.id, .overflow, proxy: true)
      #expect(!model.shouldPin(item))
      model.journal.request([item.id], .bar)
      model.journal.finish(item.id, .bar, proxy: false)
      #expect(!model.shouldPin(item))
      #expect(VisibilityJournal(prefs).proxies.isEmpty)
    }
  }

  @Test func lockedExtrasStayInBarDuringIndividualAndBulkMoves() {
    isolated { prefs in
      let model = Shortcuts(defaults: prefs)
      let extras = Shortcut.menuExtras.map(\.item)
      model.mergeMenuBarApps(extras + extras)
      #expect(model.unavailableItems == Set(["clock", "controlCenter"]))
      for item in extras { model.place(item, .overflow) }
      model.movePinsToOverflow()
      #expect(Set(model.pinned.map(\.id)) == Set(["clock", "controlCenter"]))
      #expect(model.overflow.count == Shortcut.system.count + 2)
      #expect(!model.canMove(to: .overflow))
      #expect(model.journal.pending.isEmpty)
    }
  }

  @Test func movableExtrasSurviveRestartAndRestoreWithoutDuplicates() {
    isolated { prefs in
      let model = Shortcuts(defaults: prefs)
      let extras = Shortcut.menuExtras.map(\.item)
      model.mergeMenuBarApps(extras)
      for item in extras { model.place(item, .overflow) }
      let restored = Shortcuts(defaults: prefs)
      #expect(Set(restored.overflow.map(\.id)) == Set(["nowPlaying", "userSwitcher"]))
      restored.mergeMenuBarApps(extras)
      restored.clearDrawer()
      restored.mergeMenuBarApps(extras)
      #expect(restored.overflow.isEmpty)
      #expect(restored.pinned.count == Shortcut.system.count + extras.count)
      #expect(restored.journal.proxies.isEmpty)
    }
  }

  @Test func discoveringNativeAppRemovesExistingProxy() {
    isolated { prefs in
      let model = Shortcuts(defaults: prefs)
      let app = Shortcut(id: "test.status-item", name: "Status Item", symbol: "app",
        url: URL(fileURLWithPath: "/Applications/Status Item.app"))
      model.journal.request([app.id], .bar)
      model.journal.finish(app.id, .bar, proxy: true)
      #expect(model.shouldPin(app))

      model.mergeMenuBarApps([app, app])

      #expect(model.items.filter { $0.id == app.id }.count == 1)
      #expect(!model.shouldPin(app))
      #expect(model.journal.native.contains(app.id))
      #expect(model.journal.pending.isEmpty)
    }
  }

  @Test func discoveredAppRemainsInOverflowAfterItsStatusItemDisappears() {
    isolated { prefs in
      let model = Shortcuts(defaults: prefs)
      let app = Shortcut(id: "test.status-item", name: "Status Item", symbol: "app",
        url: URL(fileURLWithPath: "/Applications/Status Item.app"))
      model.mergeMenuBarApps([app])
      model.place(app, .overflow)
      model.mergeMenuBarApps([])

      #expect(model.overflow.contains(app))
      #expect(prefs.stringArray(forKey: "apps") == [app.url!.path])
    }
  }

  @Test func upgradeKeepsOptionOneLayout() {
    isolated { prefs in
      let layout = ["battery": "Bar", "bluetooth": "Overflow", "wifi": "Bar",
        "com.raycast.macos": "Overflow", "com.openai.codex": "Overflow"]
      prefs.set(layout, forKey: "placements")
      prefs.set(layout.mapValues { _ in true }, forKey: "originalVisibility")
      let state = VisibilityJournal(prefs)
      #expect(state.placements == layout)
      #expect(state.pending.isEmpty)
      #expect(state.proxies.isEmpty)
    }
  }
}
