// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Cover wallpaper slots, download timing and update sources.

import Foundation

enum OrbitFilesRegressionTests {
    static func run(_ suite: TestSuite) {
        wallpaper(suite)
        downloads(suite)
        updates(suite)
    }

    private static func wallpaper(_ suite: TestSuite) {
        typealias Node = [String: Any]
        let now = Date(timeIntervalSince1970: 42)
        let image = URL(fileURLWithPath: "/fixture/Blue.heic", isDirectory: false)
        let linked: Node = ["Type": "linked", "Desktop": ["obsolete": true]]
        let separate: Node = ["Type": "individual", "Linked": ["retained": true]]
        let space: Node = ["Default": linked, "Displays": ["external": separate]]
        var root: Node = ["AllSpacesAndDisplays": linked, "Spaces": ["work": space],
                          "Displays": ["main": separate], "SystemDefault": linked, "untouched": 17]
        suite.expect(WallpaperSupport.patchStoreRoot(&root, imageURL: image, now: now),
                     "a mix of linked and separate displays accepts a still")
        func node(_ path: String...) -> Node? {
            path.reduce(Optional(root)) { $0?[$1] as? Node }
        }
        for container in [node("SystemDefault"), node("Spaces", "work", "Default"), node("AllSpacesAndDisplays")] {
            suite.expect((container?["Linked"] as? Node)?["LastUse"] as? Date == now && container?["Desktop"] == nil,
                         "linked slots lose old desktop metadata")
        }
        for display in [node("Displays", "main"), node("Spaces", "work", "Displays", "external")] {
            suite.expect((display?["Desktop"] as? Node)?["LastSet"] as? Date == now
                         && (display?["Linked"] as? Node)?["retained"] as? Bool == true,
                         "an individual display retains unrelated linked metadata")
        }
        suite.expect(root["untouched"] as? Int == 17, "unknown top-level values survive a store update")
        root["Spaces"] = ["work": ["Displays": ["broken": 1]]]
        suite.expect(!WallpaperSupport.patchStoreRoot(&root, imageURL: image, now: now),
                     "an invalid nested display rejects the write")
        let first = URL(fileURLWithPath: "/fixture/a/../Blue.heic", isDirectory: false)
        let entries = WallpaperSupport.ownEntries(from: [first, image])
        suite.expect(entries.count == 1 && entries.first?.imageURL == first, "the first spelling of a file wins")
        suite.expect(WallpaperSupport.pageSlice([1, 2, 3], page: 4, pageSize: 2) == [3]
                     && WallpaperSupport.pageSlice([1, 2, 3], page: -1, pageSize: 2) == [1, 2],
                     "page requests beyond either end clamp to a real page")
    }

    private static func downloads(_ suite: TestSuite) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        for age in [299, 300, 301] {
            let old = now.addingTimeInterval(-900)
            let recent = now.addingTimeInterval(-Double(age))
            for (arrival, edit) in [(old, recent), (recent, old)] {
                suite.expect(WhatsAppDownloadSupport.isStableForOrganization(
                    downloadedAt: arrival, modifiedAt: edit, now: now, delayMinutes: 5) == (age >= 300),
                    "organisation waits a full five minutes after the later timestamp")
            }
        }
        suite.expect(WhatsAppDownloadSupport.decodedCategories("") == []
                     && WhatsAppDownloadSupport.decodedCategories(nil) == [.image, .video, .audio],
                     "an explicit empty selection differs from first use")
    }

    private static func updates(_ suite: TestSuite) {
        typealias Support = AppUpdatesSupport
        let app = Support.InstalledApp(name: "Sample", bundleID: "org.example.sample",
                                       path: "/Applications/Sample.app", version: "1.0", isFromAppStore: false)
        let package = HomebrewCaskRecord(token: "sample", displayName: "Sample", installedVersion: "1.0",
                                         appFileNames: ["Sample.app"])
        let offers = ["1.0", "3.0", "2.0"].map {
            HomebrewPackageUpdate(kind: .cask, name: "sample", installedVersions: ["1.0"],
                                  currentVersion: $0, isPinned: false)
        }
        suite.expect(Support.packageUpdates(outdated: offers, installed: [package], apps: [app])
            .map(\.latestVersion) == ["3.0", "2.0"], "multiple offers reuse the same owner and retain input order")
        suite.expect(Support.packageUpdates(outdated: offers, installed: [package, package], apps: [app]).isEmpty,
                     "duplicate inventory entries cannot establish ownership")
        suite.expect(Support.storeIDLookupURL(ids: ["42", "９"], country: "AU") == nil,
                     "a non-ASCII store ID invalidates the entire request")
        let store = Support.storeLookupURL(bundleIDs: ["a", "b"], country: "AU")
        let fields = store.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        suite.expect(fields?.map(\.value) == ["a,b", "macSoftware", "AU"], "bundle lookups preserve order and country")
        let raw = Data(#"[{"token":"a","version":"2","artifacts":[{"app":["A.app"]},{"uninstall":[{"quit":["a","a"]}]}],"depends_on":{"macos":{">=":["13"],"<":["17"]}}}]"#.utf8)
        let catalog = Support.parseOnlineCatalog(raw)
        suite.expect(catalog?.count == 1 && catalog?.first?.bundleIDs == ["a"]
                     && catalog?.first?.appNames == ["A.app"] && catalog?.first?.hasUnsupportedOSConstraint == true,
                     "the catalog combines separate artifacts without treating unknown constraints as compatible")
    }
}
