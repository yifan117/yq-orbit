// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation
import UniformTypeIdentifiers

/// Local-only URL edits. Parse the host for rule selection but never serialise the
/// URL through Foundation. Every byte in the output came from the original link.
enum URLCleaning {
    struct Result: Equatable {
        let url: String
        let removed: [String]
    }

    enum Outcome: Equatable {
        case notAURL, unchanged, rewritten, removed([String])
    }

    static func outcome(for result: Result?, input: String) -> Outcome {
        guard let result else { return .notAURL }
        if !result.removed.isEmpty { return .removed(result.removed) }
        return input.trimmingCharacters(in: .whitespacesAndNewlines) == result.url ? .unchanged : .rewritten
    }

    typealias Table = [String: Set<String>]
    static let allSites = ""
    static let utmWildcard = "utm_*"

    struct Rules: Equatable {
        static let none = Rules()
        var added = Table()
        var disabled = Table()

        func active(_ domain: String) -> Set<String> {
            var keys = defaults[domain] ?? []
            keys.formUnion(added[domain] ?? [])
            keys.subtract(disabled[domain] ?? [])
            return keys
        }
    }

    struct RuleGroup: Equatable, Identifiable {
        struct Entry: Equatable, Identifiable {
            let name: String
            let isBuiltIn: Bool
            let isEnabled: Bool
            var id: String { name }
        }
        let site: String
        let entries: [Entry]
        var id: String { site }
        var enabledCount: Int { entries.lazy.filter(\.isEnabled).count }
    }

    // Preserve the existing user-visible site controls and saved parameter names.
    private static let defaults: Table = {
        var result = Table()
        func register(_ places: [String], _ keys: String) {
            for place in places {
                result[place, default: []].formUnion(keys.split(separator: " ").map(String.init))
            }
        }
        register([allSites], "utm_* fbclid gclid dclid gbraid wbraid yclid ttclid twclid msclkid")
        register([allSites], "igshid mkt_tok _hsmi _hsenc mc_cid mc_eid li_fat_id mibextid")
        register([allSites], "fb_action_types fb_action_ids fb_source __twitter_impression")
        register(["x.com", "twitter.com"], "s t src cn refsrc ref_url ref_src")
        register(["youtube.com", "youtu.be"], "si pp feature kw")
        register(["spotify.com"], "si")
        register(["instagram.com"], "igsh")
        register(["reddit.com"], "$deep_link $3p $original_url _branch_match_id share_id rdt ref_source ref_campaign correlation_id")
        register(["tiktok.com"], "share_iid share_app_name preview_pb timestamp u_code user_id _t _d _r")
        register(["xiaohongshu.com"], "shareredid exsource xhsshare xsec_source share_id share_from_user_hidden")
        register(["xiaohongshu.com"], "appuid app_version apptime app_platform author_share")
        register(["bilibili.com"], "vd_source spm_id_from buvid visit_id session_id unique_k up_id timestamp ts")
        register(["bilibili.com"], "share_plat share_tag share_from share_medium share_source share_session_id")
        register(["bilibili.com"], "bbid broadcast_type from_source from_spmid is_room_feed is_story_h5 msource plat_id refer_from seid")
        return result
    }()

    static var globalBuiltInNames: [String] {
        [utmWildcard] + (defaults[allSites] ?? []).subtracting([utmWildcard]).sorted()
    }

    static func ruleGroups(rules: Rules) -> [RuleGroup] {
        Set(defaults.keys).union(rules.added.keys).sorted().map { key in
            let original = defaults[key] ?? []
            let active = rules.active(key)
            var names = original.union(rules.added[key] ?? []).sorted()
            if key == allSites {
                names.removeAll { $0.hasPrefix("utm_") }
                names.insert(utmWildcard, at: 0)
            }
            return RuleGroup(site: key, entries: names.map {
                RuleGroup.Entry(name: $0, isBuiltIn: original.contains($0), isEnabled: active.contains($0))
            })
        }
    }

