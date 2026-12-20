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
