// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate gallery scanning from display and store application.

import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

/// Apple stills + bookmarked own images. Apply-all hits WallpaperAgent's store.
final class WallpaperService: ObservableObject {
    static let shared = WallpaperService()

    struct OwnSource: Identifiable, Equatable {
        let id: String
        let title: String
        let isFolder: Bool
        let isReachable: Bool
        let bookmark: Data
    }

    @Published private(set) var entries: [WallpaperSupport.Entry] = []
    @Published private(set) var ownSources: [OwnSource] = []
    @Published private(set) var filter: WallpaperSupport.Filter = .all
    @Published private(set) var lastError: String?
    @Published private(set) var appliedPath: String?
    @Published private(set) var isLoading = false
    // true while materializing an iCloud still or finishing apply
    @Published private(set) var isApplying = false
    @Published private(set) var isDownloading = false
    // bumps when thumb generation changes so cell .task restarts
    @Published private(set) var thumbEpoch = 0

    private var ownBookmarks: [Data] = []
    // folder-child paths the user hid from the gallery (files stay on disk)
    private var excludedOwnPaths: Set<String> = []
    // file bookmark path → Data (built in rebuildOwnSources; gallery X match without FS)
    private var fileBookmarkByPath: [String: Data] = [:]
    private var pathByFileBookmark: [Data: String] = [:]
    private var scopedURLs: [URL] = []
    private var openPanel: NSOpenPanel?
    // Apple catalog barely changes; keep after first scan to avoid tab hitch
    private var cachedApple: [WallpaperSupport.Entry]?
    private let galleryLifecycle = WallpaperGalleryLifecycle()
    private var applyToken = UUID()
    // lock-backed copy so detached apply-all can bail if a newer apply won
    private let applyGenerationLock = NSLock()
    private var applyGeneration = UUID()

    private init() {
        loadBookmarks()
        loadExclusions()
        loadFilter()
    }

    var isAvailable: Bool { AppFeature.wallpaper.isAvailable }

    var ownFolderSources: [OwnSource] {
        ownSources.filter(\.isFolder)
    }

    // folders + unreachable + file bookmarks with no gallery cell (after catalog is ready)
    var removableChipSources: [OwnSource] {
        let displayed: Set<String>? = isLoading ? nil : Set(entries.compactMap { $0.source == .own ? $0.id : nil })
        return ownSources.filter { item in
            guard item.isReachable && !item.isFolder else { return true }
            guard let displayed else { return false }
            return pathByFileBookmark[item.bookmark].map(displayed.contains) != true
        }
    }

    var visibleEntries: [WallpaperSupport.Entry] {
        WallpaperSupport.filtered(entries, by: filter)
    }

