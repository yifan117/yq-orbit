// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for the Mac launcher refactor.
// Modified by YQ Software Solutions on 2026-12-20.

import CryptoKit
import Foundation

enum CommandBarExtras {
    /// What the Mac itself can be told to do. Everything below sleep asks
    /// first, in the bar, because losing unsaved work to a search field would
    /// be unforgivable.
    enum PowerAction: String, CaseIterable {
        case sleep, restart, shutDown, logOut

        var symbolName: String {
            switch self {
            case .sleep: return "moon.zzz"
            case .restart: return "arrow.clockwise.circle"
            case .shutDown: return "power"
            case .logOut: return "rectangle.portrait.and.arrow.right"
            }
        }

        /// Sleep is instant and harmless; the rest close everything, so they
        /// are confirmed on the row before anything happens.
        var needsConfirmation: Bool { self != .sleep }

        /// Without "with state saving preference", System Events always saves
        /// state, so windows reopen after login even when the person turned
        /// "Reopen windows when logging back in" off (see SystemEvents.sdef).
        /// "log out" takes no such parameter.
        var appleScript: String? {
            switch self {
            case .sleep: return nil
            case .restart: return "tell application \"System Events\" to restart with state saving preference"
            case .shutDown: return "tell application \"System Events\" to shut down with state saving preference"
            case .logOut: return "tell application \"System Events\" to log out"
            }
        }
    }
}

enum CommandBarClipboardAccess {
    static func canUseHistory(captureEnabled: Bool, hasSavedItems: Bool) -> Bool {
        captureEnabled || hasSavedItems
    }
}

enum CommandBarMenuPath {
    /// The trail to a menu command, from the app name down. Every Mac app
    /// carries a menu named after itself, which made those rows read
    /// "Notes \u{203A} Notes", so a name is never repeated right after itself.
    static func crumb(appName: String, path: [String]) -> String {
        ([appName] + path).reduce(into: [String]()) { trail, name in
            guard !name.isEmpty, trail.last != name else { return }
            trail.append(name)
        }.joined(separator: " \u{203A} ")
    }
}

/// What an empty field shows. Pure, because the ranking, the panel and the
/// tests all need the same answer.
enum CommandBarHome {
    /// Whether an empty field still draws the browse list and its chips. A
    /// category is an explicit drill-in and always shows its rows; a peek is
    /// the person asking for the list anyway.
    static func showsBrowseList(compact: Bool, hasCategory: Bool, isPeeking: Bool) -> Bool {
        hasCategory || isPeeking || !compact
    }

