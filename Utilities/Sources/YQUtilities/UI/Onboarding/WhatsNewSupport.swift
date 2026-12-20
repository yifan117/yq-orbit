// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026: refactored panel behaviour.

import Foundation

/// One sidebar row of the post-update "What's New" window.
struct WhatsNewRow: Identifiable, Equatable {
    enum ID: Hashable {
        case newFeature(AppFeature)
        /// An installed feature, under its Settings sidebar row.
        case settings(SettingsSidebarItem.ID)
        /// An installed feature that has no row of its own in Settings.
        case feature(AppFeature)
        case general
        case notInstalled(AppFeature)
    }

    let id: ID
    let title: String
    let icon: String
    /// The feature the row stands for, when it stands for a single one. The
    /// Dynamic Island row stands for the island, not for its extensions.
    let feature: AppFeature?
    let destination: FeatureSettingsDestination?
    let changes: [ReleaseChange]

    var sidebarSymbol: String {
        switch id {
        case .general: return "sparkles"
        case .notInstalled: return "plus.circle"
        default: return icon
        }
    }

    var isNewFeature: Bool {
        if case .newFeature = id { return true }
        return false
    }
}

/// The window's sidebar, laid out like the Settings sidebar it mirrors.
struct WhatsNewSections: Equatable {
    var newFeatures: [WhatsNewRow] = []
    var yourFeatures: [WhatsNewRow] = []
    var notInstalled: [WhatsNewRow] = []

    var rows: [WhatsNewRow] { newFeatures + yourFeatures + notInstalled }

    /// Changes that concern this person, once each, for the overview counts.
    var changesForYou: Set<ReleaseChange> {
        Set((newFeatures + yourFeatures).flatMap(\.changes))
    }

    /// Nothing worth an interruption: no new feature, and every change is
    /// about a feature this Mac does not have.
    var hasContentForYou: Bool { !newFeatures.isEmpty || !yourFeatures.isEmpty }
}

enum WhatsNewSupport {
    /// Installed features group under the row Settings shows them in, in the
    /// Settings order, with app-wide changes last. Features left out of the
    /// Mac's install are listed one by one, since each installs on its own;
    /// a Dynamic Island extension does nothing without the island, so it
    /// counts as installed only beside it. New features come first and
    /// appear nowhere else.
    static func sections(digest: ReleaseDigest,
                         newFeatures: [AppFeature],
                         sidebarItems: [SettingsSidebarItem],
                         isAvailable: (AppFeature) -> Bool,
                         title: (AppFeature) -> String,
                         generalTitle: String) -> WhatsNewSections {
        let introduced = Set(newFeatures)
        let ids = Set(sidebarItems.map(\.id))
        var entries: [WhatsNewRow.ID: [ReleaseChange]] = [:]
        var seen: [WhatsNewRow.ID: Set<ReleaseChange>] = [:]
        for change in digest.changes {
            // New rows follow the digest verbatim, even across repeated entries.
            // Elsewhere two features can resolve to one row, which lists a
            // change just once in its first position.
            var destinations = Set<WhatsNewRow.ID>()
            if change.isAppWide { destinations.insert(.general) }
            for feature in change.features {
                if introduced.contains(feature) {
                    destinations.insert(.newFeature(feature))
                    continue
                }
                let needsIsland = feature.group == .dynamicIsland && feature != .notch
                let installed = isAvailable(feature) && (!needsIsland || isAvailable(.notch))
                destinations.insert(installed ? rowID(for: feature, ids: ids) : .notInstalled(feature))
            }
            for id in destinations {
                if case .newFeature = id {
                    entries[id, default: []].append(change)
                } else if seen[id, default: []].insert(change).inserted {
                    entries[id, default: []].append(change)
                }
            }
        }

        func featureRow(_ feature: AppFeature, _ id: WhatsNewRow.ID) -> WhatsNewRow {
            WhatsNewRow(id: id, title: title(feature), icon: feature.symbolName, feature: feature,
                        destination: navigableDestination(of: feature), changes: entries[id] ?? [])
        }
        let added = newFeatures.map { featureRow($0, .newFeature($0)) }
        var installed = sidebarItems.compactMap { item -> WhatsNewRow? in
            let id = WhatsNewRow.ID.settings(item.id)
            guard let changes = entries[id] else { return nil }
            return WhatsNewRow(id: id, title: item.title, icon: item.icon,
                               feature: representedFeature(of: item.id), destination: item.destination,
                               changes: changes)
        }
        for feature in AppFeature.allCases where entries[.feature(feature)] != nil {
            installed.append(featureRow(feature, .feature(feature)))
        }
        if let general = entries[.general] {
            installed.append(WhatsNewRow(id: .general, title: generalTitle, icon: "gearshape",
                                         feature: nil, destination: nil, changes: general))
        }
        let missing = AppFeature.allCases.filter { entries[.notInstalled($0)] != nil }
        return WhatsNewSections(newFeatures: added, yourFeatures: installed,
                                notInstalled: missing.map { featureRow($0, .notInstalled($0)) })
    }

