// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for the Mac launcher refactor.

import Foundation

/// A place the person goes to often, saved by them and answering to a name of
/// their choosing: a site, a folder, a file, or a search that takes what they
/// type after the name.
///
/// This is the one thing a launcher cannot ship with, because it is different
/// for every person. Everything else the bar offers is discovered; this is
/// declared.
struct CommandBarLink: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        /// Anything with a scheme: a site, or a link another app answers to.
        case link
        /// A folder or a file on this Mac.
        case place
        /// A local executable, run with whatever follows the name as its one
        /// argument.
        case script

        var symbolName: String {
            switch self {
            case .link: return "link"
            case .place: return "folder"
            case .script: return "terminal"
            }
        }
    }

    var id = UUID()
    var name = ""
    var kind = Kind.link
    /// The destination, with placeholders still in it.
    var destination = ""
    /// Whether the bare name is enough to run a script, with nothing after it.
    ///
    /// Off unless the person says otherwise, because a script is run when
    /// typing pauses rather than when Return is pressed: a script that expects
    /// input would fire on nothing the moment its name finished being typed.
    /// Only the person who saved it knows whether it has anything to do with
    /// no input at all.
    var runsWithoutArgument = false

    /// Whether the script answers to its own global shortcut all by itself:
    /// it runs at once with no argument and nothing on screen, instead of
    /// opening the bar. Off unless the person says otherwise, because a
    /// script run this way shows its output nowhere — it is for scripts
    /// whose work is the effect, not the answer.
    var runsDirectly = false

    /// True when the destination waits for whatever is typed after the name,
    /// which is what turns a link into a search.
    var takesQuery: Bool {
        destination.contains(CommandBarLinkPlaceholder.query.token)
    }

    /// True for anything that reads whatever follows its name: every query
    /// link, and every script, which always takes its argument implicitly
    /// rather than through a destination placeholder.
    var takesArgument: Bool {
        kind == .script || takesQuery
    }
}

extension CommandBarLink {
    /// Decoded a field at a time, so a shortcut saved before a field existed
    /// still loads. The list is decoded in one call, so a single missing key
    /// would otherwise throw and take every saved shortcut down with it.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // Apply only stored values over the normal defaults for a new link.
        // A present field of the wrong type still fails the entire decode.
        func restore<T: Decodable>(_ key: CodingKeys, into value: inout T) throws {
            if let saved = try fields.decodeIfPresent(T.self, forKey: key) { value = saved }
        }
        self.init()
        try restore(.id, into: &id)
        try restore(.name, into: &name)
        try restore(.kind, into: &kind)
        try restore(.destination, into: &destination)
        try restore(.runsWithoutArgument, into: &runsWithoutArgument)
        try restore(.runsDirectly, into: &runsDirectly)
    }
}

/// The words a destination can carry that are filled in when it opens. They
/// are written the same way in every language: a stored destination has to
/// keep working when the person changes the interface language.
enum CommandBarLinkPlaceholder: String, CaseIterable, Identifiable {
    case query
    case clipboard
    case selection
    case date

    var id: String { rawValue }
    var token: String { "{\(rawValue)}" }
}

/// Reading, writing and filling in what the person saved. Pure, so every rule
/// here is pinned by tests.
enum CommandBarLinks {
    /// Enough for a person, few enough that the list stays a list.
    static let limit = 60