    /// Whether the panel is the field alone, with no divider, list or footer.
    static func isCollapsed(compact: Bool,
                            query: String,
                            hasCategory: Bool,
                            isPeeking: Bool) -> Bool {
        guard compact, !hasCategory, !isPeeking else { return false }
        return query.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// The emoji grid key's state across the syncs that keep it in line with the
/// person's choices. A sync that finds a combination macOS answers without the
/// take-over it needs puts the key down and writes the toggle off; the reason
/// outlives the sync that the toggle's own change causes, so Settings can still
/// say why. Arming the key again, or the person changing or acknowledging the
/// setting, is what retires it.
struct CommandBarEmojiShortcutState: Equatable {
    enum Resolution: Equatable {
        /// The key claims its combination.
        case armed
        /// Nothing is asking for the key: the feature, the emoji source or the
        /// person's toggle is off.
        case off
        /// macOS answers the combination and its take-over was never agreed:
        /// the key stays down and the toggle is written off.
        case switchedOffForTakeOver
    }

    /// True while Settings has a reason to show. Sticky across a sync that
    /// only observes the toggle already off.
    private(set) var switchedOff = false

    mutating func resolve(wanted: Bool, sourceEnabled: Bool, available: Bool,
                          mayArm: Bool) -> Resolution {
        guard available, sourceEnabled, wanted else { return .off }
        guard mayArm else {
            switchedOff = true
            return .switchedOffForTakeOver
        }
        switchedOff = false
        return .armed
    }

    /// The person changed the key or acknowledged the reason: retire it. A sync
    /// that finds the key still unable to arm states it again.
    mutating func acknowledge() {
        switchedOff = false
    }
}

/// Whether a key that opens the bar or its grid is already registered, so the
/// panel has to exist before the first press: a press that arrives first must
/// find a field, not build one while its own keys go to the app in front. App
/// shortcuts launch without the panel and are not part of this.
enum CommandBarPanelPreparation {
    static func needsPanel(fieldKeyIsLive: Bool, gridKeyIsLive: Bool,
                           promptRowKeyIsLive: Bool) -> Bool {
        fieldKeyIsLive || gridKeyIsLive || promptRowKeyIsLive
    }
}

/// The bar can be visible before home has finished preparing, but only the
/// presentation that asked for that work may receive it.
struct CommandBarPresentationLifecycle {
    enum Surface: Equatable {
        case hidden
        case loadingHome(UUID)
        case home(UUID)
    }

    private(set) var surface: Surface = .hidden

    var isLoadingHome: Bool { surface.isLoadingHome }

    mutating func beginHome(_ id: UUID) {
        surface = .loadingHome(id)
    }

    mutating func hide() {
        surface = .hidden
    }

    func acceptsHomeHydration(_ id: UUID, isVisible: Bool) -> Bool {
        isVisible && surface == .loadingHome(id)
    }

    func acceptsHomeUpdates(_ id: UUID, isVisible: Bool) -> Bool {
        isVisible && surface == .home(id)
    }

    /// A shared cache is useful to whichever Home is current when its work
    /// finishes, even when another presentation started that work. A hidden
    /// panel still rejects the accompanying UI refresh.
    func acceptsSharedCacheCompletion(startedBy _: UUID,
                                      currentID: UUID,
                                      isVisible: Bool) -> Bool {
        acceptsHomeUpdates(currentID, isVisible: isVisible)
    }

    @discardableResult
    mutating func completeHomeHydration(_ id: UUID, isVisible: Bool) -> Bool {
        guard acceptsHomeHydration(id, isVisible: isVisible) else { return false }
        surface = .home(id)
        return true
    }

}

/// A shortcut that needs the panel waits for Home's deferred hydration before
/// it enters confirmation, argument or setup mode. Its presentation id keeps
/// a close or newer opening from running yesterday's request.
struct CommandBarDeferredRowShortcut {
    private var pending: (presentationID: UUID, stableKey: String)?

    mutating func schedule(_ stableKey: String, for presentationID: UUID) {
        pending = (presentationID, stableKey)
    }

    mutating func cancel() {
        pending = nil
    }

    func key(for presentationID: UUID) -> String? {
        pending?.presentationID == presentationID ? pending?.stableKey : nil
    }

    mutating func take(for presentationID: UUID) -> String? {
        guard pending?.presentationID == presentationID else { return nil }
        defer { pending = nil }
        return pending?.stableKey
    }
}

private extension CommandBarPresentationLifecycle.Surface {
    var isLoadingHome: Bool {
        if case .loadingHome = self { return true }
        return false
    }
}

/// One searchable row offered to the command bar's ranking pass. `boost`
/// carries whatever the caller wants to privilege (usage, pinning) so the
/// ranking itself stays a pure function of text.
struct CommandBarCandidate {
    let index: Int
    /// Already folded, so a long list is not re-folded on every keystroke.
    let normalizedTitle: String
    let normalizedKeywords: String
    /// A deliberate preference, such as an alias or learned query choice,
    /// leads ordinary textual matches.
    let priority: Int
    let boost: Int

    init(index: Int,
         title: String,
         keywords: String = "",
         priority: Int = 0,
         boost: Int = 0) {
        self.init(index: index,
                  normalizedTitle: CommandBarSearch.normalized(title),
                  normalizedKeywords: CommandBarSearch.normalized(keywords),
                  priority: priority,
                  boost: boost)
    }

    init(index: Int,
         normalizedTitle: String,
         normalizedKeywords: String,
         priority: Int = 0,
         boost: Int = 0) {
        self.index = index
        self.normalizedTitle = normalizedTitle
        self.normalizedKeywords = normalizedKeywords
        self.priority = priority
        self.boost = boost
    }
}

/// Pure text matching and ranking for the command bar. The shape follows the
/// clipboard search (fold, tokenize, score, stable ties) so both searches feel
/// like the same app, but typing mistakes must not break this one: a token
/// also matches as an in-order subsequence of a word ("brlho" finds "brilho")
/// and, as a last resort, within one edit of a word ("birlho" too).
enum CommandBarSearch {
    /// A leading colon scopes the global search to emoji. The marker is not
    /// part of the text being matched, so `:fire` finds the same emoji as
    /// `fire` inside the Emoji category.
    static func emojiQuery(from query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(":") else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    /// Case, accent and width differences never matter. Folded without a
    /// locale on purpose: Turkish lowercases a capital I to a dotless one, so
    /// a locale-aware fold would stop "insta" from finding a title that begins
    /// with that letter on a Mac set to Turkish.
    static func normalized(_ value: String) -> String {
        let folded = strippingInvisibles(value)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: nil)
            .lowercased()
        // Splitting on any whitespace — not just the ASCII space — treats the
        // full-width space (U+3000) that some input methods produce the same
        // as the half-width one, so "bd　123" folds like "bd 123".
        return folded.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Drops the characters that take up no space and that nobody can type:
    /// direction marks, zero-width joiners, soft hyphens. At least one widely
    /// installed app carries a left-to-right mark in front of its name, and a
    /// single invisible character was enough to stop the app from being an
    /// exact match for its own name and sink it below everything else.
    static func strippingInvisibles(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: isInvisible) else { return value }
        return String(String.UnicodeScalarView(value.unicodeScalars.filter { !isInvisible($0) }))
    }

    /// Every format character sits above this point, so plain text never pays
    /// for the lookup.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value >= 0x00AD && scalar.properties.generalCategory == .format
    }

    /// The Latin spellings an ideographic title also answers to. The pinyin
    /// comes back run together, the way it is typed, plus its initials. A
    /// title without a Han character gets nothing because romanizing it would
    /// only repeat the title.
    static func pinyinKeywords(_ title: String) -> String {
        let romanized = NSMutableString(string: title)
        guard CFStringTransform(romanized, nil, kCFStringTransformMandarinLatin, false),
              romanized as String != title else { return "" }
        CFStringTransform(romanized, nil, kCFStringTransformStripDiacritics, false)
        var spelling = ""
        var initials = ""
        for part in (romanized as String).split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            let word = part.lowercased()
            spelling += word
            if let initial = word.first { initials.append(initial) }
        }
        return spelling == initials ? spelling : spelling + " " + initials
    }

