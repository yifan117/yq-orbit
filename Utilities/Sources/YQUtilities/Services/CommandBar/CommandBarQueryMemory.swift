// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for the Mac launcher refactor.
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation

/// What the bar noticed about this session: which row was chosen after which
/// few letters, so typing those letters again lands on it.
///
/// Ranking by habit alone cannot answer this. Someone who opens one app all
/// day can still walk past it after typing part of its name, because the habit
/// is attached to the row and not to what they typed to reach it.
///
/// This small tie-breaker lives in memory. The stronger query habit ranking
/// separately saves keyed digests, never the typed text, across app launches.
///
/// Pure, so what a prefix is and what one is worth are pinned by tests.
struct CommandBarQueryMemory: Equatable {
    /// Enough prefixes for a session's worth of typing, few enough that the
    /// map never becomes something to think about.
    static let queryLimit = 60
    /// Two rows can honestly compete for the same letters. More than a handful
    /// is not a memory, it is a list of everything.
    static let idsPerQuery = 4
    /// Past this, what was typed is a whole word and the ranking already knows
    /// what to do with it.
    static let longestPrefix = 12

    /// What one remembered choice is worth, at most.
    ///
    /// Deliberately only a tie-breaker. What the bar noticed can reorder rows
    /// that match equally well, but cannot turn a weaker keyword match into a
    /// better answer. A memory that could do that would make the list feel
    /// stuck, which is the classic way learned ranking goes wrong.
    static let maximumBoost = 3

    private struct Pick: Equatable {
        var count: Int
        /// When it was last chosen, counted in choices rather than seconds:
        /// the memory only has to order its own entries, and a clock would
        /// make the rules untestable for nothing.
        var step: Int
    }

    private var picks: [String: [String: Pick]] = [:]

    init() {}

    /// Every leading piece of what was typed, so choosing a row after three
    /// letters also answers the first one and two. Folded the same way the
    /// ranking folds, so memory and search agree about accents and case.
    static func prefixes(of query: String) -> [String] {
        let text = CommandBarSearch.normalized(query).prefix(longestPrefix)
        var growing = ""
        var results: [String] = []
        for character in text {
            growing.append(character)
            let prefix = growing.trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty, results.last != prefix { results.append(prefix) }
        }
        return results
    }

    mutating func record(query: String, id: String, step: Int) {
        for queryKey in Self.prefixes(of: query) {
            var bucket = picks[queryKey] ?? [:]
            let score = bucket[id]?.count ?? 0
            bucket[id] = Pick(count: min(99, score + 1), step: step)
            // Each insertion can displace at most one choice.
            if bucket.count > Self.idsPerQuery, let victim = bucket.min(by: {
                ($0.value.count, $0.value.step) < ($1.value.count, $1.value.step)
            }) {
                bucket[victim.key] = nil
            }
            picks[queryKey] = bucket
        }
        guard picks.count > Self.queryLimit else { return }
        let dates = picks.map { (prefix: $0.key, last: $0.value.values.map(\.step).max() ?? 0) }
        for item in dates.sorted(by: { $0.last < $1.last }).dropLast(Self.queryLimit) {
            picks[item.prefix] = nil
        }
    }

    func boost(query: String, id: String) -> Int {
        boost(normalizedQuery: CommandBarSearch.normalized(query), id: id)
    }

    /// The same answer for letters the caller has already folded, so a pass
    /// over the pool folds the query once instead of once per row.
    func boost(normalizedQuery: String, id: String) -> Int {
        guard !normalizedQuery.isEmpty, let pick = picks[normalizedQuery]?[id] else { return 0 }
        return min(pick.count, 3) * (Self.maximumBoost / 3)
    }

    /// Forgets one row everywhere, for the person who asks the bar to stop
    /// putting it first.
    mutating func forget(id: String) {
        picks = picks.compactMapValues { choices in
            guard choices[id] != nil else { return choices }
            var remaining = choices
            remaining[id] = nil
            return remaining.isEmpty ? nil : remaining
        }
    }

    mutating func clear() {
        picks.removeAll()
    }

    var isEmpty: Bool { picks.isEmpty }
}