    var applyAllDisplays: Bool {
        get {
            if UserDefaults.standard.object(forKey: DefaultsKey.wallpaperApplyAllDisplays) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: DefaultsKey.wallpaperApplyAllDisplays)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: DefaultsKey.wallpaperApplyAllDisplays)
            objectWillChange.send()
        }
    }

    func syncWithPreferences() {
        if !isAvailable {
            galleryLifecycle.endAll()
            _ = beginApply()
            stopAccessing()
            cachedApple = nil
            bumpThumbGeneration()
            WallpaperThumbnailCache.clear()
            // keep bookmarks (settings intact on reinstall); clear live catalog only
            ownSources = []
            entries = []
            lastError = nil
            appliedPath = nil
            isLoading = false
            isApplying = false
            isDownloading = false
            WallpaperStore.removeBackup()
            return
        }
        WallpaperStore.migrateLegacyBackupIfNeeded()
        if galleryLifecycle.isVisible { refresh(forceAppleRescan: false) }
    }

    func suspend() {
        stopAccessing()
    }

    func setFilter(_ filter: WallpaperSupport.Filter) {
        self.filter = filter
        UserDefaults.standard.set(filter.rawValue, forKey: DefaultsKey.wallpaperFilter)
        preparePageThumbs(for: filter, around: 1)
    }

    func prefetchNearbyPages(for filter: WallpaperSupport.Filter, around page: Int) {
        let visible = WallpaperSupport.filtered(entries, by: filter)
        let current = WallpaperSupport.pageSlice(visible, page: page)
        let next = WallpaperSupport.pageSlice(visible, page: page + 1)
        WallpaperThumbnailCache.prefetch(current.map(\.previewURL) + next.map(\.previewURL))
    }

    // bump decode generation then prefetch the new page (cancels older cell/prefetch work)
    func preparePageThumbs(for filter: WallpaperSupport.Filter, around page: Int) {
        bumpThumbGeneration()
        prefetchNearbyPages(for: filter, around: page)
    }

    func beginViewing(_ viewer: UUID) {
        galleryLifecycle.begin(viewer)
        refresh(forceAppleRescan: false)
    }

    func endViewing(_ viewer: UUID) {
        guard galleryLifecycle.end(viewer) else { return }
        isLoading = false
        bumpThumbGeneration()
    }

    private func bumpThumbGeneration() {
        WallpaperThumbnailCache.beginGeneration()
        thumbEpoch &+= 1
    }

    // scan off-main; publish catalog first, thumbs later
    func refresh(forceAppleRescan: Bool = false) {
        guard isAvailable else {
            entries = []
            isLoading = false
            return
        }
        guard galleryLifecycle.isVisible else { return }
        // one resolve pass — startAccessing / own roots / sources share it
        let resolved = resolveOwnBookmarks()
        startAccessing(resolved)
        rebuildOwnSources(from: resolved)
        let roots = resolved.map(\.url)
        let excluded = excludedOwnPaths
        let appleCache = forceAppleRescan ? nil : cachedApple
        let token = galleryLifecycle.invalidate()
        bumpThumbGeneration()
        if entries.isEmpty {
            isLoading = true
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let apple = appleCache ?? WallpaperSupport.enumerateAppleEntries()
            let current = { [weak self] in self?.galleryLifecycle.accepts(token) == true }
            guard let own = Self.scan(roots, ignoring: excluded, current: current) else { return }
            let merged = WallpaperSupport.merge(apple: apple, own: own)
            DispatchQueue.main.async {
                guard let self, self.galleryLifecycle.accepts(token) else { return }
                if appleCache == nil {
                    self.cachedApple = apple
                }
                self.entries = merged
                self.isLoading = false
                self.prefetchNearbyPages(for: self.filter, around: 1)
            }
        }
    }

    private static func scan(_ roots: [URL], ignoring hidden: Set<String>,
                             current: () -> Bool) -> [WallpaperSupport.Entry]? {
        var visible = [URL]()
        for root in roots {
            guard current() else { return nil }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &directory) else { continue }
            let candidates: [URL]
            if directory.boolValue {
                candidates = WallpaperSupport.images(inFolder: root, shouldContinue: current)
                guard current() else { return nil }
            } else {
                candidates = WallpaperSupport.isStillImageURL(root) ? [root] : []
            }
            visible.append(contentsOf: candidates.lazy.filter { !hidden.contains($0.standardizedFileURL.path) })
        }
        return current() ? WallpaperSupport.ownEntries(from: visible) : nil
    }

    func apply(_ entry: WallpaperSupport.Entry) {
        guard isAvailable else { return }
        lastError = nil
        let url = entry.imageURL.standardizedFileURL
        let chosen = targetScreens()
        guard !chosen.isEmpty else {
            lastError = FeatureStrings.wallpaper(L10n.shared.language).applyFailed
            return
        }

        let operation = beginApply()
        let acrossSpaces = applyAllDisplays
        isApplying = true
        Task { @MainActor [weak self] in
            await self?.performApply(url, screens: chosen, acrossSpaces: acrossSpaces, token: operation)
        }
    }

    private func beginApply() -> UUID {
        let id = UUID()
        applyToken = id
        setApplyGeneration(id)
        return id
    }

    @MainActor
    private func performApply(_ file: URL, screens: [NSScreen], acrossSpaces: Bool, token: UUID) async {
        defer {
            if token == applyToken {
                isApplying = false
                isDownloading = false
            }
        }
        let ready = await ensureLocalFile(file, token: token)
        guard isAvailable && token == applyToken else { return }
        guard ready else {
            lastError = FeatureStrings.wallpaper(L10n.shared.language).downloadFailed
            return
        }
        let desktop = await setDesktopImage(file, on: screens, token: token)
        guard isAvailable && token == applyToken else { return }

        // A successful desktop change survives an unsupported store layout.
        var stored = false
        if acrossSpaces {
            stored = await Task.detached(priority: .userInitiated) { [weak self] in
                WallpaperStore.setImageOnAllSpaces(file) { self?.currentApplyGeneration() == token }
            }.value
            guard isAvailable && token == applyToken else { return }
        }
        guard desktop || stored else {
            lastError = FeatureStrings.wallpaper(L10n.shared.language).applyFailed
            return
        }
        appliedPath = file.path
    }

    // iCloud Drive placeholder — pull the bytes before NSWorkspace / store write
    static func needsCloudDownload(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [
            .isUbiquitousItemKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys),
              values.isUbiquitousItem == true
        else { return false }
        return values.ubiquitousItemDownloadingStatus != .current
    }

    @MainActor
    private func ensureLocalFile(_ url: URL, token: UUID) async -> Bool {
        guard Self.needsCloudDownload(url) else { return true }
        isDownloading = true
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while ContinuousClock.now < deadline {
                guard isAvailable && token == applyToken else { return false }
                let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey])
                if status?.ubiquitousItemDownloadingError != nil { return false }
                guard Self.needsCloudDownload(url) else { return true }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return !Self.needsCloudDownload(url)
        } catch { return false }
    }

    private func setApplyGeneration(_ token: UUID) {
        applyGenerationLock.lock()
        applyGeneration = token
        applyGenerationLock.unlock()
    }

    private func currentApplyGeneration() -> UUID {
        applyGenerationLock.lock()
        defer { applyGenerationLock.unlock() }
        return applyGeneration
    }

    private func targetScreens() -> [NSScreen] {
        if applyAllDisplays {
            return NSScreen.screens
        }
        if let screen = NSScreen.withMouse {
            return [screen]
        }
        return NSScreen.screens.first.map { [$0] } ?? []
    }

    // fill crop; clear same-URL first (macOS skips refresh otherwise).
    // MainActor so NSWorkspace + applyToken/isAvailable stay on one thread; sleep still yields.
    @MainActor
    private func setDesktopImage(_ url: URL, on screens: [NSScreen], token: UUID) async -> Bool {
        let workspace = NSWorkspace.shared
        func write(_ image: URL, to screen: NSScreen, crop: Bool) -> Bool {
            let options: [NSWorkspace.DesktopImageOptionKey: Any] = crop ? [
                .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                .allowClipping: true
            ] : [:]
            do {
                try workspace.setDesktopImageURL(image, for: screen, options: options)
                return true
            } catch { return false }
        }
        var cleared = false
        for screen in screens where workspace.desktopImageURL(for: screen)?.standardizedFileURL == url {
            if write(URL(fileURLWithPath: ""), to: screen, crop: false) { cleared = true }
        }
        if cleared {
            try? await Task.sleep(for: .milliseconds(400))
            guard isAvailable && token == applyToken else { return false }
        }
        // Attempt every display even if one failed.
        let outcomes = screens.map { write(url, to: $0, crop: true) }
        return !outcomes.contains(false)
    }

    func addImages(inNotch: Bool) {
        guard isAvailable else { return }
        // a picker already up, maybe behind another window, comes forward again
        if let openPanel { bringForward(openPanel, inNotch: inNotch); return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        // match gallery extensions so a pick always gets a cell
        let types = WallpaperSupport.imageExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = types.isEmpty ? [.image] : types
        panel.message = FeatureStrings.wallpaper(L10n.shared.language).addImagePrompt
        present(panel, inNotch: inNotch) { [weak self] urls in
            self?.remember(urls: urls)
        }
    }

    func addFolder(inNotch: Bool) {
        guard isAvailable else { return }
        if let openPanel { bringForward(openPanel, inNotch: inNotch); return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = FeatureStrings.wallpaper(L10n.shared.language).addFolderPrompt
        present(panel, inNotch: inNotch) { [weak self] urls in
            self?.remember(urls: urls)
        }
    }

    // keeps the island open while a picker is up, like its other choosers
    var isChoosingSource: Bool { openPanel != nil }

    func openSystemWallpaperSettings() {
        guard let url = WallpaperSupport.systemWallpaperSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Bookmarks

    private func present(_ panel: NSOpenPanel, inNotch: Bool, completion: @escaping ([URL]) -> Void) {
        openPanel = panel
        // keep the menu panel up only while its picker is on screen; the
        // island stays open through isChoosingSource
        if !inNotch { PanelInteractionState.shared.isPresentingPopoverModal = true }
        panel.begin { [weak self] response in
            if !inNotch { PanelInteractionState.shared.isPresentingPopoverModal = false }
            guard let self else { return }
            self.openPanel = nil
            guard response == .OK else { return }
            completion(panel.urls)
        }
        bringForward(panel, inNotch: inNotch)
    }

    // an inactive app's picker opens behind the front app's window, and the
    // island never activates the app, so the buttons seemed to do nothing
    private func bringForward(_ panel: NSOpenPanel, inNotch: Bool) {
        // the island floats above ordinary windows; stand just above it there
        if inNotch, let island = NotchService.shared.presentationWindow {
            panel.level = NSWindow.Level(rawValue: island.level.rawValue + 1)
        }
        NSApp.activate(ignoringOtherApps: true)
        // activation alone can leave the nonactivating island holding focus
        panel.makeKeyAndOrderFront(nil)
    }

    private func remember(urls: [URL]) {
        for url in urls {
            guard let source = bookmarkSource(url) else { continue }
            // Bookmark bytes can change even when the resolved path is identical.
            ownBookmarks.removeAll { resolveBookmark($0)?.standardizedFileURL.path == source.path }
            ownBookmarks.append(source.data)
            revealSource(at: source.path, includingChildren: source.directory)
        }
        persistBookmarks()
        persistExclusions()
        rebuildOwnSources()
        refresh(forceAppleRescan: false)
    }

    private func bookmarkSource(_ url: URL) -> (data: Data, path: String, directory: Bool)? {
        var directory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
        if exists && !directory.boolValue && !WallpaperSupport.isStillImageURL(url) { return nil }
        guard let data = try? url.bookmarkData(options: .withSecurityScope,
                                               includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return nil }
        return (data, url.standardizedFileURL.path, exists && directory.boolValue)
    }

    private func revealSource(at path: String, includingChildren: Bool) {
        excludedOwnPaths.remove(path)
        guard includingChildren else { return }
        let prefix = path + "/"
        excludedOwnPaths = excludedOwnPaths.filter { !$0.hasPrefix(prefix) }
    }

    func removeOwnSource(_ source: OwnSource) {
        guard isAvailable else { return }
        removeOwnBookmark(source.bookmark, knownFolder: source.isFolder)
    }

    // gallery X: drop a file bookmark, or hide one image under a folder bookmark
    func removeOwnEntry(_ entry: WallpaperSupport.Entry) {
        guard isAvailable, entry.source == .own else { return }
        let path = entry.id
        if let data = fileBookmarkByPath[path] {
            removeOwnBookmark(data, knownFolder: false)
            return
        }
        excludedOwnPaths.insert(path)
        persistExclusions()
        // drop in-flight scan so it cannot republish this path
        galleryLifecycle.invalidate()
        entries.removeAll { $0.id == path }
    }

    private func removeOwnBookmark(_ data: Data, knownFolder: Bool?) {
        // An unresolvable bookmark is still removable, but owns no known exclusions.
        if let source = resolveBookmark(data) {
            clearExclusions(for: source, knownFolder: knownFolder)
            persistExclusions()
        }
        ownBookmarks.removeAll { $0 == data }
        persistBookmarks()
        rebuildOwnSources()
        refresh(forceAppleRescan: false)
    }

    private func clearExclusions(for source: URL, knownFolder: Bool?) {
        var isFolder: Bool {
            if let knownFolder { return knownFolder }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: source.path, isDirectory: &directory)
            else { return source.hasDirectoryPath }
            return directory.boolValue
        }
        let path = source.standardizedFileURL.path
        guard isFolder else {
            excludedOwnPaths.remove(path)
            return
        }
        // Keep the folder itself and similarly named siblings.
        let descendantPrefix = path + "/"
        excludedOwnPaths = excludedOwnPaths.filter { !$0.hasPrefix(descendantPrefix) }
    }

    private func loadBookmarks() {
        ownBookmarks = UserDefaults.standard.array(forKey: DefaultsKey.wallpaperOwnBookmarks) as? [Data]
            ?? []
    }

    private func persistBookmarks() {
        UserDefaults.standard.set(ownBookmarks, forKey: DefaultsKey.wallpaperOwnBookmarks)
    }

    private func loadExclusions() {
        let list = UserDefaults.standard.array(forKey: DefaultsKey.wallpaperExcludedOwnPaths) as? [String]
            ?? []
        excludedOwnPaths = Set(list)
    }

    private func persistExclusions() {
        UserDefaults.standard.set(Array(excludedOwnPaths).sorted(),
                                  forKey: DefaultsKey.wallpaperExcludedOwnPaths)
    }

    private func rebuildOwnSources(from resolved: [ResolvedBookmark]? = nil) {
        let unavailable = FeatureStrings.wallpaper(L10n.shared.language).sourceUnavailable
        let known = Dictionary((resolved ?? []).map { ($0.data, $0.url) }, uniquingKeysWith: { _, last in last })
        var files = [String: Data]()
        var locations = [Data: String]()
        var sources = [OwnSource]()
        for (index, bookmark) in ownBookmarks.enumerated() {
            let url = known[bookmark] ?? resolveBookmark(bookmark)
            var directory: ObjCBool = false
            let reachable = url.map { FileManager.default.fileExists(atPath: $0.path, isDirectory: &directory) } ?? false
            let folder = reachable ? directory.boolValue : (url?.hasDirectoryPath ?? false)
            if reachable, !folder, let path = url?.standardizedFileURL.path {
                files[path] = bookmark
                locations[bookmark] = path
            }
            sources.append(OwnSource(id: bookmarkIdentity(bookmark, index: index),
                                     title: url?.lastPathComponent ?? unavailable,
                                     isFolder: folder, isReachable: reachable, bookmark: bookmark))
        }
        ownSources = sources
        fileBookmarkByPath = files
        pathByFileBookmark = locations
    }

    // stable ForEach id from bookmark bytes (index is fallback salt only)
    private func bookmarkIdentity(_ data: Data, index: Int) -> String {
        var hasher = Hasher()
        hasher.combine(data)
        return "bm-\(hasher.finalize())-\(index)"
    }

    private func loadFilter() {
        let raw = UserDefaults.standard.string(forKey: DefaultsKey.wallpaperFilter) ?? ""
        filter = WallpaperSupport.Filter(rawValue: raw) ?? .all
    }

    private func stopAccessing() {
        for url in scopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        scopedURLs.removeAll()
    }

    private func startAccessing(_ resolved: [ResolvedBookmark]? = nil) {
        stopAccessing()
        let items = resolved ?? resolveOwnBookmarks()
        for item in items {
            if item.url.startAccessingSecurityScopedResource() {
                scopedURLs.append(item.url)
            }
        }
    }

    private struct ResolvedBookmark {
        let data: Data
        let url: URL
    }

    // resolve once per pass; withoutMounting so a missing network volume cannot stall
    private func resolveOwnBookmarks() -> [ResolvedBookmark] {
        var visited = Set<String>()
        return ownBookmarks.compactMap { bookmark in
            guard let url = resolveBookmark(bookmark),
                  visited.insert(url.standardizedFileURL.path).inserted else { return nil }
            return ResolvedBookmark(data: bookmark, url: url)
        }
    }

    private func resolveBookmark(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data,
                        options: [.withSecurityScope, .withoutUI, .withoutMounting],
                        relativeTo: nil,
                        bookmarkDataIsStale: &stale)
    }
}

