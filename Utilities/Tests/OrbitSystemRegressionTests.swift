// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

import AppKit
import CoreGraphics
import LinkPresentation

enum OrbitSystemRegressionTests {
    static func run(_ suite: TestSuite) {
        windowOrdering(suite)
        appLists(suite)
        powerConditions(suite)
        processes(suite)
        metadata(suite)
        let worker = DispatchQueue(label: "OrbitSystemTests.optional")
        let gate = MainThreadGate(schedule: { worker.async(execute: $0) },
                                  limits: .init(start: 5, run: 5))
        let result: MainThreadGate.Outcome<Int?> = gate.run { nil }
        if case .completed(nil) = result {
            suite.expect(!gate.isStalled, "a completed nil value leaves the gate open")
        } else {
            suite.expect(false, "a completed nil value must not count as a timeout")
        }
        let center = NotificationCenter()
        let activity = SessionActivity(center: center, initialIsActive: { false })
        var transitions = [Bool]()
        activity.onChange { transitions.append($0) }
        for _ in 0..<2 { center.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil) }
        center.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        suite.expect(transitions == [true, false] && !activity.isActive,
                     "duplicate session notifications deliver one callback per transition")

        let root = URL(fileURLWithPath: "/synthetic/catalogue", isDirectory: true)
        let neighbour = root.deletingLastPathComponent().appendingPathComponent("catalogue-old/cache")
        suite.expect(PrivateFileStore.directoriesToTighten(from: neighbour, container: root).map(\.path)
                     == [neighbour.path], "a shared path prefix does not authorise permission changes on parents")
    }

    private static func windowOrdering(_ suite: TestSuite) {
        func row(_ owner: Int, x: Int) -> [String: Any] {
            [kCGWindowNumber as String: owner + 100, kCGWindowLayer as String: 0,
             kCGWindowOwnerPID as String: owner,
             kCGWindowBounds as String: ["X": x, "Y": 0, "Width": 80, "Height": 80]]
        }
        let windows = [row(4, x: 0), row(5, x: 12)]
        let edge = CGPoint(x: 80, y: 20)
        let target = WindowServerSupport.windowCandidate(in: windows, at: edge,
                                                         ownProcessID: 1, pidIsEligible: { _ in true })
        let light = WindowServerSupport.trafficLightCandidate(in: windows, at: edge, button: .zoom,
                                                              ownProcessID: 1, pidIsEligible: { _ in true })
        suite.expect(target?.windowID == 104 && light?.windowID == 105,
                     "the right edge belongs to the front drag target and the rear zoom target")
        let overlap = CGPoint(x: 65, y: 20)
        let blocked = WindowServerSupport.trafficLightCandidate(in: windows, at: overlap, button: .zoom,
                                                                ownProcessID: 1, pidIsEligible: { $0 == 5 })
        let drag = WindowServerSupport.windowCandidate(in: windows, at: overlap,
                                                       ownProcessID: 1, pidIsEligible: { $0 == 5 })
        suite.expect(blocked == nil && drag?.pid == 5,
                     "an excluded foreground app blocks clicks but the drag scan can continue")
        var malformed = windows[0]
        malformed.removeValue(forKey: kCGWindowOwnerPID as String)
        suite.expect(WindowServerSupport.frontWindowOwner(in: [malformed] + windows) == nil,
                     "an unreadable foreground owner is never inferred from the next window")
    }

    private static func appLists(_ suite: TestSuite) {
        let home = "/synthetic/OrbitSystem"
        let file = home + "/Tools/Test.app"
        let scans = InstalledApps.applicationScanPaths(
            folderPaths: [file, file + "/Embedded.app"],
            spotlightPaths: [file, home + "/.cache/Skip.app", home + "/A/B/C/Skip.app",
                             home + "/A/B/Accept.APP", home + "2/Skip.app"], homeDirectory: home)
        suite.expect(scans == [file, home + "/A/B/Accept.APP"],
                     "folder results take precedence and Spotlight is bounded to shallow visible home paths")
        let names = SpotlightNamesSupport.usableAlternateNames(
            ["  Etoile  ", "Étoile", "Ｔｅｓｔ", "CFBundleName", "alt.APP", "Star"],
            displayName: "Test", fileName: "Test.app")
        suite.expect(names == ["Etoile", "Star"], "first alias spelling survives width and accent folding")

        func app(_ id: String, _ usage: InstalledApps.Usage?) -> InstalledApps.InstalledApp {
            .init(id: id, name: id, bundleID: "same", url: URL(fileURLWithPath: file),
                  isSystem: false, explicitIdentity: id, usage: usage)
        }
        let missing = app("missing", .init(size: nil, lastUsed: nil))
        let pending = app("awaiting", nil)
        let known = app("known", .init(size: 0, lastUsed: Date(timeIntervalSince1970: 5)))
        let apps = [pending, missing, known]
        suite.expect(AppListSort.sorted(apps, by: .size) == [known, missing, pending]
                     && AppListSort.sorted(apps, by: .lastUsed) == [missing, known, pending],
                     "a completed unknown usage ranks ahead of a pending scan for either usage sort")
        suite.expect(InstalledApps.deduplicatedAndFiltered(apps + [app("known", nil)], excluding: ["awaiting"])
                     == [known, missing], "explicit identities override common bundle IDs and first record wins")
    }

    private static func powerConditions(_ suite: TestSuite) {
        for flags in 0..<64 {
            func bit(_ mask: Int) -> Bool { flags & mask != 0 }
            let matches = KeepAwakeAutomationSupport.matchingConditions(
                externalDisplayEnabled: bit(1), externalDisplayConnected: bit(2),
                powerEnabled: bit(4), connectedToPower: bit(8),
                runningAppsEnabled: bit(16), selectedAppsRunning: bit(32))
            suite.expect(matches.contains(.externalDisplay) == (flags & 3 == 3)
                         && matches.contains(.power) == (flags & 12 == 12)
                         && matches.contains(.runningApps) == (flags & 48 == 48),
                         "each automation trigger requires its own enabled and observed bits for mask \(flags)")
        }
    }

    private static func metadata(_ suite: TestSuite) {
        let preview = LPLinkMetadata()
        let destination = "https://example.com/Article?utm_content=x&keep=y"
        preview.originalURL = URL(string: "https://youtu.be/abc?si=share&t=5")
        preview.url = URL(string: destination)
        let bytes = try? NSKeyedArchiver.archivedData(withRootObject: preview, requiringSecureCoding: true)
        let edited = URLCleanerLinkMetadata.rewrite(bytes, matching: destination, rules: .none)
        guard case let .preserved(data) = edited,
              let decoded = try? NSKeyedUnarchiver.unarchivedObject(ofClass: LPLinkMetadata.self, from: data)
        else {
            suite.expect(false, "matching the redirect destination should preserve metadata")
            return
        }
        suite.expect(decoded.originalURL?.absoluteString == "https://youtu.be/abc?t=5"
                     && decoded.url?.absoluteString == "https://example.com/Article?keep=y",
                     "a destination match still cleans the source with its own host rules")
    }

    private static func processes(_ suite: TestSuite) {
        let cancellation = BoundedProcessCancellation()
        cancellation.cancel()
        let absent = BoundedProcessRunner.run("/bin/echo", ["ignored"], timeout: 5, maxOutputBytes: 10,
                                              environment: [:], cancellation: cancellation)
        suite.expect(absent.status == -1 && !absent.timedOut && absent.output.isEmpty,
                     "cancellation before launch is distinct from a timeout")
        let args = ["-c", "printf abc; printf def >&2; exit 9"]
        let normal = BoundedProcessRunner.run("/bin/sh", args, timeout: 5, maxOutputBytes: 4, environment: [:])
        let separate = BoundedProcessRunner.runInNewSession("/bin/sh", args, timeout: 5,
                                                           maxOutputBytes: 4, environment: [:])
        for result in [normal, separate] {
            suite.expect(result.status == 9 && !result.timedOut && result.output == Data("abcd".utf8),
                         "a nonzero exit retains exactly the bounded prefix across both output streams")
        }
    }
}
