// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitPanelsRegressionTests {
    static func run(_ suite: TestSuite) {
        let island = SettingsSidebarItem(id: .page(.notch), destination: FeatureSettingsDestination(.notch),
                                         title: "Island", icon: "circle")
        var shared = ReleaseChange(text: "Shared", kind: .changed, version: "2",
                                   features: [.notch, .notchCalendar, .switcher, .switcher])
        shared.alsoAppWide = true
        let fix = ReleaseChange(text: "Calendar", kind: .fixed, version: "1", features: [.notchCalendar])
        let digest = ReleaseDigest(previousVersion: "0", version: "2", versions: ["2", "1"],
                                   summary: nil, changes: [shared, fix, shared])
        func sections(_ available: Set<AppFeature>) -> WhatsNewSections {
            WhatsNewSupport.sections(digest: digest, newFeatures: [.switcher], sidebarItems: [island],
                                     isAvailable: { available.contains($0) },
                                     title: { $0.rawValue }, generalTitle: "General")
        }
        let installed = sections([.notch, .notchCalendar])
        suite.expect(installed.newFeatures.first?.changes == [shared, shared],
                     "introduced rows retain one occurrence per digest entry")
        suite.expect(installed.yourFeatures.map(\.changes) == [[shared, fix], [shared]],
                     "shared destinations keep first occurrence order and general comes last")
        suite.expect(installed.changesForYou == Set([shared, fix]) && installed.notInstalled.isEmpty,
                     "overview counts a change only once across destinations")
        let missing = sections([.notchCalendar])
        suite.expect(missing.notInstalled.first { $0.feature == .notchCalendar }?.changes == [shared, fix]
                     && missing.yourFeatures.map(\.id) == [.general],
                     "an extension without its island remains independently installable")
        let renamed = SettingsSidebarItem(id: island.id, destination: island.destination,
                                         title: "Renamed", icon: island.icon)
        let titles = WhatsNewSupport.titles(of: installed.rows + installed.rows,
                                            sidebarItems: [renamed, island],
                                            title: { $0.rawValue }, generalTitle: "All")
        suite.expect(titles[.settings(island.id)] == "Renamed" && titles[.general] == "All",
                     "repeated sidebar IDs use the first localised title")
        suite.expect(WhatsNewSupport.grouped([fix, shared, fix]).map(\.changes) == [[shared], [fix, fix]],
                     "kind grouping preserves duplicates and skips absent kinds")
    }
}
