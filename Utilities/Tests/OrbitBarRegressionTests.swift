// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

enum OrbitBarRegressionTests {
    static func run(_ suite: TestSuite) {
        func check(_ version: String, _ build: String, _ release: String,
                   catalog: String, manifest: String) {
            let app = AppUpdatesSupport.InstalledApp(name: "Fixture", bundleID: "test.fixture",
                path: "/Fixture.app", version: version, isFromAppStore: false, buildVersion: build)
            let label = "\(version) build \(build) against \(release)"
            suite.expect(AppUpdatesSupport.installedNumber(app, against: release) == catalog,
                         "catalog number for \(label)")
            suite.expect(AppUpdatesSupport.installedNumber(app, against: release,
                allowCatalogHeuristics: false) == manifest, "manifest number for \(label)")
        }

        let raw = " v026.084.0504,rev "
        check(raw, "0026084.504.007", "26.84.504.9", catalog: "026.084.0504.007", manifest: "026.084.0504.007")
        for build in ["2684.504.007", "26085.504.007", "26084.503.007", "26084.504.７"] {
            check(raw, build, "26.84.504.9", catalog: raw, manifest: raw)
        }
        for release in ["26.84.504", "26.84.504.9.0", "26.84.504.", "26.84.503.9"] {
            check(raw, "26084.504.007", release, catalog: raw, manifest: raw)
        }
        check("2.0", " 002.00.0123 ", "02.0.999", catalog: "002.00.0123", manifest: "2.0")
        check("2.0", "00123", "02.0.0999", catalog: "2.0.00123", manifest: "2.0")
        for build in ["0099", "1000", "2.1.123", "2.0.99", "2.0.123.1"] {
            check("2.0", build, "2.0.123", catalog: "2.0", manifest: "2.0")
        }
        check("2.0", "0099", "2.0.0099", catalog: "2.0", manifest: "2.0")
        let wide = String(repeating: "9", count: 45)
        check("2.\(wide)", wide, "02.0\(wide).\(wide)", catalog: "2.\(wide).\(wide)", manifest: "2.\(wide)")
    }
}
