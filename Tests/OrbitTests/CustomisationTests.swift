import SwiftUI
import Testing
@testable import Orbit

@MainActor struct CustomisationTests {
  @Test func notchStartsClosedAndHasItsOwnHoverPreference() {
    let name = "Orbit.Notch." + UUID().uuidString
    let prefs = UserDefaults(suiteName: name)!
    defer { prefs.removePersistentDomain(forName: name) }
    prefs.set(true, forKey: "openOnHover")
    let state = OrbitState()
    state.restore(prefs)
    #expect(!state.expanded && !state.panelMounted && !state.openNotchOnHover)
    state.openNotchOnHover = true
    prefs.set(false, forKey: "openOnHover")
    let restored = OrbitState()
    restored.restore(prefs)
    #expect(restored.openNotchOnHover && !restored.expanded)
    restored.hovering = true
    restored.openNotchOnHover = false
    #expect(!restored.hovering)
    state.restore(prefs)
    #expect(!state.openNotchOnHover)
    #expect(!prefs.bool(forKey: "openOnHover"))
    #expect(Tool.matches("hover").contains(.appearance))
  }

  @Test func utilitiesRenamePreservesExistingFavouritesAndPins() {
    let key = UUID().uuidString
    let prefs = UserDefaults(suiteName: key)!
    defer { prefs.removePersistentDomain(forName: key) }
    prefs.set(["Launcher", "YQ Utilities", "Orbit Utilities", "Clipboard"], forKey: "myTools")
    prefs.set(["tab:music", "tool:YQ Utilities", "tab:tools", "tool:Orbit Utilities"], forKey: "quickActionIDs")
    let state = OrbitState()
    state.restore(prefs)
    #expect(state.myTools == [.apps, .utilities, .clipboard])
    #expect(state.pinnedActions.map(\.title) == ["Music", "Orbit Utilities", "Tools"])
    #expect(prefs.stringArray(forKey: "myTools") == ["Launcher", "Orbit Utilities", "Clipboard"])
    #expect(prefs.stringArray(forKey: "quickActionIDs") == ["tab:music", "tool:Orbit Utilities", "tab:tools"])
    state.restore(prefs)
    #expect(state.pinnedActions.map(\.id) == state.quickActionIDs)
  }

  @Test func utilitiesNameIsSearchableAndOpensTheSameCompanion() {
    #expect(Tool.matches("Orbit Utilities") == [.utilities])
    #expect(Tool.matches("utilities").contains(.utilities))
    #expect(OrbitUtilities.identifier == "com.yqsoftware.utilities")
    #expect(QuickAction.catalog.first { $0.tool == .utilities }?.title == "Orbit Utilities")
  }

  @Test func customRGBPersistsAndRejectsOutOfRangeValues() {
    let key = UUID().uuidString
    let prefs = UserDefaults(suiteName: key)!
    defer { prefs.removePersistentDomain(forName: key) }
    let highlight = OrbitHighlight()
    for value in [0, 0x0000FF, 0xFF0000, 0x008010, 0xFFFFFF] {
      highlight.chooseCustomRGB(value, in: prefs)
      highlight.chooseCustomRGB(-1, in: prefs)
      highlight.chooseCustomRGB(0x1000000, in: prefs)
      let restored = OrbitHighlight()
      restored.restore(prefs)
      #expect(restored.choice == "Custom" && restored.custom == value)
    }
    highlight.choose("Mint", in: prefs)
    #expect(highlight.choice == "Mint" && highlight.custom == 0xFFFFFF)
  }

  @Test func libraryAndFavouritesAreIndependentOfTabs() {
    let suite = "Orbit.Library." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set(["tool:Appearance", "tab:music"], forKey: "quickActionIDs")
    let state = OrbitState()
    state.restore(prefs)
    #expect(state.myTools == Tool.starterTools)
    #expect(state.pinnedActions.first?.title == "Settings")
    for tool in Tool.starterTools { state.toggleTool(tool) }
    let restored = OrbitState()
    restored.restore(prefs)
    #expect(restored.myTools.isEmpty)
    #expect(restored.quickActionIDs == state.quickActionIDs)
    restored.search = "notes"
    #expect(ToolsView(state: restored).availableTools.contains(.notes))
    for tool in Tool.library { restored.toggleTool(tool) }
    #expect(restored.myTools == Tool.library)
    restored.toggleTool(.appearance)
    #expect(!restored.myTools.contains(.appearance))
    #expect(Tool.matches("settings").contains(.appearance))
  }

  @Test func recoverSavedTools() {
    #expect(Tool.restoredTools(["bad", "Snippets", "Appearance", "Snippets", "Quick notes", "Suggestions"]) == [.snippets, .notes])
    #expect(Tool.restoredTools(nil) == Tool.starterTools)
    #expect(Tool.restoredTools([]).isEmpty)
  }

  @Test func everyPinCanReplaceEveryDefault() {
    let state = OrbitState()
    for action in QuickAction.catalog where !QuickAction.defaults.contains(action.id) {
      for (i, id) in QuickAction.defaults.enumerated() {
        state.quickActionIDs = QuickAction.defaults
        state.replacePin(id, with: action)
        #expect(state.quickActionIDs[i] == action.id)
        let replaced = state.quickActionIDs
        state.replacePin("invalid", with: action)
        state.replacePin(replaced[(i + 1) % 5], with: action)
        #expect(state.quickActionIDs == replaced && Set(replaced).count == 5)
      }
    }
  }

  @Test func colourRestorationAndLegibility() {
    let suite = "Orbit.Highlight." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let highlight = OrbitHighlight()
    for name in OrbitHighlight.presets {
      highlight.choose(name, in: prefs)
      let next = OrbitHighlight()
      next.restore(prefs)
      #expect(next.choice == name)
    }
    highlight.chooseCustom(.black, in: prefs)
    let next = OrbitHighlight()
    next.restore(prefs)
    #expect(next.choice == "Custom" && next.custom == 0)
    #expect(NSColor(next.colour).usingColorSpace(.sRGB)!.redComponent > 0.5)
    prefs.set(-1, forKey: "highlightRGB")
    prefs.set("bad", forKey: "highlight")
    next.restore(prefs)
    #expect(next.choice == "Peach" && next.custom == 0xFFB57D)
  }
}
