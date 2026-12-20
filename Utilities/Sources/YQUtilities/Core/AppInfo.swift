// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Share prerelease detection with beta channel activation.

import Foundation

/// Static identity of the app, shared by UI, notifications and tooling.
enum AppInfo {
    static let managedByOrbit = true
    static let name = "Orbit Utilities"
    static let copyright = "© 2026 YQ Software Solutions; portions © 2026 Vorssaint"
    static let websiteURL = URL(string: "https://yqsoftwaresolutions.com")!
    static let repositoryURL = URL(string: "https://github.com/yifan117/yq-orbit")!
    static let coffeeURL = URL(string: "https://yqsoftwaresolutions.com/#support")!
    static let discordURL = URL(string: "https://github.com/yifan117/yq-orbit/issues")!
    static let socialURL = URL(string: "https://yqsoftwaresolutions.com")!

    /// The bundle version. The fallback only applies to the bare binary
    /// (e.g. `--selftest`), never the shipped app, which reads its Info.plist.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    /// True for the local "Orbit Utilities (Developer)" build (bundle id ends in `.dev`).
    /// It is never published and never auto-updates; all work is tested here first.
    static var isDeveloperBuild: Bool {
        (Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev")
    }

    /// True when the current version is a pre-release (e.g. 3.3.4-beta.1 or 3.3.4-rc.1).
    static var isBeta: Bool {
        if isDeveloperBuild && UserDefaults.standard.bool(forKey: DefaultsKey.simulateBetaUI) {
            return true
        }
        return isPrerelease(version)
    }

    static func isPrerelease(_ version: String) -> Bool {
        let normalized = version.lowercased()
        return ["-beta", "-rc", "-alpha"].contains { normalized.contains($0) }
    }

    /// The git commit a Developer build was compiled from, e.g. "ed2ebba · 2026-06-15 21:30"
    /// (or with a "-dirty" suffix on the SHA for uncommitted changes). build.sh stamps
    /// this into the Developer bundle only, so you can confirm at a glance that the
    /// running dev app matches the source you are about to change. nil in the official app.
    static var buildCommit: String? {
        Bundle.main.object(forInfoDictionaryKey: "YQUtilitiesBuildCommit") as? String
    }
}
