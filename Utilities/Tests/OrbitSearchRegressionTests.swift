// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitSearchRegressionTests {
    static func run(_ suite: TestSuite) {
        func path(_ destination: String, _ kind: CommandBarLink.Kind = .place) -> String? {
            CommandBarLinks.revealPath(for: CommandBarLink(kind: kind, destination: destination))
        }
        for field in CommandBarLinkPlaceholder.allCases {
            suite.expect(path("  /Projects/\(field.token)/draft  ") == nil,
                         "places with an unresolved \(field.rawValue) have no Finder action")
        }
        suite.expect(path("  \t") == nil && path("/Notes", .script) == nil && path("/Notes", .link) == nil,
                     "only nonempty saved places support Reveal")
        suite.expect(path(" \t/Été/{draft} 01\n ") == "/Été/{draft} 01\n",
                     "trim spaces and tabs but retain unknown tokens and filename newlines")

        let field = CommandBarFeatureTests.CopyAnswerHost.Completion()
        field.query = ":ha"
        for name in ["hand", "handshake"] {
            field.selectedEntry = CommandBarEntry(id: "emoji.🤝", title: "🤝", subtitle: "",
                                                   icon: .symbol("hand"), matchTitle: name, run: { _ in })
            field.completeSelection()
            suite.expect(field.query == ":" + name && field.completedQuery == field.query
                         && field.queryBeforeCompletion == ":ha",
                         "successive Tab completions retain the initial emoji search")
        }
    }
}
