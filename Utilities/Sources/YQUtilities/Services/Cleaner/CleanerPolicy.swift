// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: derive visibility and selection from the same cache policy.

import Foundation

/// Every judgment call of the cleaner in one place: what starts checked in
/// the review list and what never even appears. The rule of thumb is that a
/// find is pre checked only when the evidence is strong and rebuilding the
/// data is cheap; anything based on guessing starts unchecked and waits for
/// the user's eye.
enum CleanerPolicy {
    /// Leftovers are an educated guess against the installed apps oracle, so
    /// they start unchecked and the interface explains what they are.
    static let precheckLeftovers = false

    /// An orphaned startup item needs two independent signals (every
    /// executable gone AND no living owner for its label), so these start
    /// checked; they are the ghosts in Login Items and Extensions.
    static let precheckLoginItems = true

    /// Logs are diagnostic text apps rewrite freely.
    static let precheckLogs = true

    /// Paths relative to the home folder. Restoring debug symbols requires
    /// reconnecting the physical device, so these folders always need review.
    private static let deviceSupportPaths = [
        "/Library/Developer/Xcode/iOS DeviceSupport",
        "/Library/Developer/Xcode/watchOS DeviceSupport",
        "/Library/Developer/Xcode/tvOS DeviceSupport",
    ]
    static let derivedDataPath = "/Library/Developer/Xcode/DerivedData"
    static let developerJunkPaths = [
        derivedDataPath,
        "/Library/Developer/Xcode/DocumentationCache",
        "/Library/Developer/CoreSimulator/Caches",
    ] + deviceSupportPaths

    /// Removing DerivedData during a build can interrupt Xcode's work.
    static func precheckDeveloperPath(_ path: String, xcodeRunning: Bool) -> Bool {
        if deviceSupportPaths.contains(path) { return false }
        return path != derivedDataPath || !xcodeRunning
    }

    /// Device backups are the user's safety net: enormous, ancient, and the
    /// other classic tenant of "Other" storage, but never a machine's call
    /// to delete. Every find waits unchecked for the user's eye.
    static let precheckDeviceBackups = false

    /// Forgotten screenshots sit in the user's own folders, so they are
    /// only ever offered, never pre checked: the size is the useful part.
    static let precheckScreenshots = false

    /// Rows an open group of results draws at first, and how many more each
    /// request adds. Small enough that opening a group of thousands stays
    /// instant, large enough to cover what anyone reviews by eye.
    static let resultRowPage = 100

    static func resultRowLimit(extraPages: Int) -> Int {
        let pages = max(0, min(extraPages, Int.max / resultRowPage - 1))
        return resultRowPage * (pages + 1)
    }

    /// How long a screenshot must go untouched to count as forgotten. Zero
    /// turns the search off.
    static let screenshotAgeChoices = [7, 14, 30, 60, 90]
    static let defaultScreenshotAgeDays = 30

    static func sanitizedScreenshotAgeDays(_ raw: Int) -> Int {
        raw <= 0 ? 0 : min(raw, 3650)
    }

    /// Cache folders that never appear in the list at all: this app's own
    /// data and entries known to break things when removed (audio output
    /// loss, blank Settings panels, service sign outs, plugin licensing),
    /// each learned the hard way by the cleaners that came before.
    private static let hiddenCachePrefixes = [
        "com.yqsoftware.utilities",
        "CloudKit", "com.apple.bird",
        "com.apple.coreaudio", "com.apple.audio.", "coreaudiod",
        "com.apple.systempreferences", "com.apple.controlcenter",
        "com.apple.finder", "com.apple.dock",
        "com.apple.FontRegistry", "com.apple.ATS",
        "com.apple.akd", "com.apple.AuthKit",
        "com.paceap.", "com.native-instruments", "com.fabfilter",
        // This cache also holds installed customizations that cannot be rebuilt.
        "com.spotify.client",
    ]

    /// Third party caches whose content the user paid bandwidth or setup
    /// for (offline media, model and browser downloads): shown, never pre
    /// checked.
    private static let sensitiveCachePrefixes = [
        "ms-playwright",
    ]

    private enum CacheDisposition { case hidden, optional, selected }

    private static func cacheDisposition(_ name: String, audioPluginIDs: Set<String>) -> CacheDisposition {
        let key = name.lowercased()
        if key.hasSuffix(".localized") || hiddenCachePrefixes.contains(where: { key.hasPrefix($0.lowercased()) }) {
            return .hidden
        }
        let identifier = CleanerSupport.looksLikeBundleID(name)
        if identifier && !audioPluginIDs.isEmpty && CleanerSupport.isOwned(candidate: name, byInstalled: audioPluginIDs) {
            return .hidden
        }
        if sensitiveCachePrefixes.contains(where: { key.hasPrefix($0.lowercased()) }) { return .optional }
        let selected = identifier ? !key.hasPrefix("com.apple.") : safePlainNameCaches.contains(key)
        return selected ? .selected : .optional
    }

    static func isExcludedCacheEntry(_ name: String, audioPluginIDs: Set<String> = []) -> Bool {
        cacheDisposition(name, audioPluginIDs: audioPluginIDs) == .hidden
    }

    /// Plain named cache folders known to be pure downloads or build junk;
    /// anything plain named outside this list stays unchecked because bare
    /// names cannot be attributed (some are the system's own, like the maps
    /// tile cache).
    private static let safePlainNameCaches: Set<String> = [
        "homebrew", "pip", "node-gyp", "yarn", "npm", "google",
        "electron", "cypress", "typescript", "puppeteer",
    ]

    /// Apple's own caches are safe to remove but the system rebuilds them
    /// eagerly (slower first launches, re indexing), so they are listed for
    /// the willing and pre checked for nobody. Third party caches start
    /// checked unless they hold content worth keeping, and plain named
    /// folders only when they are known download or build caches.
    static func precheckCacheEntry(_ name: String, audioPluginIDs: Set<String> = []) -> Bool {
        cacheDisposition(name, audioPluginIDs: audioPluginIDs) == .selected
    }
}
