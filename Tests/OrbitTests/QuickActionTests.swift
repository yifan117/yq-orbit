import Foundation
import Testing
@testable import Orbit

@MainActor struct QuickActionTests {
  @Test func originalBarAndEveryDestinationRemainAvailable() {
    #expect(QuickAction.sanitized(QuickAction.defaults) == QuickAction.defaults)
    #expect(QuickAction.catalog.filter { $0.tool == nil }.map(\.tab) == Tab.allCases)
    #expect(QuickAction.catalog.contains { $0.tab == .audio })
    #expect(Set(QuickAction.catalog.map(\.id)).count == QuickAction.catalog.count)
  }
  @Test func invalidDuplicateAndOversizedSavedBarsAreSanitized() {
    let ids = ["unknown", "tab:audio", "tab:audio"] + QuickAction.defaults
    #expect(QuickAction.sanitized(ids) == ["tab:audio", "tab:music", "tab:shelf", "tab:focus", "tab:awake"])
    #expect(QuickAction.sanitized([]).isEmpty)
  }
  @Test func reorderBoundariesDoNotRemoveAnAction() {
    let initial = QuickAction.defaults
    #expect(QuickAction.moved(initial, id: initial[0], offset: -1) == initial)
    #expect(QuickAction.moved(initial, id: initial[4], offset: 1) == initial)
    #expect(QuickAction.moved(initial, id: "missing", offset: 1) == initial)
    let moved = QuickAction.moved(initial, id: initial[1], offset: -1)
    #expect(moved[0] == initial[1] && moved[1] == initial[0])
  }
  @Test func selectionsPersistIncludingAnIntentionallyEmptyBar() {
    let suite = "Orbit.QuickActions." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let state = OrbitState(); state.restore(prefs)
    state.quickActionIDs = ["tab:audio", "tool:Clipboard"]
    let next = OrbitState(); next.restore(prefs)
    #expect(next.quickActionIDs == state.quickActionIDs)
    next.quickActionIDs = []
    let empty = OrbitState(); empty.restore(prefs)
    #expect(empty.pinnedActions.isEmpty)
  }
  @Test func selectingAToolUsesItsPageAndExactlyOneHighlight() {
    let state = OrbitState()
    let notes = QuickAction.catalog.first { $0.tool == .notes }!
    state.quickActionIDs = [notes.id, "tab:tools"]
    state.perform(notes, reduceMotion: true)
    #expect(state.tab == .tools && state.tool == .notes)
    #expect(state.pinnedActions.filter(state.isSelected).map(\.id) == [notes.id])
    state.perform(QuickAction.catalog.first { $0.id == "tab:tools" }!, reduceMotion: true)
    #expect(state.tool == nil && state.search.isEmpty)
    #expect(state.pinnedActions.filter(state.isSelected).map(\.id) == ["tab:tools"])
  }
  @Test func addingDuplicateAndSixthPinIsIgnored() {
    let state = OrbitState()
    let audio = QuickAction.catalog.first { $0.tab == .audio }!
    state.pin(audio)
    #expect(state.quickActionIDs == QuickAction.defaults)
    state.quickActionIDs.removeLast()
    state.pin(audio); state.pin(audio)
    #expect(state.quickActionIDs.count == 5 && state.quickActionIDs.last == audio.id)
  }
  @Test func reorderedTabsSlideInTheirVisibleDirection() {
    let state = OrbitState()
    state.quickActionIDs = ["tab:audio", "tab:music", "tab:shelf"]
    state.tab = .music
    state.select(.audio, reduceMotion: true)
    #expect(state.tabSlide < 0)
    state.select(.shelf, reduceMotion: true)
    #expect(state.tabSlide > 0)
    state.select(.shelf, reduceMotion: true)
    #expect(state.tab == .shelf)
  }
  @Test func momentaryToolsCannotBeDetachedAsPages() {
    for tool in [Tool.capture, .color, .files] {
      #expect(!QuickAction.catalog.first(where: { $0.tool == tool })!.opensPage)
    }
    #expect(QuickAction.catalog.first(where: { $0.tool == .notes })!.opensPage)
  }
  @Test func audioSetupsRejectUnsafeAndNonFiniteLevels() {
    func preset(_ level: Double?, name: String = "Desk") -> OrbitAudioPreset {
      OrbitAudioPreset(name: name, output: "speaker", input: "mic", effects: nil,
        outputVolume: level, inputVolume: nil, balance: 0.5)
    }
    #expect(preset(0).isValid && preset(1).isValid && preset(nil).isValid)
    for level in [Double.nan, .infinity, -0.01, 1.01] { #expect(!preset(level).isValid) }
    #expect(!preset(0.5, name: " ").isValid)
    #expect(!preset(0.5, name: String(repeating: "x", count: 61)).isValid)
  }
}
