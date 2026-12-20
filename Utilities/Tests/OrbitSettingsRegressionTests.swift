// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

import Foundation
import CoreGraphics

enum OrbitSettingsRegressionTests {
    static func run(_ suite: TestSuite) {
        let page = SettingsSearchItem(
            id: .page(.general), destination: .init(.general), title: "Main", icon: "",
            terms: [.init(["Dísk", "disk"], when: false), .init(["ＤＩＳＫ", " Disk ", "Disk 2"])])
        let groups = SettingsSearchSupport.groupedMatchingItems(
            query: "ssd", items: [page], isAvailable: { _ in true })
        suite.expect(groups.first?.suggestions.map(\.title) == ["ＤＩＳＫ", "Disk 2"],
                     "synonyms use first visible spelling after folding width and whitespace")
        suite.expect(groups.first?.suggestions.first?.id == .keyword(page.id, 2, 0),
                     "hidden terms still occupy their original positions in search identities")
        suite.expect(SettingsSearchSupport.matches(query: "ram   warning", title: "Memory Alert"),
                     "multiword aliases replace both words together")
        suite.expect(!SettingsSearchSupport.matches(query: "ram warning", title: "Memory Warning"),
                     "the search does not attempt partial alias substitutions")

        let layout = SettingsSearchItem(id: .page(.windowLayout), destination: .init(.windowLayout),
                                        title: "Layout", icon: "")
        let owner = SettingsSearchItem(id: .feature(.windowLayout), destination: layout.destination,
                                       title: "Layout", icon: "", feature: .windowLayout)
        let items = SettingsSearchSupport.combinedItems(pageItems: [layout], featureItems: [owner, owner])
        suite.expect(items.count == 1 && items.first?.feature == .windowLayout,
                     "a page absorbs all copies of its dedicated feature")
        if let item = items.first {
            let route = SettingsSearchSupport.route(for: item, isAvailable: { $0 == .windowMaximizer })
            suite.expect(route.destination == layout.destination && route.targetFeature == nil,
                         "a secondary section keeps its parent navigable")
        }

        let hub = SettingsSearchItem(id: .page(.features), destination: .init(.features),
                                     title: "Features", icon: "")
        let hidden = SettingsSearchItem(id: .feature(.homebrew), destination: .init(.homebrew),
                                        title: "Packages", icon: "", keywords: ["brew"], feature: .homebrew)
        let fallback = SettingsSearchSupport.groupedMatchingItems(
            query: "pack", items: [hidden, hub], isAvailable: { _ in false })
        suite.expect(fallback.first?.suggestions.first?.id == .item(.features, hidden.id),
                     "an uninstalled tool can be found by name even when its page comes later")
        suite.expect(SettingsSearchSupport.groupedMatchingItems(
            query: "brew", items: [hidden, hub], isAvailable: { _ in false }).isEmpty,
                     "an uninstalled tool cannot be found by the name of an unavailable control")

        let router = SettingsRouter()
        router.request(.init(.energy, sectionAnchor: .brightness))
        router.request(.init(.energy, sectionAnchor: .keepAwake))
        router.request(.init(.about))
        router.goBack { $0 != .energy }
        suite.expect(router.page == .general, "back skips both hidden tool visits")
        router.goForward()
        suite.expect(router.destination.sectionAnchor == .brightness, "skipped visits remain available")
        router.request(.init(.energy, sectionAnchor: .extraBrightness), replacingVisit: true)
        router.goForward()
        suite.expect(router.destination.sectionAnchor == .keepAwake, "replacing a visit preserves forward history")
        router.goBack()
        router.request(.init(.energy, sectionAnchor: .bluetoothSleep))
        suite.expect(!router.canGoForward(), "opening a different tool branches from the current visit")

        let destination = FeatureSettingsDestination(.mouse, sectionAnchor: .scrollDirection)
        let rows: [SettingsSidebarItem] = [.scrollInverter, .scrollHorizontal].map { (feature: AppFeature) in
            .init(id: .feature(feature), destination: destination, title: "", icon: "")
        }
        suite.expect(SettingsSidebarSupport.selection(for: destination, in: rows,
                                                      preferredID: .feature(.scrollHorizontal)) == rows.last?.id,
                     "a preferred row wins even when tools share the same anchor")
        let area = CGRect(x: -1200, y: 100, width: 1100, height: 900)
        let pair = SettingsWindowSupport.tourPlacement(settingsSize: .init(width: 750, height: 500),
                                                        tourSize: .init(width: 500, height: 300),
                                                        visibleFrame: area)
        suite.expect(pair.settings.midX == area.midX && pair.tour.minY == pair.settings.maxY + 16,
                     "the tour stacks on a narrow secondary screen")
        let placement = SettingsWindowSupport.panelPlacement(
            preferredFrame: .init(x: -1180, y: 150, width: 800, height: 550),
            panelFrame: .init(x: -870, y: 800, width: 300, height: 160), visibleFrame: area)
        suite.expect(!placement.closesPanel && placement.frame.minY == 150,
                     "a window already below the panel stays in place")
    }
}
