// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

let suite = TestSuite()
OrbitCatalogRegressionTests.run(suite)
typealias Catalog = CommandBarCatalog
let bar = CommandBarFeatureStrings()
func answers() -> [CommandBarEntry] { Catalog.systemAnswerEntries(Strings(), bar: bar) }

suite.expect(answers().isEmpty, "waiting for the first sample produces no placeholder rows")
Catalog.cachedMemory = (8, 5, 0)
suite.expect(answers().isEmpty, "a zero memory total cannot produce a ratio")
Catalog.cachedMemory = (10, 5, 8)
AppFeature.monitorMemory.isAvailable = false
suite.expect(answers().isEmpty, "a disabled memory feature hides even a cached reading")
AppFeature.monitorMemory.isAvailable = true
suite.expect(answers().first?.subtitle == "m8 of m8" && answers().first?.answerValue == "125%",
             "only the formatted byte count is clamped when samples overshoot")
UserDefaults.standard.metric = "app"
Catalog.cachedBattery = BatteryInfo(percent: 80, isCharging: false, isOnBattery: false, isOnExternalPower: true)
Catalog.cachedBootVolumeSpace = (1, 3)
let rows = answers()
suite.expect(rows.map(\.id) == ["answer.battery", "answer.memory", "answer.storage"]
             && rows.allSatisfy { !$0.countsUsage }, "transient answers keep their order and never train ranking")
suite.expect(rows.map(\.title) == ["Battery", "App", "Disk"]
             && rows.map(\.subtitle) == ["Plugged", "m5 of m8", "d1 free of d3"]
             && rows.map(\.answerValue) == ["80%", "63%", "33%"], "each answer uses its own metric and units")
let symbol = rows.first.flatMap { row -> String? in
    guard case .symbol(let name) = row.icon else { return nil }
    return name
}
suite.expect(symbol == "battery.100.bolt", "external power shows a bolt even when charging is paused")
Catalog.cachedBattery = nil
Catalog.cachedMemory = nil
Catalog.cachedBootVolumeSpace = nil
rows.forEach { $0.run(nil) }
suite.expect(Catalog.events == ["80%", "m5 / m8", "d1"], "copy payloads come from the displayed snapshot")

Catalog.events.removeAll()
let links = [
    CommandBarLink(name: "Web", kind: .link, destination: "example.invalid"),
    CommandBarLink(name: "Search", kind: .link, destination: "example.invalid/{query}"),
    CommandBarLink(name: "Place", kind: .place, destination: "/Fixture"),
    CommandBarLink(name: "Tool", kind: .script),
    CommandBarLink(name: "Bare", kind: .script, runsWithoutArgument: true),
]
let saved = Catalog.linkEntries(links, bar: bar)
suite.expect(saved.map(\.id) == links.map { "link." + $0.id.uuidString }
             && saved.map(\.subtitle) == ["Link", "Search", "Link", "Run", "Bare"], "saved links retain order and hints")
suite.expect(saved.map(\.takesArgument) == [false, true, false, true, true]
             && saved.map(\.keepsBarOpen) == saved.map(\.takesArgument), "even bare scripts may take input")
suite.expect(saved.compactMap(\.revealPath) == ["/Fixture"] && Catalog.events.isEmpty,
             "building rows only exposes literal places and performs no action")
saved.forEach { $0.run(nil) }
suite.expect(Catalog.events == ["open Web", "open Search", "open Place", "run Tool", "run Bare"],
             "each row runs its own saved action on invocation")
suite.finish()