    static func applicationKeywords(title: String,
                                    diskName: String,
                                    alternateNames: [String]) -> String {
        var names = alternateNames
        if !diskName.isEmpty, normalized(diskName) != normalized(title) {
            names.append(diskName)
        }
        let pinyin = pinyinKeywords(title)
        if !pinyin.isEmpty { names.append(pinyin) }
        return names.joined(separator: " ")
    }

    /// Whether the query names the verb of a format like "Quit %@". Used to
    /// keep a heavy, rare command out of the list until it is asked for, in
    /// every language: the verb is whatever the format says around the name,
    /// and languages written without spaces match by containment.
    static func matchesVerb(_ query: String, in formats: [String]) -> Bool {
        let text = normalized(query)
        for format in formats {
            if containsVerb(text, format: format) { return true }
            // Some translations attach one or both ends directly to the app name.
            let sides = format.components(separatedBy: "%@")
            guard sides.count == 2 else { continue }
            let start = normalized(sides[0])
            let end = normalized(sides[1])
            if !(start.isEmpty && end.isEmpty), text.hasPrefix(start), text.hasSuffix(end) { return true }
        }
        return false
    }

    static func matchesVerb(_ query: String, in format: String) -> Bool {
        containsVerb(normalized(query), format: format)
    }

    private static func containsVerb(_ text: String, format: String) -> Bool {
        let words = normalized(format.replacingOccurrences(of: "%@", with: " "))
            .trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return false }
        let parts = words.split(separator: " ")
        return text.split(separator: " ").contains { token in
            guard token.count >= 2 else { return false }
            if words.contains(String(token)) { return true }
            return parts.contains { token.hasPrefix($0) || $0.hasPrefix(token) }
        }
    }

    /// Where a color typed on its own goes in the list. It leads, unless a row
    /// already there spells what was typed: "#1234" is also an issue number
    /// and "#cafe" a channel someone copied, and Return must still reach
    /// those. The swatch then sits right under the first row.
    static func colorPreviewIndex(rowTitles: [String], query: String) -> Int {
        let typed = normalized(query)
        guard !typed.isEmpty else { return 0 }
        return rowTitles.contains { normalized($0).contains(typed) } ? 1 : 0
    }

    static func matches(title: String, keywords: String = "", query: String) -> Bool {
        score(title: title, keywords: keywords, query: query) != nil
    }

    /// Nil when the query does not match; otherwise a comparable score.
    /// Whole-query hits on the title dominate, then per-token quality
    /// (whole word > word prefix > substring > subsequence > one typo).
    static func score(title: String, keywords: String = "", query: String) -> Int? {
        score(normalizedTitle: normalized(title),
              normalizedKeywords: normalized(keywords),
              normalizedQuery: normalized(query))
    }

    /// The scoring itself, over text that is already folded. Everything the
    /// bar ranks per keystroke comes through here.
    static func score(normalizedTitle: String,
                      normalizedKeywords: String,
                      normalizedQuery: String) -> Int? {
        Query(normalizedQuery).score(title: normalizedTitle, keywords: normalizedKeywords)?.total
    }

    // The tier and bonus describe the same literal hit. Keep them together
    // so learning can reorder peers without promoting a weaker match.
    private enum Hit: Int {
        case indirect = 0, keyword = 350, contains = 700, prefix = 900, exact = 1200

        init(_ query: String, title: String, keywords: String) {
            if query == title { self = .exact }
            else if title.hasPrefix(query) { self = .prefix }
            else if title.contains(query) { self = .contains }
            else if !keywords.isEmpty && keywords.contains(query) { self = .keyword }
            else { self = .indirect }
        }
    }

    private struct Query {
        let phrase: String
        let parts: [Token]

        init(_ phrase: String) {
            self.phrase = phrase
            parts = phrase.split(separator: " ").map(Token.init)
        }

        func score(title: String, keywords: String) -> (hit: Hit, total: Int)? {
            guard !phrase.isEmpty else { return nil }
            let content = keywords.isEmpty ? title : title + " " + keywords
            let ascii = content.utf8.allSatisfy { $0 < 128 }
            let words = content.split(separator: " ")
            var points = 0
            for part in parts {
                guard let value = part.points(in: content, words: words, ascii: ascii) else { return nil }
                points += value
            }
            let hit = Hit(phrase, title: title, keywords: keywords)
            return (hit, points + hit.rawValue)
        }
    }

    private struct Token {
        let value: String
        let bytes: [UInt8]?
        let length: Int
        let allowsTypos: Bool

        init(_ part: Substring) {
            value = String(part)
            bytes = part.utf8.allSatisfy { $0 < 128 } ? Array(part.utf8) : nil
            length = part.count
            allowsTypos = length >= 3 && !part.allSatisfy(\.isNumber)
        }

        func points(in content: String, words: [Substring], ascii: Bool) -> Int? {
            if ascii, let bytes {
                return evaluate(bytes, words: words.lazy.map(\.utf8)) {
                    let view = content.utf8
                    return view.withContiguousStorageIfAvailable { buffer in
                        buffer.indices.contains { i in
                            buffer[i] == bytes[0] && buffer[i...].starts(with: bytes)
                        }
                    } ?? view.indices.contains { view[$0...].starts(with: bytes) }
                }
            }
            return evaluate(value, words: words) { content.contains(value) }
        }

        private func evaluate<N: Collection, W: Collection>(
            _ needle: N, words: W, contains: () -> Bool
        ) -> Int? where W.Element: Collection, W.Element.Element == N.Element, N.Element: Equatable {
            var prefix = false
            for word in words where word.starts(with: needle) {
                if word.elementsEqual(needle) { return 140 }
                prefix = true
            }
            if prefix { return 80 }
            if contains() { return 44 }
            guard allowsTypos else { return nil }
            if words.contains(where: { $0.count >= length && follows(needle, in: $0) }) { return 24 }
            let pattern = Array(needle)
            let tolerance = length == 3 ? 0 : 1
            for word in words where abs(word.count - length) <= tolerance {
                if editMatches(pattern, Array(word), swapOnly: length == 3) { return 16 }
            }
            return nil
        }
    }

    static func rankedIndexes(candidates: [CommandBarCandidate], matching query: String) -> [Int] {
        let request = Query(normalized(query))
        guard !request.phrase.isEmpty else { return [] }
        var matches: [(index: Int, rank: (Int, Int, Int))] = []
        for row in candidates {
            if let match = request.score(title: row.normalizedTitle, keywords: row.normalizedKeywords) {
                matches.append((row.index, (row.priority, match.hit.rawValue, match.total + row.boost)))
            }
        }
        // Swift's stable sort preserves catalogue order for equal ranks.
        return matches.sorted { $0.rank > $1.rank }.map(\.index)
    }

    /// A feature's own rows keep one order whatever their titles score: its
    /// main command, then its presets, then its Settings page. Ranked by title
    /// alone, the page named exactly like the feature led, the presets that
    /// start with its name came next, and the switch the person came for was
    /// last. The rows trade places among the slots they already hold, so
    /// nothing else moves, and a row chosen on purpose, by a name or a habit,
    /// keeps its place while the rest still keep their order around it.
    /// A feature's generated switch counts as its main command, and a page
    /// of its own, named as the feature is, as its Settings page.
    /// `id` and `priority` read a candidate by its index.
    static func featureOrdered(_ ranked: [Int], id: (Int) -> String, priority: (Int) -> Int) -> [Int] {
        struct Slots {
            var indices: [Int] = []
            var commands: [Int] = []
            var presets: [Int] = []
            var pages: [Int] = []
        }

        var groups: [Substring: Slots] = [:]
        for (slot, row) in ranked.enumerated() where priority(row) == 0 {
            let identifier = id(row)
            guard let separator = identifier.firstIndex(of: ".") else { continue }
            let tail = identifier[identifier.index(after: separator)...]
            let feature: Substring
            let bucket: WritableKeyPath<Slots, [Int]>
            switch identifier[..<separator] {
            case "settings":
                if tail.hasPrefix("feature.") {
                    feature = tail.dropFirst("feature.".count)
                } else {
                    guard !tail.contains(".") else { continue }
                    feature = tail
                }
                bucket = \.pages
            case "action":
                feature = tail.prefix { $0 != "." }
                bucket = feature.endIndex == tail.endIndex ? \.commands : \.presets
            case "toggle":
                feature = tail.split(separator: ".", maxSplits: 1).first ?? tail
                bucket = \.commands
            default: continue
            }
            groups[feature, default: Slots()].indices.append(slot)
            groups[feature, default: Slots()][keyPath: bucket].append(row)
        }

        var output = ranked
        for group in groups.values where group.indices.count > 1 {
            for (index, row) in zip(group.indices, group.commands + group.presets + group.pages) {
                output[index] = row
            }
        }
        return output
    }

    static func firstOccurrences(of ids: [String]) -> [Int] {
        var seen = Set<String>()
        return ids.indices.filter { seen.insert(ids[$0]).inserted }
    }

    /// Character positions of the title the query literally matched, so the
    /// row can show WHY it is there. Only literal hits are marked: a fuzzy
    /// rescue has no honest range to point at, and highlighting a guess reads
    /// worse than highlighting nothing.
    static func highlightOffsets(title: String, query: String) -> Set<Int> {
        let folded = foldedCharacters(title)
        var result = Set<Int>()
        for part in normalized(query).split(separator: " ") {
            var fallback: Int?
            for i in folded.indices where folded[i] == part.first && folded[i...].starts(with: part) {
                if i == 0 || folded[i - 1] == " " {
                    fallback = i
                    break
                }
                if fallback == nil { fallback = i }
            }
            if let start = fallback { result.formUnion(start..<(start + part.count)) }
        }
        return result
    }

    private static func foldedCharacters(_ value: String) -> [Character] {
        value.map {
            String($0).folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                               locale: nil).first ?? $0
        }
    }

    static func isSubsequence(_ needle: String, of word: String) -> Bool {
        follows(needle, in: word)
    }

    private static func follows<N: Sequence, W: Sequence>(_ needle: N, in word: W) -> Bool
    where N.Element == W.Element, N.Element: Equatable {
        var remaining = word.makeIterator()
        for target in needle {
            while true {
                guard let next = remaining.next() else { return false }
                if next == target { break }
            }
        }
        return true
    }

    static func isAdjacentTransposition(_ first: String, _ second: String) -> Bool {
        editMatches(Array(first), Array(second), swapOnly: true)
    }

    static func withinOneEdit(_ first: String, _ second: String) -> Bool {
        editMatches(Array(first), Array(second), swapOnly: false)
    }

    // Remove the common prefix. Exactly one operation must then account
    // for the whole remaining difference, including the end of either word.
    private static func editMatches<T: Equatable>(_ a: [T], _ b: [T], swapOnly: Bool) -> Bool {
        let delta = a.count - b.count
        guard abs(delta) <= (swapOnly ? 0 : 1) else { return false }
        let common = min(a.count, b.count)
        var i = 0
        while i < common && a[i] == b[i] { i += 1 }
        if i == common { return !swapOnly }
        if delta != 0 {
            return a[(i + max(delta, 0))...].elementsEqual(b[(i + max(-delta, 0))...])
        }
        if !swapOnly && a[(i + 1)...].elementsEqual(b[(i + 1)...]) { return true }
        return i + 1 < common && a[i] == b[i + 1] && b[i] == a[i + 1]
            && a[(i + 2)...].elementsEqual(b[(i + 2)...])
    }
}

