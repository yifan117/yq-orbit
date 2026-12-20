// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation

/// A page or a directly selectable tool in the flat Settings sidebar.
struct SettingsSidebarItem: Identifiable {
    enum ID: Hashable {
        case page(SettingsPage)
        case feature(AppFeature)
        case setting(SettingsSectionAnchor)
    }

    let id: ID
    let destination: FeatureSettingsDestination
    let title: String
    let icon: String

    var displaySymbol: String {
        switch id {
        case .page(.features): return "square.grid.2x2.fill"
        case .page(.shortcuts): return "command"
        default: return icon
        }
    }
}

/// A stable category in the sidebar; its title follows the selected language.
struct SettingsSidebarSection: Identifiable {
    let id: Int
    let title: String
    let items: [SettingsSidebarItem]
}

/// Builds one row per tool, even when several tools share one Settings card.
enum SettingsSidebarSupport {
    static func items(page: SettingsPage, title: String, icon: String,
                      preferredFeatures: [AppFeature], includePage: Bool,
                      isAvailable: (AppFeature) -> Bool,
                      featureTitle: (AppFeature) -> String) -> [SettingsSidebarItem] {
        guard FeatureVisibilitySupport.isPageVisible(page, isAvailable: isAvailable) else { return [] }
        let pageItem = SettingsSidebarItem(id: .page(page),
                                           destination: FeatureSettingsDestination(page),
                                           title: title, icon: icon)
        var seen = Set<AppFeature>()
        let ordered = preferredFeatures.filter { seen.insert($0).inserted }
            + AppFeature.allCases.filter { !seen.contains($0) }
        let tools = ordered.compactMap { feature -> SettingsSidebarItem? in
            let target = feature.settingsDestination
            guard target.page == page, target.sectionAnchor != nil, isAvailable(feature) else { return nil }
            return .init(id: .feature(feature), destination: target,
                         title: featureTitle(feature), icon: feature.symbolName)
        }
        return includePage || tools.isEmpty ? [pageItem] + tools : tools
    }

    /// Scrolling capture shares screenshot ownership but has its own destination.
    static func screenshotRows(_ rows: [SettingsSidebarItem], language: AppLanguage)
        -> [SettingsSidebarItem] {
        guard let index = rows.firstIndex(where: { $0.id == .feature(.screenshot) }) else {
            return rows
        }
        var result = rows
        result.insert(SettingsSidebarItem(
            id: .setting(.screenshotScrolling),
            destination: ScreenCaptureTool.scrolling.settingsDestination,
            title: FeatureStrings.screenshot(language).scrollingCaptureTitle,
            icon: ScreenCaptureTool.scrolling.systemImageName), at: index + 1)
        return result
    }

    /// Splits window and control rows, and takes input, file and sound tools
    /// out of Utilities, so the sidebar groups them as the Features page does.
    /// Rows of other groups, or of no feature, stay where they are.
    static func featureGroupRows(windowsControls: [SettingsSidebarItem],
                                 utilities: [SettingsSidebarItem])
        -> (windowsDock: [SettingsSidebarItem], mouseKeyboard: [SettingsSidebarItem],
            files: [SettingsSidebarItem], sound: [SettingsSidebarItem],
            utilities: [SettingsSidebarItem]) {
        func group(_ item: SettingsSidebarItem) -> FeatureGroup? {
            if case .feature(let feature) = item.id { return feature.group }
            return AppFeature.allCases.first { $0.settingsDestination == item.destination }?.group
        }
        var windows: [SettingsSidebarItem] = []
        var controls: [SettingsSidebarItem] = []
        var files: [SettingsSidebarItem] = []
        var sound: [SettingsSidebarItem] = []
        var other: [SettingsSidebarItem] = []
        for item in windowsControls {
            if group(item) == .windowsDock { windows.append(item) }
            else { controls.append(item) }
        }
        for item in utilities {
            switch group(item) {
            case .mouseKeyboard: controls.append(item)
            case .clipboardFiles: files.append(item)
            case .sound: sound.append(item)
            default: other.append(item)
            }
        }
        return (windows, controls, files, sound, other)
    }

    static func selection(for destination: FeatureSettingsDestination,
                          in items: [SettingsSidebarItem],
                          preferredID: SettingsSidebarItem.ID? = nil)
        -> SettingsSidebarItem.ID? {
        var best: SettingsSidebarItem.ID?
        var priority = 0
        let overview = SettingsSidebarItem.ID.page(destination.page)
        for row in items {
            let exact = row.destination == destination
            if exact && row.id == preferredID { return row.id }
            let score: Int
            if exact && destination.sectionAnchor != nil { score = 3 }
            else if row.id == overview { score = 2 }
            else if row.destination.page == destination.page { score = 1 }
            else { continue }
            if score > priority {
                priority = score
                best = row.id
            }
        }
        return best
    }
}