    static func decode(_ data: Data?) -> [CommandBarLink] {
        guard let data, let links = try? JSONDecoder().decode([CommandBarLink].self, from: data)
        else { return [] }
        return links.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty
            && !$0.destination.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func encode(_ links: [CommandBarLink]) -> Data? {
        try? JSONEncoder().encode(Array(links.prefix(limit)))
    }

    /// The destination with every placeholder filled in. A value going into a
    /// web address is escaped; one going into a path is not, because a path is
    /// not a URL and escaping it would break the folder name.
    static func expand(_ destination: String,
                       kind: CommandBarLink.Kind,
                       query: String = "",
                       clipboard: String = "",
                       selection: String = "",
                       date: String = "") -> String {
        let substitutions: [(CommandBarLinkPlaceholder, String)] = [
            (.query, query), (.clipboard, clipboard), (.selection, selection), (.date, date)
        ]
        // A path substitution may introduce a later placeholder.
        return substitutions.reduce(destination) { text, field in
            let token = field.0.token
            guard text.contains(token) else { return text }
            return text.replacingOccurrences(of: token, with: kind == .link ? escaped(field.1) : field.1)
        }
    }

    /// Where a saved place sits on the disk, for the rows that can be shown
    /// in Finder. Only a destination that is already a finished path
    /// qualifies: one still holding a placeholder is a different folder every
    /// time it runs, and there is nothing to reveal until it does.
    static func revealPath(for link: CommandBarLink) -> String? {
        guard link.kind == .place else { return nil }
        let path = link.destination.trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        // Most paths are literal. Preserve unknown brace-delimited folder names.
        if path.contains("{") {
            for field in CommandBarLinkPlaceholder.allCases where path.contains(field.token) {
                return nil
            }
        }
        return (path as NSString).expandingTildeInPath
    }

    /// What a value has to look like inside a web address. Everything that is
    /// not unreserved is escaped, including the "+" and "&" that would
    /// otherwise change the meaning of a search.
    static func escaped(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// What the person typed after the name of a link, which is what a search
    /// link opens with. Nil when the query does not name this link at all.
    ///
    /// The name is matched whole and case-insensitively, so "gh yqutilities"
    /// finds the link called "gh" and "ghost" does not.
    static func trailingArgument(query: String, name: String) -> String? {
        Invocation(query).argument(named: CommandBarSearch.normalized(name), allowEmpty: false)
    }

    private struct Invocation {
        let folded: String
        let words: [Substring]

        init(_ query: String) {
            folded = CommandBarSearch.normalized(query)
            words = query.split(whereSeparator: \.isWhitespace)
        }

        func argument(named name: String, allowEmpty: Bool) -> String? {
            guard !name.isEmpty else { return nil }
            if allowEmpty && folded == name { return "" }
            guard folded.hasPrefix(name + " ") else { return nil }
            let remainder = words.dropFirst(name.split(separator: " ").count)
            return remainder.isEmpty ? nil : remainder.joined(separator: " ")
        }
    }

    /// What a link's row is scored against. Its own name works until the
    /// person types something after it — from there the row has to be scored
    /// against everything typed, or the extra words sink it out of the list.
    ///
    /// Only for a row that does something with those words: a link that opens
    /// the same place no matter what follows its name keeps answering to the
    /// name, so it never leads a list it has no answer for.
    static func rankingTitle(name: String, query: String) -> String {
        trailingArgument(query: query, name: name) != nil ? query : name
    }

    /// What a script would run with for this query, or nil when the query does
    /// not name it. Ordinarily that is whatever follows the name; a script that
    /// was marked as needing nothing also answers to its bare name, and runs
    /// with an empty argument.
    ///
    /// The bare name has to match the whole query. A script cannot run off a
    /// prefix of its name, or it would fire while the name is still being
    /// typed towards a longer one.
    static func scriptArgument(for link: CommandBarLink, query: String) -> String? {
        Invocation(query).argument(named: CommandBarSearch.normalized(link.name),
                                   allowEmpty: link.runsWithoutArgument)
    }

    /// The script a global shortcut should run with nothing on screen, if the
    /// row it is bound to is one. A saved link's row id is the links source's
    /// prefix plus the link's UUID; anything else — another kind of row, a
    /// stale id, a script not marked for it — answers nil, and the shortcut
    /// falls back to opening the bar as it always has.
    static func directRunScript(forStableKey key: String,
                                in links: [CommandBarLink]) -> CommandBarLink? {
        let prefix = CommandBarSource.links.idPrefix ?? "link."
        guard key.hasPrefix(prefix),
              let id = UUID(uuidString: String(key.dropFirst(prefix.count))),
              let link = links.first(where: { $0.id == id }),
              link.kind == .script, link.runsDirectly else { return nil }
        return link
    }

    /// Every script the query names. The answer row stands in for all of them,
    /// so these are the rows the list drops once it has one.
    ///
    /// One question, asked in one place: the row that is removed has to be
    /// decided by exactly the rule that decided the script would run, or a
    /// query that runs a script leaves that script's own row in the list
    /// beside the answer.
    static func matchingScriptLinks(in links: [CommandBarLink],
                                    query: String) -> [CommandBarLink] {
        scriptMatches(in: links, query: query).links
    }

    /// The most specific script-kind link the query names, with what it would
    /// run with, or nil when nothing matches. A longer name wins over one that
    /// is only its prefix.
    static func matchingScriptLink(in links: [CommandBarLink],
                                   query: String) -> (link: CommandBarLink, argument: String)? {
        scriptMatches(in: links, query: query).winner
    }

    /// One pass supplies both the answer and all rows shadowed by it. Equal names
    /// keep their saved order. Only the original query contributes argument text.
    static func scriptMatches(in links: [CommandBarLink], query: String)
        -> (links: [CommandBarLink], winner: (link: CommandBarLink, argument: String)?) {
        let request = Invocation(query)
        var matched: [CommandBarLink] = []
        var choice: (CommandBarLink, String)?
        var longest = 0
        for script in links where script.kind == .script {
            let key = CommandBarSearch.normalized(script.name)
            guard let value = request.argument(named: key, allowEmpty: script.runsWithoutArgument) else { continue }
            matched.append(script)
            if key.count > longest {
                longest = key.count
                choice = (script, value)
            }
        }
        return (matched, choice)
    }

    /// Whether the text in the field will grow an answer row for this run of
    /// this script. A row reached by part of its name never does: the answer
    /// row needs the query to name the script itself (issue #3094).
    static func queryShowsAnswer(for link: CommandBarLink, argument: String,
                                 query: String, in links: [CommandBarLink]) -> Bool {
        guard let match = matchingScriptLink(in: links, query: query) else { return false }
        return match.link.id == link.id && match.argument == argument
    }

    /// What a script printed, reduced to what the answer row shows: no
    /// wrapping whitespace, and empty output means nothing is ready yet.
    static func resultText(_ output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The URL a link opens, or nil when what was saved cannot be opened. A
    /// destination without a scheme is treated as a site, which is what people
    /// mean when they paste one in.
    static func url(for link: CommandBarLink, expanded: String) -> URL? {
        let trimmed = expanded.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        switch link.kind {
        case .place:
            return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        case .link:
            if let url = URL(string: trimmed), url.scheme != nil { return url }
            return URL(string: "https://" + trimmed)
        case .script:
            // A script runs; it does not open anything.
            return nil
        }
    }

    /// A web address typed on its own, or nil when the text should remain a
    /// search. The system detector keeps ordinary filenames, numbers and email
    /// addresses out; parsing the result again rejects incomplete URLs.
    static func typedURL(_ text: String) -> URL? {
        func web(_ url: URL?) -> URL? {
            switch url?.scheme?.lowercased() {
            case "http", "https": return url
            default: return nil
            }
        }
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        let range = NSRange(input.startIndex..., in: input)
        guard let hit = linkDetector?.firstMatch(in: input, options: [], range: range),
              hit.range == range, web(hit.url) != nil else { return nil }
        let candidate = web(URL(string: input)) ?? web(URL(string: "https://" + input))
        return candidate?.host?.isEmpty == false ? candidate : nil
    }

    private static let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)
}