    /// The Settings sidebar row an installed feature belongs to. Dynamic
    /// Island extensions, the companion included, live on the island's page;
    /// a feature Settings files under the General page, or keeps only in the
    /// Features page, gets a row of its own beside them.
    static func rowID(for feature: AppFeature, in items: [SettingsSidebarItem]) -> WhatsNewRow.ID {
        rowID(for: feature, ids: Set(items.map(\.id)))
    }

    private static func rowID(for feature: AppFeature, ids: Set<SettingsSidebarItem.ID>) -> WhatsNewRow.ID {
        if ids.contains(.feature(feature)) { return .settings(.feature(feature)) }
        let page = feature.settingsDestination.page
        if page == .general { return .general }
        if page != .features, ids.contains(.page(page)) { return .settings(.page(page)) }
        if feature.group == .dynamicIsland, ids.contains(.page(.notch)) { return .settings(.page(.notch)) }
        return .feature(feature)
    }

    /// Each row's title in the current language, from the same sources the
    /// rows were built with, so a language change mid-window relabels them.
    static func titles(of rows: [WhatsNewRow], sidebarItems: [SettingsSidebarItem],
                       title: (AppFeature) -> String, generalTitle: String) -> [WhatsNewRow.ID: String] {
        let labels = Dictionary(sidebarItems.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return rows.reduce(into: [:]) { result, row in
            guard result[row.id] == nil else { return }
            switch row.id {
            case .general: result[row.id] = generalTitle
            case .settings(let id): result[row.id] = labels[id] ?? row.title
            case .feature(let feature), .notInstalled(let feature), .newFeature(let feature):
                result[row.id] = title(feature)
            }
        }
    }

    /// The one feature a Settings row stands for, if any: a tool row, or a
    /// page that belongs to a single feature (the Dynamic Island page counts
    /// as the island's, not its extensions'). The System Monitor page holds
    /// several and stands for none.
    static func representedFeature(of id: SettingsSidebarItem.ID) -> AppFeature? {
        switch id {
        case .feature(let feature): return feature
        case .page(let page):
            let owners = AppFeature.allCases.filter {
                $0.settingsDestination == FeatureSettingsDestination(page)
                    && !AppFeature.dynamicIslandExtensions.contains($0)
            }
            return owners.count == 1 ? owners[0] : nil
        case .setting: return nil
        }
    }

    private static func navigableDestination(of feature: AppFeature) -> FeatureSettingsDestination? {
        feature.hasNavigableSettingsDestination ? feature.settingsDestination : nil
    }

    /// Changes in the order the window lists them: new, then changed, then
    /// fixed, each keeping the newest version first.
    static func grouped(_ changes: [ReleaseChange]) -> [WhatsNewChangeGroup] {
        let buckets = Dictionary(grouping: changes, by: \.kind)
        return ReleaseChangeKind.allCases.compactMap { kind in
            buckets[kind].map { WhatsNewChangeGroup(kind: kind, changes: $0) }
        }
    }
}

struct WhatsNewChangeGroup: Identifiable {
    let kind: ReleaseChangeKind
    let changes: [ReleaseChange]
    var id: ReleaseChangeKind { kind }
}
