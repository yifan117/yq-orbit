// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

struct GlobalShortcut { let displayString: String }
enum DefaultsKey {
    static let commandBarLinks = "links", commandBarUsage = "usage"
    static let commandBarQueryHabitKey = "key", commandBarQueryHabits = "habits"
}
enum Language { case enUS }
struct L10n {
    static let shared = L10n()
    let language = Language.enUS
}
@dynamicMemberLookup struct CommandBarFeatureStrings {
    let quitFormat = "Quit %@"
    subscript(dynamicMember name: String) -> String { name }
}
enum FeatureStrings {
    static func commandBar(_ language: Language) -> CommandBarFeatureStrings { .init() }
}
struct CommandBarEntry {
    let id: String
    var title: String
    var stableKey: String { id }
    var subtitle = ""
    var keywords = ""
    var matchTitle: String?
    var numericRange: ClosedRange<Int>?
    var takesArgument = false
    var countsUsage = true
    var isActive = false
    func withSubtitle(_ text: String) -> Self {
        var row = self
        row.subtitle = text
        return row
    }
    func matchesAnswerName(_ word: String) -> Bool { word == "storage" }
}
enum CommandBarCatalog {
    static let curatedSuggestionIDs = ["action.top"]
    static func clipboardBrowseEntries(limit: Int, bar: CommandBarFeatureStrings, paste: () -> Void)
        -> [CommandBarEntry] { [] }
    static func answerEntry(for query: String, bar: CommandBarFeatureStrings, enabled: Bool) -> CommandBarEntry? {
        enabled && query == "cafe" ? CommandBarEntry(id: "color.preview", title: "colour") : nil
    }
    static func openURLEntry(for query: String, bar: CommandBarFeatureStrings) -> CommandBarEntry? { nil }
    static func scriptAnswerEntry(link: CommandBarLink, result: String, bar: CommandBarFeatureStrings)
        -> CommandBarEntry { CommandBarEntry(id: "result", title: result) }
    static func fileEntries(_ paths: [String], bar: CommandBarFeatureStrings) -> [CommandBarEntry] { [] }
}
final class Provider {
    var isAwaiting = false
    var answer: String?
    var request: String?
    func cancelPending() { isAwaiting = false }
    func cachedPaths(for query: String) -> [String]? { nil }
    func schedule(query: String, scopes: [String], patterns: [String]) { isAwaiting = true }
    func schedule(link: CommandBarLink, argument: String) { isAwaiting = true; request = link.name + "|" + argument }
    func cachedResult(linkID: UUID, argument: String) -> String? { answer }
}
final class CommandBarService {
    final class UserDefaults {
        static let standard = UserDefaults()
        var links: Data?
        func data(forKey key: String) -> Data? { links }
        func string(forKey key: String) -> String? { nil }
    }
    enum Mode { case search, argument, confirm, uninstallReview, uninstallHomebrewConfirm, actions, naming, capturingShortcut }
    var mode = Mode.search
    var builtLanguage: Language?
    let isTearingDown = false, compactMode = false, isPeekingHome = false
    var presentationLifecycle = CommandBarPresentationLifecycle()
    var query = "", selectionPreview = ""
    var selectedID: String?, lastRankedQuery: String?, searchedClipboardHistory: String?
    var selectedIndex = 0
    var isCompactHome = false, awaitsAnswers = false, isShowingSuggestions = false
    var rows = [CommandBarEntry](), sectionTitles = [Int: String](), categoryChips = [CommandBarSource]()
    var activeCategory: CommandBarSource?
    static let chipOrder: [CommandBarSource] = []
    var disabledCache = Set<CommandBarSource>()
    var aliasCache = [String: String](), pinOrderCache = [String](), pinCache = Set<String>(), hiddenCache = Set<String>()
    var usageCache = [String: CommandBarUse]()
    var entriesByID = [String: CommandBarEntry](), entriesByStableKey = [String: CommandBarEntry]()
    var normalizedByID = [String: (title: String, keywords: String)]()
    var emojiBaseFold: [(title: String, keywords: String)]?
    var catalog = [CommandBarEntry](), selectionEntries = [CommandBarEntry](), uninstallSelectionEntries = [CommandBarEntry]()
    var appEntries = [CommandBarEntry](), menuEntries = [CommandBarEntry](), quitEntries = [CommandBarEntry]()
    var emojiEntries = [CommandBarEntry](), macSettingsEntries = [CommandBarEntry](), windowEntries = [CommandBarEntry]()
    var uninstallEntries = [CommandBarEntry](), killProcessEntries = [CommandBarEntry]()
    var queryMemory = CommandBarQueryMemory(), queryHabitStore = CommandBarQueryHabitStoreCache()
    var preparedHabitQuery = CommandBarQueryHabits.PreparationCache()
    let habitKey = Data(repeating: 1, count: 32)
    var fileScopeCache = [String](), fileIgnoreCache = [String]()
    let fileSearch = Provider(), scriptRunner = Provider()
    func isEnabled(_ source: CommandBarSource) -> Bool { !disabledCache.contains(source) }
    func categoryContent(_ category: CommandBarSource, bar: CommandBarFeatureStrings) -> [CommandBarEntry] {
        category == .emoji ? emojiEntries : appEntries
    }
    func clipboardRows(matching text: String, bar: CommandBarFeatureStrings, limit: Int = 4) -> [CommandBarEntry] { [] }
    func categoryHasContent(_ source: CommandBarSource) -> Bool { false }
    func categoryHeading(_ source: CommandBarSource, count: Int) -> String { source.rawValue }
    func stopClipboardSearch() {}
    func rebuildCatalog(index: Bool) {}
    func rebuildRunningEntries() {}
    func refreshPanelLayout() {}
    func pasteClipboardEntry() {}
    func search(_ text: String) -> [String] {
        clearIndex()
        indexEntries()
        query = text
        refreshResults()
        return rows.map(\.id)
    }
