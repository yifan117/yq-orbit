// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitPackagesRegressionTests {
    static func run(_ suite: TestSuite) {
        let app = AppUpdatesSupport.InstalledApp(name: "Ink", bundleID: "org.example.ink",
                                                path: "/Apps/Ink.app", version: "1.0", isFromAppStore: false)
        func check(_ os: String, minimum: [String] = [], releases: [String] = [],
                   unsupported: Bool = false, accepts: Bool) {
            let entry = AppUpdatesSupport.CatalogEntry(token: "ink", version: "2.0", appNames: ["Ink.app"],
                                                       bundleIDs: [app.bundleID], minimumOSVersions: minimum,
                                                       exactOSVersions: releases, hasUnsupportedOSConstraint: unsupported)
            let found = AppUpdatesSupport.onlineCatalogFindings(apps: [app], catalog: [entry],
                                                               operatingSystemVersion: os)
            suite.expect(found.items.map(\.bundlePath) == (accepts ? [app.path] : [])
                         && found.checkedPaths == (accepts ? [app.path] : [])
                         && found.uncomparableApps.isEmpty,
                         "catalog coverage on \(os), minimum \(minimum), releases \(releases), unsupported \(unsupported)")
        }
        check("14", accepts: true)
        check("14.1.2", minimum: ["13", "14.1.2"], releases: ["15", "14.1"], accepts: true)
        check("14.1", minimum: ["14", "14.2"], releases: ["14.1"], accepts: false)
        check("14.10", releases: ["14.1"], accepts: false)
        check("14", releases: ["14.0"], accepts: true)
        check("14", releases: ["14"], unsupported: true, accepts: false)
    }
}
