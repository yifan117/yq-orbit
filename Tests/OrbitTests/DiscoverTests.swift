import Foundation
import Testing
@testable import Orbit

@MainActor struct DiscoverTests {
  @Test func deliberateOpenOnlyAndReturningTab() throws {
    let suite = "Orbit.Discover." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let state = OrbitState()
    state.restore(prefs)
    #expect(state.myTools.first == .utilities)
    #expect(state.quickActionIDs == QuickAction.defaults)
    #expect(QuickAction.maximum == 5)
    #expect(Tool.matches("discover") == [.utilities])
    state.hovering = true
    state.expanded = true
    state.expanded = false
    state.prepareFirstOpen(hasCompanion: false)
    #expect(!state.showingUtilitiesIntro)
    #expect(!prefs.bool(forKey: "utilitiesIntroSeen"))
    state.prepareFirstOpen(hasCompanion: true)
    state.expanded = true
    #expect(state.tab == .tools && state.tool == nil && state.showingUtilitiesIntro)
    #expect(!state.clipboard.active)
    #expect(state.bodyHeight >= 448)
    state.dismissUtilitiesIntro()
    #expect(!state.showingUtilitiesIntro)
    state.chooseTab(.focus, reduceMotion: true)
    state.expanded = false
    state.prepareFirstOpen(hasCompanion: true)
    #expect(state.tab == .focus && !state.showingUtilitiesIntro)
    let reopened = OrbitState()
    reopened.restore(prefs)
    reopened.prepareFirstOpen(hasCompanion: true)
    #expect(reopened.tab == .focus && !reopened.showingUtilitiesIntro)
  }

  @Test func previousStarterMigratesOnceAndCanBeEdited() throws {
    let suite = "Orbit.Discover." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let original: [Tool] = [.apps, .clipboard, .notes, .capture, .color, .files, .sound, .stats]
    prefs.set(original.map(\.rawValue), forKey: "myTools")
    let state = OrbitState()
    state.restore(prefs)
    #expect(state.myTools == [.utilities] + original)
    state.toggleTool(.utilities)
    let next = OrbitState()
    next.restore(prefs)
    #expect(next.myTools == original)
    next.prepareFirstOpen(hasCompanion: true)
    next.expanded = true
    next.expanded = false
    #expect(!next.showingUtilitiesIntro)
    next.restore(prefs)
    #expect(next.myTools == original)
  }

  @Test func customAndEmptyToolsSurvive() throws {
    for custom: [Tool] in [[], [.notes, .apps], [.notes, .utilities, .clipboard]] {
      let suite = "Orbit.Discover." + UUID().uuidString
      let prefs = try #require(UserDefaults(suiteName: suite))
      defer { prefs.removePersistentDomain(forName: suite) }
      prefs.set(custom.map(\.rawValue), forKey: "myTools")
      prefs.set(["tab:awake", "tool:Clipboard"], forKey: "quickActionIDs")
      let state = OrbitState()
      state.restore(prefs)
      state.prepareFirstOpen(hasCompanion: true)
      #expect(state.myTools == custom)
      #expect(state.quickActionIDs == ["tab:awake", "tool:Clipboard"])
    }
  }

  @Test func discoverLinksAreExact() throws {
    for name in ["clipboard", "tiling", "capture", "bar", "shelf", "audio"] {
      let base = "orbit-mac://island/" + name
      #expect(IslandDestination(url: try #require(URL(string: base)))?.rawValue == name)
      for suffix in ["/", "/start", "?run=true", "#start", "%2F"] {
        let url = try #require(URL(string: base + suffix))
        #expect(IslandDestination(url: url) == nil)
      }
    }
  }
}
