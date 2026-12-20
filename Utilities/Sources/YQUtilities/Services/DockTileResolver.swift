// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20. Prepare tile identities and completeness before reconciling process history.

import AppKit
import ApplicationServices

/// Turns a Dock tile into the process it stands for.
///
/// Matching a tile's AXURL against `bundleURL` is enough for the ordinary app,
/// which owns exactly one process. It collapses apps that run as several
/// separate processes: each instance gets its own tile, yet every tile reports
/// the same bundle URL, so clicking any of them acted on whichever instance the
/// workspace happened to list first and the other instances were unreachable
/// from the Dock.
///
/// Both the Dock click tap and the Dock preview hit test resolve through here,
/// so a preview panel opened over one tile and a click on that tile always mean
/// the same process. Pairings are remembered between lookups, so a tile keeps
/// its process when it is dragged elsewhere in the Dock.
enum DockTileResolver {
    /// The instance behind the tile at `index` of `items`, the Dock's own item
    /// list the caller is already walking.
    static func application(forTileAt index: Int,
                            in items: [AXUIElement],
                            bundlePath: String) -> NSRunningApplication? {
        guard items.indices.contains(index) else { return nil }
        let result = resolve(items[index], path: bundlePath, siblings: { items })
        if case let .instance(app) = result { return app }
        return nil
    }

    /// What an element found by AX hit testing stands for.
    enum TileResolution {
        /// No tile of a running app, so the caller keeps whatever fallback it
        /// had.
        case unknown
        /// A tile that none of its app's running processes stands behind
        /// right now: one kept in the Dock after its instance quit while
        /// another runs on, or one whose instance is still launching. A
        /// fallback by name would land on another process, so the caller shows
        /// nothing.
        case unpaired
        case instance(NSRunningApplication)
    }

    /// The instance behind a tile a caller found by AX hit testing, which leaves
    /// it holding an element rather than a place in a list.
    static func resolution(forTile tile: AXUIElement) -> TileResolution {
        guard let url = readURL(tile).url else { return .unknown }
        return resolve(tile, path: url.standardizedFileURL.path) { dockItems(holding: tile) }
    }

    // Both entry points use the same pairing policy. Only fetch siblings
    // when ambiguity requires more than one AX read.
    private static func resolve(_ tile: AXUIElement, path: String,
                                siblings: () -> [AXUIElement]?) -> TileResolution {
        let apps = runningInstances(bundlePath: path)
        guard let first = apps.first else { return .unknown }
        if apps.count == 1 {
            return soleInstanceIsBehind(tile, bundlePath: path, items: siblings) ? .instance(first) : .unpaired
        }

        let list = siblings().map { tiles(in: $0, bundlePath: path, including: tile) }
        guard let match = instance(forTile: tile, amongTiles: list, instances: apps, bundlePath: path)
        else { return .unpaired }
        return .instance(match)
    }

    /// The Dock's item list a hit-tested tile sits in. Read only for a bundle
    /// with several instances or a tile that reads not running, so the extra
    /// AXParent and AXChildren reads stay off the ordinary path.
    private static func dockItems(holding tile: AXUIElement) -> [AXUIElement]? {
        guard let parent = elementAttribute(tile, kAXParentAttribute as String),
              stringAttribute(parent, kAXRoleAttribute as String) == "AXList"
        else { return nil }
        return elementArray(parent, kAXChildrenAttribute as String)
    }

    /// Whether the one running instance of the bundle stands behind `tile`.
    /// `items` reads the Dock list holding it, which only a tile that reads
    /// not running needs.
    private static func soleInstanceIsBehind(_ tile: AXUIElement,
                                             bundlePath: String,
                                             items: () -> [AXUIElement]?) -> Bool {
        DockClickSupport.soleInstanceIsBehindTile(
            tileReadsRunning: readRunning(tile).isRunning,
            anotherTileReadsRunning: {
                guard let list = items() else { return false }
                return tiles(in: list, bundlePath: bundlePath, including: tile).tiles
                    .contains { !CFEqual($0, tile) }
            })
    }

