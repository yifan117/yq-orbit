// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rework catalog resolution, pagination and wallpaper store traversal.

import Foundation

/// Lets a folder scan publish only while its gallery is open and it is the
/// latest scan. The scan reads this from a worker queue while the UI changes
/// visibility on the main thread.
final class WallpaperGalleryLifecycle {
    private let lock = NSLock()
    private var viewers = Set<UUID>()
    private var generation = UUID()

    var isVisible: Bool { lock.withLock { !viewers.isEmpty } }

    func begin(_ viewer: UUID) { lock.withLock { _ = viewers.insert(viewer) } }

    /// A closing panel cancels work only when no other gallery is still open.
    @discardableResult
    func end(_ viewer: UUID) -> Bool {
        lock.withLock {
            guard viewers.remove(viewer) != nil, viewers.isEmpty else { return false }
            generation = UUID()
            return true
        }
    }

    func endAll() {
        lock.withLock {
            viewers.removeAll()
            generation = UUID()
        }
    }

    @discardableResult
    func invalidate() -> UUID {
        lock.withLock {
            generation = UUID()
            return generation
        }
    }

    func accepts(_ token: UUID) -> Bool {
        lock.withLock { !viewers.isEmpty && generation == token }
    }
}

/// Catalog / filter / store-patch helpers. No AppKit (test harness).
enum WallpaperSupport {
    enum Source: String, Equatable {
        case apple
        case own
    }

    enum Filter: String, CaseIterable, Identifiable {
        case all
        case own
        case apple

        var id: String { rawValue }
    }

    struct Entry: Equatable, Identifiable {
        let id: String
        let imageURL: URL
        let previewURL: URL
        let title: String
        let source: Source
    }

    static let appleDesktopPicturesPath = "/System/Library/Desktop Pictures"
    static let appleDesktopPicturesURL = URL(fileURLWithPath: appleDesktopPicturesPath,
                                             isDirectory: true)

    static let imageExtensions: Set<String> = [
        "heic", "jpg", "jpeg", "png", "tif", "tiff", "gif", "bmp", "webp",
    ]

    static func isStillImageURL(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    static func title(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    // top-level stills + .madesktop → thumbnail HEIC
    static func enumerateAppleEntries(
        at root: URL = appleDesktopPicturesURL,
        fileManager: FileManager = .default
    ) -> [Entry] {
        let children = (try? fileManager.contentsOfDirectory(atPath: root.path)) ?? []
        var assets = Set<String>()
        let catalog: [Entry] = children.compactMap { name in
            guard name.first != ".",
                  let entry = resolveAppleStill(at: root.appendingPathComponent(name),
                                                root: root, fileManager: fileManager),
                  assets.insert(entry.imageURL.standardizedFileURL.path).inserted else { return nil }
            return entry
        }
        return catalog.sorted(by: precedes)
    }

    private static func precedes(_ lhs: Entry, _ rhs: Entry) -> Bool {
        lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }

    static func resolveAppleStill(at url: URL,
                                  root: URL = appleDesktopPicturesURL,
                                  fileManager: FileManager = .default) -> Entry? {
        let name = title(for: url)
        let packaged = url.pathExtension.lowercased() == "madesktop"
        guard packaged || isStillImageURL(url) else { return nil }
        let asset = packaged
            ? root.appendingPathComponent(".wallpapers", isDirectory: true)
                .appendingPathComponent(name, isDirectory: true).appendingPathComponent(name + ".heic")
            : url
        // A thumbnail by itself cannot be applied as a full-size still.
        guard fileManager.fileExists(atPath: asset.path) else { return nil }
        var preview = asset
        if packaged {
            let preferred = madesktopThumbnailPath(at: url).map { URL(fileURLWithPath: $0) }
            let fallback = root.appendingPathComponent(".thumbnails", isDirectory: true)
                .appendingPathComponent(name + ".heic")
            preview = [preferred, fallback].compactMap { $0 }.first {
                fileManager.fileExists(atPath: $0.path)
            } ?? asset
        }
        return Entry(id: url.standardizedFileURL.path, imageURL: asset,
                     previewURL: preview, title: name, source: .apple)
    }

    static func madesktopThumbnailPath(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data,
                                                                      options: [],
                                                                      format: nil)
                as? [String: Any],
              let path = plist["thumbnailPath"] as? String,
              !path.isEmpty
        else { return nil }
        return path
    }

    static func images(inFolder folder: URL,
                       fileManager: FileManager = .default,
                       shouldContinue: () -> Bool = { true }) -> [URL] {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
        ]
        guard let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var images = [URL]()
        while let next = enumerator.nextObject() {
            guard let child = next as? URL else { continue }
            guard shouldContinue() else { return [] }
            // The enumerator doesn't descend into symlinks. Calling
            // skipDescendants on one can skip its remaining siblings.
            guard let metadata = try? child.resourceValues(forKeys: keys),
                  metadata.isSymbolicLink != true else { continue }
            switch (metadata.isPackage, metadata.isRegularFile) {
            case (true, _): enumerator.skipDescendants()
            case (_, true) where isStillImageURL(child): images.append(child)
            default: break
            }
        }
        return images.sorted { lhs, rhs in
            lhs.lastPathComponent.localizedCaseInsensitiveCompare(rhs.lastPathComponent) == .orderedAscending
        }
    }

    static func ownEntries(from urls: [URL]) -> [Entry] {
        var visited = Set<String>()
        return urls.compactMap { url in
            let identity = url.standardizedFileURL.path
            guard visited.insert(identity).inserted else { return nil }
            return Entry(id: identity, imageURL: url, previewURL: url,
                         title: title(for: url), source: .own)
        }
    }

