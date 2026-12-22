// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
let service = CommandBarService()
service.appEntries = (0..<50).map { CommandBarEntry(id: "app.\($0)", title: "cafe \($0)") }
service.emojiEntries = [CommandBarEntry(id: "emoji.tea", title: "Tea")]
service.catalog = [CommandBarEntry(id: "action.top", title: "Other")]
service.pinOrderCache = ["app.2"]
let home = service.search("")
precondition(home == ["app.2", "action.top"])
precondition(service.sectionTitles == [0: "pinnedTitle", 1: "suggestionsLabel"])
let global = service.search("cafe")
precondition(global.count == 6 && global[1] == "color.preview")
service.selectedID = global[3]
precondition(service.search("cafe") == global && service.selectedIndex == 3)
service.activeCategory = .apps
precondition(service.search("caf").count == 40 && service.selectedIndex == 0)
service.activeCategory = nil
precondition(service.search(":tea") == ["emoji.tea"])
service.disabledCache = [.emoji]
precondition(service.search(":").isEmpty)
service.disabledCache = []
let links = ["go", "go far"].map { CommandBarLink(name: $0, kind: .script, destination: "/fixture") }
CommandBarService.UserDefaults.standard.links = CommandBarLinks.encode(links)
service.catalog = links.map { CommandBarEntry(id: "link." + $0.id.uuidString, title: $0.name, takesArgument: true) }
let query = "go far Places"
let best = service.catalog[1].id
precondition(service.search(query) == [best] && service.scriptRunner.request == "go far|Places")
service.scriptRunner.answer = "done"
precondition(service.search(query) == ["result"] && !service.awaitsAnswers)
service.hiddenCache = [best]
precondition(service.search(query).isEmpty)
service.disabledCache = [.links]
service.hiddenCache = []
precondition(service.search(query).isEmpty)
print("Launcher search checks passed")

// Check the same ranking rules through the production query normaliser.
do {
    typealias Memory = CommandBarQueryMemory
    precondition(Memory.prefixes(of: "  Å B  ") == ["a", "a b"])
    precondition(Memory.prefixes(of: "ABCDEFGHIJK LMNO").last == "abcdefghijk")
    var session = Memory()
    for i in 0..<100 {
        session.record(query: "☀️ cafe", id: "old", step: i)
    }
    for i in 1...4 {
        session.record(query: "☀️ CAFE", id: String(i), step: i + 100)
    }
    precondition(session.boost(query: "☀️ CAFÉ", id: "old") == 3)
    precondition(session.boost(normalizedQuery: "☀️ c", id: "1") == 0)
    precondition(session.boost(normalizedQuery: "☀️ c", id: "2") == 1)
    let saved = session
    session.forget(id: "old")
    precondition(session.boost(query: "☀️", id: "old") == 0)
    precondition(saved.boost(query: "☀️", id: "old") == 3)
    session.clear()
    precondition(session.isEmpty)

    // Single-character keys isolate eviction of entire shortlists.
    let keys = (0..<96).map { String(UnicodeScalar(0x4e00 + $0)!) }
    for (index, key) in keys.enumerated() {
        session.record(query: key, id: "choice", step: index)
    }
    for (index, key) in keys.enumerated() {
        precondition(session.boost(query: key, id: "choice") == (index < 36 ? 0 : 1))
    }
}
print("Session ranking checks passed")