/// The small text jobs the bar offers for whatever is selected. Pure, so what
/// a word is and where a preview cuts are pinned by tests instead of being
/// decided again in each caller.
enum CommandBarText {
    /// Words the way a person counts them: runs of anything that is not a
    /// space. Scripts written without spaces (Chinese, Japanese) have no word
    /// gaps to count, so there the character count is the honest answer.
    static func wordCount(_ text: String) -> Int {
        let words = text.split(whereSeparator: \.isWhitespace).count
        return words
    }

    static func characterCount(_ text: String) -> Int {
        text.count
    }

    /// A one-line stand-in for the selection, for the heading that says what
    /// the bar is about to act on. Newlines become spaces so a paragraph does
    /// not take the heading apart.
    static func preview(_ text: String, limit: Int = 44) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Whether changing the case of this text would change anything at all.
    /// A row that visibly does nothing is worse than no row.
    static func changesCase(_ text: String, to transform: (String) -> String) -> Bool {
        transform(text) != text
    }
}

/// The split of "brilho 40" into the verb and its value. Only a trailing bare
/// number counts, and only after some text: a number alone is a search, not a
/// command.
struct CommandBarNumberSplit: Equatable {
    let text: String
    let number: Int?
}

extension CommandBarSearch {
    static func splitTrailingNumber(_ query: String) -> CommandBarNumberSplit {
        var parts = query.split(separator: " ")
        if parts.count > 1, let last = parts.popLast(), let value = unsignedValue(last) {
            return .init(text: parts.joined(separator: " "), number: value)
        }
        return .init(text: query.trimmingCharacters(in: .whitespaces), number: nil)
    }

