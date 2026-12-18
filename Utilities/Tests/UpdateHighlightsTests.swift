// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// Lay out the interactive highlights
/// on short displays in every language. No visible window or app settings change.
enum UpdateHighlightsTests {
    final class L10n: ObservableObject {
        static let shared = L10n()
        @Published var language = AppLanguage.enUS
        var s: Strings { LocalizationTests.languages.first { $0.0 == language }!.1 }
    }

    enum NSScreen {
        static let pointerVisibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    }

    static func run(_ suite: TestSuite) {
        let displays = [CGSize(width: 1440, height: 900), CGSize(width: 1024, height: 640),
                        CGSize(width: 800, height: 480), CGSize(width: 520, height: 360)]
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            let highlights = UpdateHighlightsView(onSelect: { _ in }, onFinish: {}).rows()
            suite.expect(highlights.map(\.destination) == UpdateHighlightsView.Destination.allCases
                         && highlights.map(\.title) == Array(UtilityWords.labels(language).prefix(3)) + ["Orbit"]
                         && highlights[0].detail.contains(String(AppFeature.selectable.count))
                         && highlights[2].detail.contains("⌘K"),
                         "highlights match the active catalogue and navigation in \(language.rawValue)")
            for display in displays {
                autoreleasepool {
                    let controller = NSHostingController(rootView: UpdateHighlightsView(availableSize: display, onSelect: { _ in }, onFinish: {}))
                    controller.sizingOptions = .preferredContentSize
                    let window = NSPanel(contentViewController: controller)
                    window.styleMask = [.titled, .closable, .fullSizeContentView]
                    window.titlebarAppearsTransparent = true
                    window.titleVisibility = .hidden
                    window.isReleasedWhenClosed = false
                    defer { window.close() }
                    let host = controller.view
                    host.layoutSubtreeIfNeeded()
                    window.setContentSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                    let context = "\(language.rawValue), \(display)"
                    suite.expect(host.frame.width > 0 && host.frame.height > 0
                                 && window.frame.width <= display.width
                                 && window.frame.height <= display.height,
                                 "the Orbit window, including its title bar, fits the usable display: \(context)")
                }
            }
        }
        suite.expect(OrbitIslandLink.allCases.map { $0.url.absoluteString } ==
                     ["orbit-mac://island/appearance", "orbit-mac://island/tabs", "orbit-mac://island/tools"],
                     "every action opens a known Orbit destination")
        suite.expect(OrbitIslandLink.host(for: URL(fileURLWithPath: "/Applications/Fake.app")) == nil,
                     "a standalone helper never launches an unrelated handler")
        let host = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".app")
        let nested = host.appendingPathComponent("Contents/Helpers/Orbit Utilities.app")
        do {
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: host) }
            let info = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": "com.yifan117.Orbit", "CFBundlePackageType": "APPL"],
                format: .xml, options: 0)
            try info.write(to: host.appendingPathComponent("Contents/Info.plist"))
            suite.expect(OrbitIslandLink.host(for: nested)?.path == host.path,
                         "the bundled helper opens its own copy of Orbit")
        } catch {
            suite.expect(false, "create a temporary Orbit bundle for navigation: \(error)")
        }
        let domain = "com.yqsoftware.utilities.tests.orbit-island." + UUID().uuidString
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        suite.expect(!AppPermission.companionPermissions.contains(.calendar)
                     && !AppPermission.companionPermissions.contains(.automationPlayback)
                     && AppPermission.companionPermissions.contains(.audioCapture),
                     "Access offers the mixer permission without island-only requests")
        let retired = AppFeature.features(in: .dynamicIsland)
        for feature in retired { prefs.set(true, forKey: feature.availabilityKey) }
        prefs.set(true, forKey: DefaultsKey.notchEnabled)
        prefs.set(true, forKey: AppFeature.mixer.availabilityKey)
        // The argument domain is shared across suites within this process.
        let savedArguments = prefs.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { prefs.setVolatileDomain(savedArguments, forName: UserDefaults.argumentDomain) }
        AppFeature.restrictCompanionFeatures(in: prefs)
        prefs.set(true, forKey: DefaultsKey.notchEnabled)
        suite.expect(!NotchSupport.isEnabled(in: prefs)
                     && retired.allSatisfy { !$0.isAvailable(in: prefs) && !AppFeature.selectable.contains($0) }
                     && AppFeature.mixer.isAvailable(in: prefs),
                     "restoring old preferences cannot launch a second island or affect the mixer")
        suite.expect(prefs.persistentDomain(forName: domain)?[DefaultsKey.notchEnabled] as? Bool == true,
                     "retirement leaves old settings intact")
    }
}