    /// Every live, regular process running this exact bundle. Only regular apps
    /// get a tile, so this filter matches the tile set the ordinal counts.
    private static func runningInstances(bundlePath: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated
                && $0.bundleURL?.standardizedFileURL.path == bundlePath
        }
    }

    /// The tiles of one bundle in Dock order, and whether every item in the
    /// list answered. A list with a tile missing pairs the rest by the wrong
    /// order, so it serves the lookup at hand but is never remembered.
    private struct TileList {
        var tiles: [AXUIElement] = []
        var complete = true
    }

    /// Reads AXURL from the Dock for every item, and AXIsApplicationRunning for
    /// the tiles of this bundle, which only apps with several instances, or a
    /// tile that reads not running, pay for. A tile kept in the Dock after its
    /// instance quit shows no running app and takes no instance, so it cannot
    /// push the running tiles out of launch order. The tile being resolved
    /// counts whatever its URL read says this time.
    private static func tiles(in items: [AXUIElement],
                              bundlePath: String,
                              including tile: AXUIElement) -> TileList {
        func belongsToBundle(_ item: AXUIElement, complete: inout Bool) -> Bool {
            if CFEqual(item, tile) { return true }
            let path = readURL(item)
            if !path.answered { complete = false }
            return path.url?.standardizedFileURL.path == bundlePath
        }

        var result = TileList()
        for item in items where belongsToBundle(item, complete: &result.complete) {
            let status = readRunning(item)
            result.complete = result.complete && status.answered
            if status.isRunning { result.tiles.append(item) }
        }
        return result
    }

    /// A tile's element, compared the way the accessibility API compares them.
    private struct TileKey: Equatable {
        let element: AXUIElement
        static func == (lhs: TileKey, rhs: TileKey) -> Bool { CFEqual(lhs.element, rhs.element) }
    }

    /// The pairings last made for each bundle, kept so a dragged tile keeps
    /// its process. The click tap and the preview hit test both land here and
    /// need not share a thread.
    private static let pairingLock = NSLock()
    private static var pairings: [String: [DockTilePairing<TileKey>]] = [:]

    private static func instance(forTile tile: AXUIElement,
                                 amongTiles list: TileList?,
                                 instances: [NSRunningApplication],
                                 bundlePath: String) -> NSRunningApplication? {
        let described = instances.map {
            DockAppInstance(pid: $0.processIdentifier,
                            launchTime: DockClickSupport.launchTime(
                                processStartMicroseconds: KillProcessService.startTime(for: $0.processIdentifier),
                                launchDate: $0.launchDate))
        }
        let hit = TileKey(element: tile)
        let keys = list?.tiles.map(TileKey.init(element:)) ?? [hit]
        let complete = list?.complete == true
        let stable = DockClickSupport.canPairByOrder(tileCount: keys.count, instanceCount: described.count,
                                                    complete: complete)
        // Only the read and potential replacement of this bundle's history
        // need serialization. An incomplete list may reuse a previous pair.
        let selected: pid_t? = pairingLock.withLock {
            let matches = DockClickSupport.pairTiles(keys, instances: described,
                                                     previous: pairings[bundlePath] ?? [], complete: complete)
            if stable { pairings[bundlePath] = matches }
            return matches.first { $0.tile == hit }?.pid
        }
        guard let selected else { return nil }
        return instances.first { $0.processIdentifier == selected }
    }

    // MARK: - Accessibility reads

    private static func query(_ element: AXUIElement, _ name: String) -> (value: CFTypeRef?, answered: Bool) {
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &raw)
        if status == .success { return (raw, true) }
        return (nil, status == .noValue || status == .attributeUnsupported)
    }

    private static func elementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = query(element, attribute).value,
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func elementArray(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        query(element, attribute).value as? [AXUIElement]
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        query(element, attribute).value as? String
    }

    /// Whether a tile shows a running app, and whether the read answered. A
    /// tile that cannot say is counted as running, which is how every tile was
    /// counted before.
    private static func readRunning(_ element: AXUIElement) -> (isRunning: Bool, answered: Bool) {
        let response = query(element, "AXIsApplicationRunning")
        return (response.value as? Bool ?? true, response.answered)
    }

    /// An element's AXURL, and whether the read answered at all. Separators
    /// and minimized windows have no URL, which is an answer; a timeout is not.
    private static func readURL(_ element: AXUIElement) -> (url: URL?, answered: Bool) {
        let response = query(element, kAXURLAttribute)
        guard let raw = response.value, CFGetTypeID(raw) == CFURLGetTypeID()
        else { return (nil, response.answered) }
        return ((raw as! CFURL) as URL, true)
    }
}