    static func parameterName(from text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let blocked = CharacterSet(charactersIn: ",&=|#").union(.whitespacesAndNewlines).union(.controlCharacters)
        return key.isEmpty || key.rangeOfCharacter(from: blocked) != nil ? nil : key
    }

    static func siteKey(from text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = value.contains("://") ? value : "https://" + value
        guard !value.contains("|"), let host = URLComponents(string: address)?.host?.lowercased() else { return nil }
        let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix("."),
              !domain.contains(".."), !domain.contains(where: \.isWhitespace) else { return nil }
        return domain
    }

    static func customParameters(from storedValue: String?) -> Set<String> {
        Set((storedValue ?? "").split { $0.isNewline || $0 == "," }.compactMap { parameterName(from: String($0)) })
    }

    static func storageValue(forNames names: Set<String>) -> String {
        names.sorted().joined(separator: ",")
    }

    static func tokens(from storedValue: String?) -> Table {
        var decoded = Table()
        for field in (storedValue ?? "").split(whereSeparator: { $0 == "," || $0.isNewline }) {
            let parts = field.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 2, let name = parameterName(from: String(parts[1])) else { continue }
            let site = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            decoded[site, default: []].insert(name)
        }
        return decoded
    }

    static func storageValue(forTokens map: Table) -> String {
        map.keys.sorted().flatMap { site in
            map[site, default: []].sorted().map { site + "|" + $0 }
        }.joined(separator: ",")
    }

    static func rules(globalNames: String?, siteNames: String?, disabledNames: String?) -> Rules {
        var additions = tokens(from: siteNames)
        additions[allSites] = customParameters(from: globalNames)
        return Rules(added: additions, disabled: tokens(from: disabledNames))
    }

    static func clean(_ text: String, rules: Rules = .none) -> Result? {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard original.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let parts = URLComponents(string: original),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }

        let raw = Array(original.utf8)
        let fragment = raw.firstIndex(of: 35) ?? raw.endIndex
        guard let start = raw[..<fragment].firstIndex(of: 63) else { return Result(url: original, removed: []) }

        var blocked = rules.active(allSites)
        var suffix = host[...]
        while !suffix.isEmpty {
            blocked.formUnion(rules.active(String(suffix)))
            guard let dot = suffix.firstIndex(of: ".") else { break }
            suffix = suffix[suffix.index(after: dot)...]
        }
        let campaign = blocked.contains(utmWildcard)
        var removed: [String] = []
        var seen: Set<String> = []
        var output = Array(raw[..<start])
        var separator: UInt8 = 63
        for item in raw[(start + 1)..<fragment].split(separator: 38, omittingEmptySubsequences: false) {
            let keyBytes = item.prefix { $0 != 61 }
            let encoded = String(decoding: keyBytes, as: UTF8.self)
            let key = encoded.removingPercentEncoding ?? encoded
            let lower = key.lowercased()
            if blocked.contains(lower) || (campaign && lower.hasPrefix("utm_")) {
                if seen.insert(key).inserted { removed.append(key) }
            } else {
                output.append(separator)
                output.append(contentsOf: item)
                separator = 38
            }
        }
        output.append(contentsOf: raw[fragment...])
        return Result(url: String(decoding: output, as: UTF8.self), removed: removed)
    }

    static func canRewritePasteboard(types: [String]) -> Bool {
        let protected: Set<String> = [
            "nsfilenamespboardtype", "org.nspasteboard.concealedtype", "org.nspasteboard.transienttype",
            "com.apple.webarchive", "public.file-url", "com.apple.pasteboard.promised-file-url",
            "com.apple.pasteboard.promised-file-content-type", "public.data", "com.adobe.pdf"
        ]
        guard !types.isEmpty else { return false }
        for type in types {
            let key = type.lowercased()
            if protected.contains(key) || key.contains("filepromise") { return false }
            if key == "com.apple.flat-rtfd" || key == "com.apple.linkpresentation.metadata" { continue }
            guard let content = UTType(type), content.isDeclared else { continue }
            if content.conforms(to: .text) || content.conforms(to: .url) { continue }
            if content.conforms(to: .content) || content.conforms(to: .archive) { return false }
        }
        return true
    }
}
