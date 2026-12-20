// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitCatalogRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Habits = CommandBarQueryHabits
        var cache = Habits.PreparationCache()
        let query = Habits.prepare("abc", key: Data(repeating: 1, count: 32), cache: &cache,
                                   digest: { prefix, _ in prefix })
        var history: Habits.Store = ["a": ["row": .init(count: 2, lastUsed: 50)],
                                     "abc": ["row": .init(count: 1, lastUsed: 50)]]
        func score(_ id: String) -> Int {
            Habits.boost(for: id, preparedQuery: query, store: history, now: 50)
        }
        suite.expect(score("row") == 126 && score("missing") == 0,
                     "the strongest recorded prefix wins across gaps without adding scores")
        history["ab"] = ["row": .init(count: 12, lastUsed: 50)]
        suite.expect(score("row") == 720, "a saturated middle prefix caps the result")
    }
}
