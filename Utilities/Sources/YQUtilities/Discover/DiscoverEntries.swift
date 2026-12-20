// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

struct DiscoverBuiltIn: Equatable, Sendable {
    let id: String
    let title: String
    let symbol: String
    let alternative: String
    let summary: String
    let details: String
    let enableHint: String
    let sourcePath: String
    let keywords: [String]
}

enum DiscoverRoute: String, CaseIterable {
    case clipboard, tiling, capture, bar, shelf, audio

    var url: URL { URL(string: "orbit-mac://island/" + rawValue)! }
}

enum DiscoverFilter: String, CaseIterable {
    case all = "All"
    case builtIn = "Built into Orbit"
    case standalone = "Standalone apps"
}

enum DiscoverEntry: Identifiable, Equatable {
    case feature(DiscoverBuiltIn)
    case storage
    case markup

    static let catalogue: [Self] = [
        .storage, .markup, .feature(.clipboard), .feature(.tiling), .feature(.capture),
        .feature(.bar), .feature(.shelf), .feature(.audio)
    ]

    var id: String {
        switch self {
        case .feature(let tool): tool.id
        case .storage: "storage"
        case .markup: "markup"
        }
    }

    var standalone: Bool {
        if case .feature = self { return false }
        return true
    }

    var title: String {
        switch self {
        case .feature(let tool): tool.title
        case .storage: "Orbit Storage"
        case .markup: "Orbit Markup"
        }
    }

    // Keep links usable before a release branch lands and after a file moves.
    static let sourceRoot = "https://github.com/yifan117/yq-orbit/"
    static let revision = "b64a0c4ff877343260d576de5a288252ef675d15"

    var sourceURL: URL {
        let path: String
        switch self {
        case .feature(let tool): path = "blob/\(Self.revision)/" + tool.sourcePath
        case .storage: path = "tree/\(Self.revision)/Standalone/OrbitStorage"
        case .markup: path = "tree/\(Self.revision)/Standalone/OrbitMarkup"
        }
        return URL(string: Self.sourceRoot + path)!
    }

    var symbol: String {
        switch self {
        case .feature(let tool): tool.symbol
        case .storage: "internaldrive"
        case .markup: "pencil.and.outline"
        }
    }

    var summary: String {
        switch self {
        case .feature(let tool): tool.summary
        case .storage: "See which folders take up the most space."
        case .markup: "Highlight details and hide private text."
        }
    }

    var details: String {
        switch self {
        case .feature(let tool): tool.details
        case .storage: "Choose a folder to explore its contents by size and reveal items in Finder."
        case .markup: "Open an image and export a flattened copy with annotations and redactions."
        }
    }

    var alternative: String {
        switch self {
        case .feature(let tool): tool.alternative
        case .storage: "DaisyDisk"
        case .markup: "CleanShot X"
        }
    }

    private var keywords: [String] {
        switch self {
        case .feature(let tool): tool.keywords
        case .storage: ["disk", "space", "analysis"]
        case .markup: ["screenshot", "annotation", "privacy", "redact"]
        }
    }

    func matches(_ query: String) -> Bool {
        let text = ([title, summary, details, alternative] + keywords).joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            text.localizedStandardContains(String($0))
        }
    }

    static func results(query: String, filter: DiscoverFilter, available: (String) -> Bool) -> [Self] {
        catalogue.filter { item in
            if item.standalone {
                guard filter != .builtIn, available(item.id) else { return false }
            } else if filter == .standalone || DiscoverRoute(rawValue: item.id) == nil {
                return false
            }
            return item.matches(query)
        }
    }
}

/// Independent from FeatureRuntime, the notch layout and all permission settings.
struct DiscoverShortcuts {
    private let defaults: UserDefaults
    private let key = "discoverShortcutIDs"
    private(set) var ids: [String]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        var seen = Set<String>()
        ids = (defaults.stringArray(forKey: key) ?? []).filter {
            DiscoverRoute(rawValue: $0) != nil && seen.insert($0).inserted
        }
    }

    mutating func set(_ route: DiscoverRoute, enabled: Bool) {
        guard enabled != ids.contains(route.rawValue) else { return }
        if enabled { ids.append(route.rawValue) }
        else { ids.removeAll { $0 == route.rawValue } }
        defaults.set(ids, forKey: key)
    }

    func mine(installed: (String) -> Bool) -> [DiscoverEntry] {
        let catalogue = DiscoverEntry.catalogue
        return ids.compactMap { id in catalogue.first { !$0.standalone && $0.id == id } }
            + catalogue.filter { $0.standalone && installed($0.id) }
    }
}