    private static func unsignedValue(_ token: Substring, limit: Int = .max) -> Int? {
        let number = token.last == "%" ? token.dropLast() : token
        guard number.count <= limit, number.allSatisfy(\.isNumber) else { return nil }
        return Int(number)
    }

    /// The value typed while the bar asks for a number in place. Accepts an
    /// optional %, rejects everything else, clamps into the command's range.
    static func argumentValue(_ text: String, in range: ClosedRange<Int>) -> Int? {
        let token = text.trimmingCharacters(in: .whitespaces)
        return unsignedValue(token[...], limit: 4).map { max(range.lowerBound, min($0, range.upperBound)) }
    }
}

/// How often and how recently one command ran. Query habits reuse it behind
/// keyed digests; the typed query itself is never written anywhere.
struct CommandBarUse: Codable, Equatable {
    var count: Int
    var lastUsed: Double
}

/// Usage bookkeeping behind "the order privileges what the person uses most".
enum CommandBarUsage {
    static let storedIDLimit = 200

    static func decode(_ raw: String?) -> [String: CommandBarUse] {
        guard let raw, let data = raw.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: CommandBarUse].self, from: data)
        else { return [:] }
        return map
    }

    static func encode(_ usage: [String: CommandBarUse]) -> String? {
        guard let data = try? JSONEncoder().encode(usage) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The map after one more run of `id`. Oldest ids fall off past the cap so
    /// the store never grows with the years.
    static func recording(_ usage: [String: CommandBarUse], id: String, now: Double) -> [String: CommandBarUse] {
        var result = usage
        increment(&result, id: id, now: now, limit: storedIDLimit)
        return result
    }

    fileprivate static func increment(_ usage: inout [String: CommandBarUse], id: String,
                                      now: Double, limit: Int) {
        let previous = usage[id]?.count ?? 0
        usage[id] = .init(count: min(previous, 998) + 1, lastUsed: now)
        trim(&usage, to: limit, timestamp: \.lastUsed)
    }

    fileprivate static func trim<Value>(_ items: inout [String: Value], to limit: Int,
                                        timestamp: (Value) -> Double) {
        let count = items.count - limit
        guard count > 0 else { return }
        let ages = items.map { (key: $0.key, stamp: timestamp($0.value)) }
        for entry in ages.sorted(by: { $0.stamp < $1.stamp }).prefix(count) {
            items[entry.key] = nil
        }
    }

    /// The ranking boost habit earns. Capped well below a literal text hit so
    /// what the person actually typed always beats what they usually run.
    static func boost(for use: CommandBarUse?, now: Double) -> Int {
        guard let use, use.count > 0 else { return 0 }
        let age = max(0, now - use.lastUsed)
        let weight: Int
        switch age {
        case ..<(2 * 3600): weight = 12
        case ..<(48 * 3600): weight = 8
        case ..<(14 * 86400): weight = 5
        default: weight = 2
        }
        return min(use.count, 40) * weight
    }

    /// What an empty bar offers: the most used commands first, then a few
    /// curated ones worth discovering, never more than `limit`.
    static func suggestionIDs(usage: [String: CommandBarUse],
                              available: [String],
                              curated: [String],
                              limit: Int) -> [String] {
        var remaining = Set(available)
        let history = usage.filter { remaining.contains($0.key) && $0.value.count > 0 }
        var result = history.sorted { preferred($0.value, to: $1.value) }.prefix(limit).map(\.key)
        remaining.subtract(result)
        for item in curated {
            if result.count == limit { break }
            if remaining.remove(item) != nil { result.append(item) }
        }
        return result
    }

    private static func preferred(_ a: CommandBarUse, to b: CommandBarUse) -> Bool {
        (a.count, a.lastUsed) > (b.count, b.lastUsed)
    }

    /// Empty category browsers keep their useful catalog order until the
    /// person chooses something. Used rows then lead by frequency and recency,
    /// while unseen rows retain their original relative order.
    static func categoryIDs(usage: [String: CommandBarUse],
                            available: [String]) -> [String] {
        var used: [(id: String, use: CommandBarUse)] = []
        var unseen: [String] = []
        for id in available {
            if let item = usage[id], item.count > 0 {
                used.append((id, item))
            } else {
                unseen.append(id)
            }
        }
        return used.sorted { preferred($0.use, to: $1.use) }.map(\.id) + unseen
    }
}