    static func merge(apple: [Entry], own: [Entry]) -> [Entry] {
        var occupied = Set(apple.map(\.id))
        let additional = own.filter { occupied.insert($0.id).inserted }
        return (apple + additional).sorted(by: precedes)
    }

    static func filtered(_ entries: [Entry], by filter: Filter) -> [Entry] {
        switch filter {
        case .all: return entries
        case .own: return entries.filter { $0.source == .own }
        case .apple: return entries.filter { $0.source == .apple }
        }
    }

    static let pageSize = 24

    static func pageCount(itemCount: Int, pageSize: Int = pageSize) -> Int {
        if itemCount == 0 { return 0 }
        guard itemCount > 0, pageSize > 0 else { return 1 }
        return 1 + (itemCount - 1) / pageSize
    }

    static func clampedPage(_ page: Int, itemCount: Int, pageSize: Int = pageSize) -> Int {
        max(1, min(page, pageCount(itemCount: itemCount, pageSize: pageSize)))
    }

    static func pageSlice<T>(_ items: [T], page: Int, pageSize: Int = pageSize) -> [T] {
        guard pageSize > 0 else { return [] }
        let index = clampedPage(page, itemCount: items.count, pageSize: pageSize) - 1
        return Array(items.dropFirst(index * pageSize).prefix(pageSize))
    }

    static func targetScreenIDs(allDisplays: Bool,
                                screenIDs: [UInt32],
                                pointerScreenID: UInt32?) -> [UInt32] {
        if allDisplays { return screenIDs }
        if let pointerScreenID, screenIDs.contains(pointerScreenID) {
            return [pointerScreenID]
        }
        return screenIDs.first.map { [$0] } ?? []
    }

    static let systemWallpaperSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension"
    )

    // MARK: - WallpaperAgent store

    // Choice.Configuration bplist
    static func imageFileConfigurationData(for imageURL: URL) -> Data? {
        let payload: [String: Any] = [
            "type": "imageFile",
            "url": ["relative": imageURL.absoluteString],
        ]
        return try? PropertyListSerialization.data(fromPropertyList: payload,
                                                   format: .binary,
                                                   options: 0)
    }

    // Fill Screen = Crop in EncodedOptionValues
    static func fillScreenOptionValuesData() -> Data? {
        let payload: [String: Any] = [
            "values": [
                "placement": [
                    "picker": ["_0": ["id": "Crop"]],
                ],
            ],
        ]
        return try? PropertyListSerialization.data(fromPropertyList: payload,
                                                   format: .binary,
                                                   options: 0)
    }

    // stamp the still into every wallpaper slot (AllSpaces / Displays / Spaces).
    // unknown layouts return false so AppKit current-space apply stays the fallback.
    @discardableResult
    static func patchStoreRoot(_ root: inout [String: Any],
                               imageURL: URL,
                               now: Date = Date()) -> Bool {
        guard let configuration = imageFileConfigurationData(for: imageURL),
              let options = fillScreenOptionValuesData()
        else { return false }

        // Sonoma+ store always has this container; inventing it rewrites unsupported shapes
        guard var allSpaces = root["AllSpacesAndDisplays"] as? [String: Any] else { return false }

        let slot: [String: Any] = [
            "Content": [
                "Choices": [[
                    "Provider": "com.apple.wallpaper.choice.image",
                    "Files": [] as [Any],
                    "Configuration": configuration,
                ]],
                "Shuffle": "$null",
                "EncodedOptionValues": options,
            ] as [String: Any],
            "LastSet": now,
            "LastUse": now,
        ]

        guard patchWallpaperSlot(&allSpaces, slot: slot) else { return false }
        root["AllSpacesAndDisplays"] = allSpaces

        // Commit each top-level section only after all of its children validate.
        typealias Node = [String: Any]
        func update(_ node: inout Node, key: String, using patch: (inout Node) -> Bool) -> Bool {
            guard let value = node[key] else { return true }
            guard var child = value as? Node, patch(&child) else { return false }
            node[key] = child
            return true
        }
        func install(_ node: inout Node) -> Bool { patchWallpaperSlot(&node, slot: slot) }
        func displays(_ node: inout Node) -> Bool {
            update(&node, key: "Displays") { group in
                for id in group.keys {
                    guard update(&group, key: id, using: install) else { return false }
                }
                return true
            }
        }
        func space(_ node: inout Node) -> Bool {
            update(&node, key: "Default", using: install) && displays(&node)
        }
        guard displays(&root), update(&root, key: "Spaces", using: { group in
            for id in group.keys {
                guard update(&group, key: id, using: space) else { return false }
            }
            return true
        }) else { return false }
        return update(&root, key: "SystemDefault", using: install)
    }

    // System Settings stills (Sonoma+) write Type=linked + Linked on
    // AllSpacesAndDisplays and SystemDefault, with Content.Choices Provider
    // com.apple.wallpaper.choice.image and an imageFile Configuration blob.
    // Captured from a store that only System Settings wrote (no YQUtilities bak).
    // Index.plist has no screen saver keys; that choice lives outside this store,
    // so replacing Linked does not rewrite a screen saver slot here.
    // Desktop is the older individual/idle slot. Key off Type so a leftover
    // Linked key on an individual container cannot steal the Desktop slot.
    @discardableResult
    static func patchWallpaperSlot(_ container: inout [String: Any],
                                   slot: [String: Any]) -> Bool {
        switch container["Type"] as? String {
        case "linked":
            if let existing = container["Linked"], !(existing is [String: Any]) { return false }
            container["Desktop"] = nil
            container["Linked"] = slot
            return true
        case "individual": break
        case let kind:
            let canCreate = kind != nil && !(container["Linked"] is [String: Any])
            guard canCreate || container["Desktop"] is [String: Any] else { return false }
        }
        container["Desktop"] = slot
        return true
    }
}