// panel thumbs; process lifetime, cleared on uninstall
enum WallpaperThumbnailCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        return cache
    }()

    private static let lock = NSLock()
    private static var generation = UUID()

    private static let prefetchQueue = DispatchQueue(
        label: "com.yqsoftware.utilities.wallpaper-thumbs",
        qos: .utility,
        attributes: .concurrent
    )

    static func image(for url: URL, maxPixel: Int = 160) -> NSImage? {
        cache.object(forKey: key(url, maxPixel))
    }

    static func store(_ image: NSImage, for url: URL, maxPixel: Int = 160) {
        cache.setObject(image, forKey: key(url, maxPixel))
    }

    static func clear() {
        cache.removeAllObjects()
    }

    // bump so in-flight scan/decode loops bail out
    static func beginGeneration() {
        lock.lock()
        generation = UUID()
        lock.unlock()
    }

    static func cancelPending() {
        beginGeneration()
    }

    static func snapshotGeneration() -> UUID {
        currentGeneration
    }

    static func matchesGeneration(_ generation: UUID) -> Bool {
        currentGeneration == generation
    }

    private static var currentGeneration: UUID {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    static func prefetch(_ urls: [URL], maxPixel: Int = 160) {
        guard !urls.isEmpty else { return }
        let gen = currentGeneration
        prefetchQueue.async {
            prefetchSync(urls, maxPixel: maxPixel, generation: gen)
        }
    }

    // call from a background queue only
    static func prefetchSync(_ urls: [URL], maxPixel: Int = 160, generation: UUID? = nil) {
        let gen = generation ?? currentGeneration
        for url in urls {
            guard currentGeneration == gen else { return }
            _ = loadSync(url: url, maxPixel: maxPixel, generation: gen)
        }
    }

    // cell loads hop here so SwiftUI .task cancellation can drop the result
    static func load(url: URL, maxPixel: Int = 160, generation: UUID) async -> NSImage? {
        if let hit = image(for: url, maxPixel: maxPixel) { return hit }
        return await withCheckedContinuation { continuation in
            prefetchQueue.async {
                let loaded = loadSync(url: url, maxPixel: maxPixel, generation: generation)
                continuation.resume(returning: loaded)
            }
        }
    }

    static func loadSync(url: URL, maxPixel: Int = 160, generation: UUID? = nil) -> NSImage? {
        // Cached results outlive scans. Only new decoding work is cancellable.
        if let cached = image(for: url, maxPixel: maxPixel) { return cached }
        var stillNeeded: Bool { generation.map(matchesGeneration) ?? true }
        guard stillNeeded,
              let pixels = decodeCGThumbnail(url: url, maxPixel: maxPixel),
              stillNeeded else { return nil }

        let size = NSSize(width: pixels.width, height: pixels.height)
        let thumbnail = NSImage(cgImage: pixels, size: size)
        store(thumbnail, for: url, maxPixel: maxPixel)
        return thumbnail
    }

    private static func decodeCGThumbnail(url: URL, maxPixel: Int) -> CGImage? {
        // reading an iCloud placeholder downloads the whole file; show the
        // placeholder cell instead until apply brings the picture down
        guard !WallpaperService.needsCloudDownload(url) else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func key(_ url: URL, _ maxPixel: Int) -> NSString {
        "\(url.standardizedFileURL.path)#\(maxPixel)" as NSString
    }
}