/// Which result won after a typed query. Only bounded, keyed query digests and
/// row identities are saved locally; the typed query is never stored verbatim.
enum CommandBarQueryHabits {
    typealias Store = [String: [String: CommandBarUse]]

    struct PreparedQuery {
        fileprivate let keys: [(digest: String, specificity: Int)]
        var keyCount: Int { keys.count }
        var isEmpty: Bool { keys.isEmpty }
    }

    /// The active field's keyed prefixes. Typing one more character should
    /// hash that character's prefix, not every prefix the field already had.
    struct PreparationCache {
        fileprivate var normalizedQuery = ""
        fileprivate var key: Data?
        fileprivate var prepared = PreparedQuery(keys: [])

        mutating func reset() {
            normalizedQuery = ""
            key = nil
            prepared = PreparedQuery(keys: [])
        }
    }

    static let storedQueryLimit = 320
    private static let resultLimit = 4

    static func decode(_ raw: String?) -> Store {
        guard let raw, let data = raw.data(using: .utf8),
              let store = try? JSONDecoder().decode(Store.self, from: data)
        else { return [:] }
        return store
    }

    static func encode(_ store: Store) -> String? {
        guard let data = try? JSONEncoder().encode(store) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func recording(_ store: Store,
                          preparedQuery: PreparedQuery,
                          resultID: String,
                          now: Double) -> Store {
        var result = store
        for (digest, _) in preparedQuery.keys {
            CommandBarUsage.increment(&result[digest, default: [:]], id: resultID, now: now, limit: resultLimit)
        }
        CommandBarUsage.trim(&result, to: storedQueryLimit, timestamp: latestUse)
        return result
    }

    static func boost(for resultID: String,
                      preparedQuery: PreparedQuery,
                      store: Store,
                      now: Double) -> Int {
        let ceiling = 720
        var best = 0
        for (digest, specificity) in preparedQuery.keys {
            guard let use = store[digest]?[resultID] else { continue }
            let score = 5 * CommandBarUsage.boost(for: use, now: now) + 6 * specificity
            if score >= ceiling { return ceiling }
            best = max(best, score)
        }
        return best
    }

    static func removing(resultID: String, from store: Store) -> Store {
        store.reduce(into: Store()) { result, entry in
            var choices = entry.value
            choices.removeValue(forKey: resultID)
            if !choices.isEmpty { result[entry.key] = choices }
        }
    }

    /// Injectable so storage and ranking stay deterministic in tests without
    /// touching the person's preferences.
    static func prepare(_ query: String, key: Data) -> PreparedQuery {
        var cache = PreparationCache()
        return prepare(query, key: key, cache: &cache)
    }

    /// Injectable digest work gives the tests a stable operation count instead
    /// of asking shared CI hardware to meet a wall-clock threshold.
    static func prepare(_ query: String,
                        key: Data?,
                        cache: inout PreparationCache,
                        digest: (String, Data) -> String = digest) -> PreparedQuery {
        guard let key, key.count == 32 else {
            cache.reset()
            return cache.prepared
        }
        let value = String(CommandBarSearch.normalized(query).prefix(24))
        let previous = cache.normalizedQuery
        if key == cache.key && previous == value { return cache.prepared }
        let available = cache.key == key && (value.hasPrefix(previous) || previous.hasPrefix(value))
        var keys = available ? Array(cache.prepared.keys.prefix(value.count)) : []
        var cursor = value.index(value.startIndex, offsetBy: keys.count)
        while cursor < value.endIndex {
            value.formIndex(after: &cursor)
            keys.append((digest(String(value[..<cursor]), key), keys.count + 1))
        }
        cache = PreparationCache(normalizedQuery: value, key: key, prepared: PreparedQuery(keys: keys))
        return cache.prepared
    }

    private static func digest(_ prefix: String, key: Data) -> String {
        HMAC<SHA256>.authenticationCode(
            for: Data(prefix.utf8), using: SymmetricKey(data: key))
            .prefix(12)
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func latestUse(in choices: [String: CommandBarUse]) -> Double {
        choices.values.map(\.lastUsed).max() ?? 0
    }

}

/// Decoded query choices, kept in memory while ranking and saved on changes.
struct CommandBarQueryHabitStoreCache {
    private(set) var store: CommandBarQueryHabits.Store = [:]

    mutating func reload(_ raw: String?,
                         decode: (String?) -> CommandBarQueryHabits.Store =
                            CommandBarQueryHabits.decode) {
        store = decode(raw)
    }

    mutating func record(preparedQuery: CommandBarQueryHabits.PreparedQuery,
                         resultID: String,
                         now: Double) {
        store = CommandBarQueryHabits.recording(
            store, preparedQuery: preparedQuery, resultID: resultID, now: now)
    }

    mutating func remove(resultID: String) {
        store = CommandBarQueryHabits.removing(resultID: resultID, from: store)
    }

    mutating func forgetAll() {
        store = [:]
    }
}

enum CommandBarLearning {
    /// Keep one random key on this Mac so saved query digests mean the same
    /// thing after a relaunch. A missing or damaged key invalidates old digests.
    static func installationKey(in defaults: UserDefaults = .standard) -> Data {
        if let raw = defaults.string(forKey: DefaultsKey.commandBarQueryHabitKey),
           let key = Data(base64Encoded: raw), key.count == 32 {
            return key
        }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        defaults.removeObject(forKey: DefaultsKey.commandBarQueryHabits)
        defaults.set(key.base64EncodedString(), forKey: DefaultsKey.commandBarQueryHabitKey)
        return key
    }

    static func forgetAll(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: DefaultsKey.commandBarUsage)
        defaults.removeObject(forKey: DefaultsKey.commandBarQueryHabits)
    }
}

enum CommandBarCompletion {
    static func completedQuery(current: String, title: String, matchTitle: String?) -> String {
        CommandBarSearch.emojiQuery(from: current) != nil
            ? ":" + (matchTitle ?? title)
            : (matchTitle ?? title)
    }

