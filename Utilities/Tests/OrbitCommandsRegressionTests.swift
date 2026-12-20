// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitCommandsRegressionTests {
    static func run(_ suite: TestSuite) {
        search(suite)
        history(suite)
        catalogues(suite)
        motion(suite)
        downloads(suite)
    }

    private static func search(_ suite: TestSuite) {
        typealias Search = CommandBarSearch
        let rows = [
            CommandBarCandidate(index: 8, title: "list", keywords: "café", boost: 5000),
            CommandBarCandidate(index: 7, title: "cafe bar"),
            CommandBarCandidate(index: 4, title: "cafe"),
            CommandBarCandidate(index: 3, title: "café"),
            CommandBarCandidate(index: 1, title: "scafeteria", priority: 1)
        ]
        suite.expect(Search.rankedIndexes(candidates: rows, matching: "Ｃafé") == [1, 4, 3, 7, 8],
                     "priority, literal tier and source order survive folding and a large keyword boost")
        suite.expect(Search.score(title: "abcd acbdz", query: "acbd") == 780,
                     "a later prefix outranks an earlier transposition")
        suite.expect(Search.score(title: "abc a-b-c", query: "acb") == 16
                     && Search.score(title: "abc a-c-b", query: "acb") == 24,
                     "a subsequence beats the three-letter swap fallback")
        suite.expect(Search.score(title: "1234", query: "1324") == nil,
                     "swapped digits must not select another number")
        suite.expect(Search.isAdjacentTransposition("汉🚀字", "汉字🚀")
                     && !Search.withinOneEdit("汉🚀字A", "汉字🚀B"),
                     "one grapheme swap consumes the entire edit budget")
        suite.expect(Search.highlightOffsets(title: "reopen OPEN", query: "op") == [7, 8],
                     "a later word boundary wins over an interior substring")
        let ids = ["settings.feature.c", "x", "action.c.high", "settings.c", "toggle.c", "action.c.low"]
        let result = Search.featureOrdered(Array(ids.indices), id: { ids[$0] }, priority: { $0 == 3 ? 2 : 0 })
        suite.expect(result == [4, 1, 2, 3, 5, 0], "a priority settings row keeps its slot between presets")
        suite.expect(Search.splitTrailingNumber("  level   12345% ").number == 12345
                     && Search.argumentValue("12345%", in: 0...100) == nil,
                     "only an in-place argument enforces a four-digit limit")
    }

    private static func history(_ suite: TestSuite) {
        typealias Habits = CommandBarQueryHabits
        var cache = Habits.PreparationCache()
        var calls: [String] = []
        func prepare(_ text: String, _ byte: UInt8) -> Habits.PreparedQuery {
            Habits.prepare(text, key: Data(repeating: byte, count: 32), cache: &cache) { prefix, key in
                calls.append(prefix)
                return "\(key[0])-\(prefix)"
            }
        }
        _ = prepare("Frög", 1)
        _ = prepare("FR", 1)
        _ = prepare("fré", 1)
        let latest = prepare("fre", 2)
        suite.expect(calls == ["f", "fr", "fro", "frog", "fre", "f", "fr", "fre"],
                     "backspace reuses surviving prefixes and key rotation invalidates them")
        var store = Habits.Store()
        for i in 1...5 {
            store = Habits.recording(store, preparedQuery: latest, resultID: "row\(i)", now: Double(i))
        }
        suite.expect(store.count == 3 && store.values.allSatisfy { $0.count == 4 && $0["row1"] == nil },
                     "each digest independently evicts its oldest choice")
        var memory = CommandBarQueryMemory()
        for (i, id) in ["a", "a", "b", "c", "d", "e"].enumerated() {
            memory.record(query: "a b", id: id, step: i)
        }
        suite.expect(memory.boost(query: "a", id: "a") == 2 && memory.boost(query: "a b", id: "b") == 0,
                     "session choices protect a frequent older result")
    }

    private static func catalogues(_ suite: TestSuite) {
        let paths = ["/work/a.LOG", "/work/F.app/item", "/work/F.app", "/work/archive.tar.gz",
                     "/work/build", "/work/rebuild", "/work/rebuild"]
        var probes = [String]()
        let matches = CommandBarFileSearchSupport.offerable(paths: paths, patterns: ["*.log", ".tar.GZ", "BUILD"]) {
            probes.append($0)
            return $0.hasSuffix(".app")
        }
        suite.expect(matches == ["/work/F.app", "/work/rebuild"] && probes == ["/work", "/work/F.app"],
                     "package roots survive, package children stay hidden and ancestor checks are cached")
        let groups = ["z": ["localizableStrings": [["title": "Wi-Fi", "index": "config, DNS"]]],
                      "a": ["localizableStrings": [["title": "Config", "index": "dns, DNS"]]]]
        suite.expect(CommandBarSystemSettingsSupport.keywords(fromSearchTerms: groups, limit: 3) == "Config dns Wi-Fi",
                     "settings use the first spelling in sorted group order")
        let rows = PortManagerSupport.parseLsof("p18\ncExample\nPTCP\nn[::]:83\nn[::]:83\nPUDP\nn[::]:83\nn*:80->host:22")
        suite.expect(rows.map(\.protocolName) == ["TCP", "UDP"] && rows.allSatisfy { $0.startedAt == nil },
                     "a port may have both transports, never an inferred process identity")
        suite.expect(CommandBarColors.convert("rgb(0, 0, 0) → RGBA")?.formatted == "rgba(0, 0, 0, 1)",
                     "an explicit alpha format includes opaque alpha")
        suite.expect(CommandBarEmojiTileSize.gridTarget(from: 3, dx: 0, dy: 1, columns: 4, count: 6) == 3
                     && CommandBarEmojiTileSize.gridTarget(from: 4, dx: 0, dy: 1, columns: 4, count: 6) == 5,
                     "an incomplete target row differs from stepping beyond the grid")
    }

    private static func motion(_ suite: TestSuite) {
        let field = CGRect(x: 70, y: 44, width: 410, height: 46)
        let point = CGPoint(x: 85, y: 67)
        let drop = CommandBarDropletMotion.drop(edge: 12, centerX: 230, field: field, icon: point)
        let i = drop.frames.count / 3
        let up = drop.rewound(from: i, within: 0.1)
        let down = drop.remainder(from: i, within: 0.1)
        suite.expect(up.frames.first == down.frames.first && up.frames.last == drop.frames.first
                     && down.frames.last?.bead == field && down.frames.last?.mascot == point,
                     "both interruption paths start at the same off-centre bead and reach their endpoints")
        suite.expect([up, down].allSatisfy { $0.duration <= 0.1 && $0.keyTimes.first == 0 && $0.keyTimes.last == 1 },
                     "interrupted motion keeps the full normalised time range")
    }

    private static func downloads(_ suite: TestSuite) {
        typealias Policy = WhatsAppDownloadSupport
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let now = start.addingTimeInterval(10 * 86400)
        func allows(_ arrival: Date, _ edit: Date) -> Bool {
            Policy.isEligibleForAutomaticCleanup(category: .document, downloadedAt: arrival, modifiedAt: edit,
                                                 now: now, retentionDays: 7, enabledCategories: [.document],
                                                 includeExisting: false, automaticStartDate: start)
        }
        suite.expect(allows(start, start) && !allows(start.addingTimeInterval(-1), start)
                     && !allows(start, now), "automatic cleanup checks both the opt-in boundary and latest edit")
        suite.expect(Policy.category(contentTypeIdentifier: "public.image", extension: "PDF") == .document
                     && Policy.category(contentTypeIdentifier: "public.text", extension: "ZIP") == .archive,
                     "document and archive suffixes override conflicting types")
    }
}
