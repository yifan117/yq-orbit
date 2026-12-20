// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import CoreServices
import Foundation

/// The other names macOS itself knows an app by.
///
/// Spotlight keeps a list of aliases for every bundle, and no key inside an
/// app's own Info.plist exposes them. Without those aliases the bar can only
/// find an app by the name written under its icon, which is not always the
/// name the person learned.
///
/// Nothing here runs while the bar is closed, and nothing is written to disk.
enum SpotlightNames {
    /// The attribute is real and documented in `MDItem.h`, but no constant is
    /// exported for it, so it is named directly.
    private static let attribute = "kMDItemAlternateNames" as CFString

    private struct Entry {
        let modified: Date?
        let names: [String]
    }

    private static let lock = NSLock()
    private static var cache: [String: Entry] = [:]

    /// The aliases of every bundle handed in, keyed by path, with the bundles
    /// that have none left out.
    ///
    /// One Spotlight round trip costs about a millisecond, and the app scan
    /// runs again every time the bar opens, so an answer is reused until the
    /// bundle itself changes. Each pass keeps only what it looked at, so an
    /// app that was removed leaves the cache with it instead of the cache
    /// growing for as long as the app runs.
    /// The same apps, each carrying the other names macOS knows it by. The
    /// enrichment lives here rather than in the scan itself, so the pickers
    /// that only want a list of apps never pay Spotlight for aliases nobody
    /// is going to type into them.
    static func enriching(_ apps: [InstalledApps.InstalledApp]) -> [InstalledApps.InstalledApp] {
        let found = names(forBundlesAt: apps.map(\.url))
        guard !found.isEmpty else { return apps }
        return apps.map { app in
            guard let names = found[app.url.standardizedFileURL.path] else { return app }
            var enriched = app
            enriched.alternateNames = names
            return enriched
        }
    }

    static func names(forBundlesAt urls: [URL]) -> [String: [String]] {
        let previous = lock.withLock { cache }
        // Use the new cache as the sole per-scan index. Negative lookups
        // stay available for reuse, but never appear in search results.
        var refreshed = [String: Entry](minimumCapacity: urls.count)
        for url in urls {
            let key = url.standardizedFileURL.path
            if refreshed[key] != nil { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let stamp = values?.contentModificationDate
            if let hit = previous[key], hit.modified == stamp {
                refreshed[key] = hit
            } else {
                refreshed[key] = Entry(modified: stamp, names: read(atPath: key, url: url))
            }
        }
        lock.withLock { cache = refreshed }
        return refreshed.compactMapValues { $0.names.isEmpty ? nil : $0.names }
    }

    private static func read(atPath path: String, url: URL) -> [String] {
        guard let item = MDItemCreate(nil, path as CFString),
              let raw = MDItemCopyAttribute(item, attribute) as? [String]
        else { return [] }
        return SpotlightNamesSupport.usableAlternateNames(
            raw,
            displayName: url.deletingPathExtension().lastPathComponent,
            fileName: url.lastPathComponent)
    }
}