    static func queryForLearning(current: String, beforeCompletion: String?) -> String {
        beforeCompletion ?? current
    }

    static func retainedOriginal(_ original: String?,
                                 completedValue: String?,
                                 afterChangingTo value: String) -> String? {
        value == completedValue ? original : nil
    }
}

enum CommandBarAppSort {
    enum Column { case name, alias, shortcut, pinned }

    static func sorted<Item>(_ items: [Item], by column: Column, ascending: Bool,
                             title: (Item) -> String, key: (Item) -> String,
                             aliases: [String: String], shortcuts: [String: GlobalShortcut],
                             pins: Set<String>) -> [Item] {
        // Snapshot the selected field once per app. Empty cells always trail
        // populated cells, and equal fields always use ascending display names.
        let rows = items.map { item -> (item: Item, name: String, value: String?, pinned: Bool) in
            let name = title(item)
            switch column {
            case .name: return (item, name, name, false)
            case .alias:
                let alias = aliases[key(item)]
                return (item, name, alias?.isEmpty == true ? nil : alias, false)
            case .shortcut: return (item, name, shortcuts[key(item)]?.displayString, false)
            case .pinned: return (item, name, nil, pins.contains(key(item)))
            }
        }
        return rows.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned == ascending }
            if let left = a.value, let right = b.value {
                let comparison = left.localizedStandardCompare(right)
                if comparison != .orderedSame {
                    return comparison == (ascending ? .orderedAscending : .orderedDescending)
                }
            } else if (a.value == nil) != (b.value == nil) {
                return a.value != nil
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }.map(\.item)
    }
}
