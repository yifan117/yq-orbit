// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for the Mac launcher refactor.
// Copyright (C) 2026 YQ Software Solutions
// 22 December 2026. Session ranking rebuilt from observable search behaviour.

struct CommandBarQueryMemory: Equatable {
    static let longestPrefix = 12
    static let maximumBoost = 3
    static let idsPerQuery = 4
    static let queryLimit = 60

    private struct Choice: Equatable {
        let id: String
        let uses: Int
        let step: Int
    }

    // Each shortlist is strongest first. Its order also breaks ties between
    // otherwise equivalent results without relying on dictionary iteration.
    private var lists: [String: [Choice]] = [:]
    var isEmpty: Bool { lists.isEmpty }

    static func prefixes(of query: String) -> [String] {
        var result: [String] = []
        var partial = ""
        for character in CommandBarSearch.normalized(query).prefix(longestPrefix) {
            partial.append(character)
            if !character.isWhitespace { result.append(partial) }
        }
        return result
    }

    func boost(query: String, id: String) -> Int {
        boost(normalizedQuery: CommandBarSearch.normalized(query), id: id)
    }

    func boost(normalizedQuery: String, id: String) -> Int {
        guard let match = lists[normalizedQuery]?.first(where: { $0.id == id }) else { return 0 }
        return min(Self.maximumBoost, match.uses)
    }

    mutating func record(query: String, id: String, step: Int) {
        for prefix in Self.prefixes(of: query) {
            var choices = lists[prefix] ?? []
            var count = 0
            if let index = choices.firstIndex(where: { $0.id == id }) {
                count = choices.remove(at: index).uses
            }
            let update = Choice(id: id, uses: count + 1, step: step)
            let position = choices.firstIndex { ($0.uses, $0.step) < (update.uses, update.step) }
            choices.insert(update, at: position ?? choices.endIndex)
            lists[prefix] = Array(choices.prefix(Self.idsPerQuery))
        }
        if lists.count > Self.queryLimit {
            // Compute each prefix’s last surviving use once. Evict longer
            // completions first when several prefixes share a timestamp.
            let recency = lists.mapValues { $0.lazy.map(\.step).max() ?? Int.min }
            let oldest = recency.sorted { lhs, rhs in
                lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
            }
            for expired in oldest.prefix(lists.count - Self.queryLimit) {
                lists[expired.key] = nil
            }
        }
    }

    mutating func forget(id: String) {
        lists = lists.compactMapValues { candidates in
            let remaining = candidates.filter { $0.id != id }
            return remaining.isEmpty ? nil : remaining
        }
    }

    mutating func clear() { lists.removeAll() }
}
