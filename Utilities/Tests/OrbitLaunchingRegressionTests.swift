// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitLaunchingRegressionTests {
    static func run(_ suite: TestSuite) {
        let commands = ["find", "Find Café", "FIND CAFE"].map {
            CommandBarLink(name: $0, kind: .script, destination: "/fixture")
        }
        let input = "ＦＩＮＤ　cafe  Crème\tBRÛLÉE"
        let winner = CommandBarLinks.matchingScriptLink(in: commands, query: input)
        suite.expect(winner?.link.id == commands[1].id && winner?.argument == "Crème BRÛLÉE",
                     "equal folded script names keep saved order and preserve the argument")
        suite.expect(CommandBarLinks.matchingScriptLinks(in: commands, query: input) == commands,
                     "an answer shadows every matching script, including shorter names")
        suite.expect(CommandBarLinks.expand("{query}", kind: .place, query: "{selection}", selection: "{date}",
                                            date: "today") == "today",
                     "path substitutions can introduce later placeholders")
        suite.expect(CommandBarPreferences.aliasHit("apple app", query: "APP") == .exact,
                     "a later whole alias wins over an earlier prefix")
        suite.expect(CommandBarPreferences.decodePins(" a\nb\na \n\n") == ["a", "b"],
                     "trimmed pins retain first occurrence order")
        for source in CommandBarSource.allCases {
            if let prefix = source.idPrefix {
                suite.expect(CommandBarPreferences.source(ofRowID: prefix + "child.x") == source,
                             "the source owns nested IDs under \(prefix)")
            }
        }
        var router = CommandBarRowShortcuts.FallbackKeyRouter()
        _ = router.routeDown(keyCode: 7, captureIsActive: true, isRepeat: true)
        _ = router.routeDown(keyCode: 8, captureIsActive: true, isRepeat: false)
        suite.expect(router.routeDown(keyCode: 7, captureIsActive: false, isRepeat: false) == .record
                     && !router.swallowsUp(7) && router.swallowsUp(8) && router.isEmpty,
                     "a fresh press clears only its own missing release")

        let invalid = RadialMenuItem(kind: .app, payload: " ")
        var duplicate = invalid
        duplicate.payload = "/fixture"
        let leaf = RadialMenuItem(kind: .url, payload: " example.test:8080 ", children: [duplicate])
        let child = RadialMenuItem(kind: .submenu, children: [duplicate, leaf, RadialMenuItem(kind: .submenu)])
        let wheel = RadialMenuSupport.sanitized([invalid, duplicate, child])
        suite.expect(wheel.count == 1 && wheel.first?.children.count == 2
                     && wheel.first?.children.last?.payload == "https://example.test:8080"
                     && wheel.first?.children.last?.children.isEmpty == true,
                     "invalid rows reserve IDs only on their wheel and nested submenus stop at depth two")
        let first = RadialMenuProfile(name: " one ", mouseButton: "back")
        let second = RadialMenuProfile(name: "two", mouseButton: "button:3", trackpadTap: true)
        let saved = RadialMenuSupport.sanitizedProfiles([first, first, second])
        suite.expect(saved.map(\.mouseButton) == ["back", "off"] && saved.map(\.name) == ["one", "two"]
                     && saved.last?.trackpadTap == true, "the first profile owns a button across spelling variants")
        let line = #"{"pid":8,"artworkBase64":"YQ==","itemIdentifier":"x","canSeek":false}"#
        let reply = RadialNowPlayingSupport.adapterReply(from: Data(("log\n" + line + "\r\n\t ").utf8))
        suite.expect(reply?.pid == 8 && reply?.info["canSeek"] as? Bool == false
                     && reply?.info[RadialNowPlayingSupport.artworkDataKey] as? Data == Data([97]),
                     "adapter replies ignore trailing blank lines and retain false capability flags")
        suite.expect(RadialNowPlayingSupport.adapterReply(from: Data((line + "\ninvalid").utf8)) == nil,
                     "an invalid final record never reuses stale player data")
        var visited: [String] = []
        let files = CommandBarFileSearchSupport.offerable(
            paths: ["/A/B/x", "/A/B/y", "/A/.cache/z", "/A/C", "/A/C"], patterns: []) {
                visited.append($0)
                return $0 == "/A/B"
            }
        suite.expect(files == ["/A/C"] && visited == ["/A", "/A/B"],
                     "file search caches shared ancestors and rejects packages and hidden paths")
    }
}
