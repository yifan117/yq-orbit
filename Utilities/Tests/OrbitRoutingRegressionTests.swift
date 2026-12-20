// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitRoutingRegressionTests {
    static func run(_ suite: TestSuite) {
        for provider in AgentProvider.allCases {
            let reader = provider.reader
            suite.expect(reader.needsHistory(at: 0) == (provider == .copilot),
                         "only Copilot starts with a history scan")
            suite.expect(!reader.needsHistory(at: 1) && !reader.needsHistory(at: UInt64.max),
                         "a resumed reader honours its offset")
        }
        camera(suite)
        maximizer(suite)

        var windows = WindowActivationRetention()
        for _ in 0..<2 {
            suite.expect(!windows.release() && windows.count == 0, "unbalanced releases leave no debt")
            for i in 0..<3 {
                suite.expect(windows.retain() == (i == 0) && windows.count == i + 1,
                             "only the first retained window starts the interval")
            }
            for i in (0..<3).reversed() {
                suite.expect(windows.release() == (i == 0) && windows.count == i,
                             "only the last released window ends the interval")
            }
        }
    }

    private final class CameraDefaults: UserDefaults {
        var enabled = Set<String>()
        var hidden = ""
        override func bool(forKey key: String) -> Bool { enabled.contains(key) }
        override func string(forKey key: String) -> String? {
            key == DefaultsKey.notchHiddenModules ? hidden : "camera,music,camera"
        }
    }

    private static func camera(_ suite: TestSuite) {
        let defaults = CameraDefaults()
        let keys = [AppFeature.notch.availabilityKey, AppFeature.cameraPreview.availabilityKey,
                    DefaultsKey.notchEnabled, DefaultsKey.notchCameraEnabled]
        for mask in 0..<32 {
            defaults.enabled = Set(keys.indices.compactMap { mask & (1 << $0) == 0 ? nil : keys[$0] })
            defaults.hidden = mask & 16 == 0 ? "music" : "camera"
            suite.expect(NotchCameraSupport.canPresent(expanded: true, selected: .camera, appPanel: false,
                                                       captureControls: false, in: defaults) == (mask == 15),
                         "camera visibility respects every setting even with duplicate saved modules (\(mask))")
        }

        let cancelled = CameraPreviewRequest()
        let next = CameraPreviewRequest()
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            cancelled.cancel()
            suite.expect(cancelled.isCancelled, "a second cancellation never reopens a request")
        }
        suite.expect(!next.isCancelled, "cancelling an old camera request leaves its replacement alone")
        suite.expect(CameraPreviewLayout.videoSize(in: CGSize(width: 15, height: 59.5)) == CGSize(width: 0, height: 43.5)
                     && CameraPreviewLayout.videoSize(in: CGSize(width: 39, height: 16)) == CGSize(width: 23, height: 0),
                     "the video inset clamps each dimension independently")
    }

    private static func maximizer(_ suite: TestSuite) {
        let entries = ["", "  org.example.game\n", "org.example.game", " /trim ", "/path with space "]
        let canonical = Defaults.sanitizedBundleIdentifierList(entries)
        for id in ["", "org.example.game", "ORG.EXAMPLE.GAME", "/trim", "/path with space", "/path with space "] {
            suite.expect(WindowMaximizerSupport.excludes(bundleIdentifier: id, excludedBundleIdentifiers: entries)
                         == canonical.contains(id), "maximiser exclusions follow stored identities for '\(id)'")
        }
        let target = CGSize(width: 300.25, height: 210)
        let limit = CGSize(width: 300.75, height: 210.5)
        suite.expect(!WindowMaximizerSupport.overshoots(limit, target: target), "half a point is allowed on both axes")
        for actual in [CGSize(width: limit.width.nextUp, height: 0), CGSize(width: 0, height: limit.height.nextUp)] {
            suite.expect(WindowMaximizerSupport.overshoots(actual, target: target),
                         "crossing either boundary by one representable step counts")
        }
        suite.expect(WindowMaximizerSupport.approachOrigin(for: CGPoint(x: -80, y: -0.5), tolerance: 2.25)
                     == CGPoint(x: -82.25, y: -2.75), "approach points stay in the target display's coordinates")
    }
}
