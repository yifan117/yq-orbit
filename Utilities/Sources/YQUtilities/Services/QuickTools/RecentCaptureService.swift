// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Reworked history layout, storage, validation and staged clipboard delivery.

import AppKit
import AVFoundation
import Carbon.HIToolbox
import CryptoKit
import Darwin
import ImageIO
import SwiftUI

/// A bounded, on-demand list of captures. Screenshots live in this cache so
/// copy-only captures can return after their preview closes. Recordings keep
/// only their file path and a small thumbnail, never a second video copy.
final class RecentCaptureService: ObservableObject {
    static let shared = RecentCaptureService()

    @Published private(set) var entries: [RecentCaptureEntry] = []
    @Published private(set) var shortcutRegistrationFailed = false
    @Published private(set) var copyChangeCount: Int?
    private var readingCopyCount = false
    private var pendingCopy: CopyRequest?

    private let manager = FileManager.default
    private let hotkey = QuickToolHotkey(id: 21)
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.recent-captures",
                                      qos: .utility)
    private let generationLock = NSLock()
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private lazy var store = RecentCaptureStore(directoryURL: root)
    private var clearGeneration = 0
    private var panel: NSPanel?
    private var panelKeyMonitor: Any?
    private var panelLocalClickMonitor: Any?
    private var panelGlobalClickMonitor: Any?
    private var panelActivationObserver: NSObjectProtocol?

    private init() {
        thumbnailCache.countLimit = ScreenshotSupport.recentCaptureLimit
        hotkey.onPress = { [weak self] in self?.showHistoryWindow() }
        reload()
    }

    func syncWithPreferences() {
        let available = AppFeature.screenshot.isAvailable || AppFeature.screenRecorder.isAvailable
        let enabled = available
            && UserDefaults.standard.bool(forKey: DefaultsKey.recentCapturesShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.recentCapturesShortcut,
                                            fallback: .recentCapturesDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.recentCapturesShortcut)
        if !AppFeature.screenshot.isAvailable { pendingCopy = nil }
        if !available { hideHistoryWindow() }
    }

    func suspend() {
        pendingCopy = nil
        hotkey.unregister()
        hideHistoryWindow()
    }

    // MARK: - History palette

    func showHistoryWindow() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showHistoryWindow() }
            return
        }
        guard AppFeature.screenshot.isAvailable || AppFeature.screenRecorder.isAvailable else {
            return
        }
        let anchor = NSApp.keyWindow?.isVisible == true ? NSApp.keyWindow : nil
        let panel = ensurePanel()
        reload()
        position(panel, over: anchor)
        installPanelMonitors(for: panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    func hideHistoryWindow() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.hideHistoryWindow() }
            return
        }
        removePanelMonitors()
        // Ordering out alone keeps the confirmation attached for the next opening.
        if let panel, let sheet = panel.attachedSheet { panel.endSheet(sheet) }
        panel?.orderOut(nil)
    }

    private final class KeyableHistoryPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = KeyableHistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 468, height: 360),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        panel.title = FeatureStrings.recentCaptures(L10n.shared.language).title
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        // The palette is summoned from other apps. A panel that hides on deactivate
        // stays off screen until this app activates, so it would appear late.
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingController(rootView: RecentCapturesWindowView(
            onClose: { [weak self] in self?.hideHistoryWindow() }))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        self.panel = panel
        return panel
    }

    private func position(_ panel: NSPanel, over anchor: NSWindow?) {
        fit(panel, anchor: anchor, reopening: true)
    }

    private func refreshPanelLayout() {
        guard let panel, panel.isVisible else { return }
        fit(panel, anchor: panel, reopening: false)
    }

    private func fit(_ panel: NSPanel, anchor: NSWindow?, reopening: Bool) {
        let view = panel.contentViewController?.view
        view?.layoutSubtreeIfNeeded()
        let fallback = reopening ? NSSize(width: 468, height: 360) : panel.frame.size
        let size = view?.fittingSize ?? fallback
        let screen = anchor?.screen?.visibleFrame ?? NSScreen.pointerVisibleFrame
        let reference = anchor?.frame ?? screen
        // Centre on opening. A subsequent resize holds the top left in place.
        let left = reopening ? reference.midX - size.width / 2 : reference.minX
        let top = reopening ? reference.midY - size.height / 2 : reference.maxY - size.height
        let frame = QuickToolsSupport.panelFrame(origin: CGPoint(x: left, y: top), size: size,
                                                 screen: screen, margin: 16)
        panel.setFrame(frame, display: true, animate: false)
    }

    private func installPanelMonitors(for panel: NSPanel) {
        removePanelMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let dismiss: () -> Void = { [weak self] in self?.hideHistoryWindow() }
        panelKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak panel] event in
            guard event.window === panel, Int(event.keyCode) == kVK_Escape else { return event }
            dismiss()
            return nil
        }
        panelLocalClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak panel] event in
            // The clear confirmation owns a separate sheet window (issue #3380).
            let inside = event.window === panel || event.window?.sheetParent === panel
            if !inside { dismiss() }
            return event
        }
        panelGlobalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in dismiss() }
        panelActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication,
                      app.bundleIdentifier != Bundle.main.bundleIdentifier,
                      app.bundleIdentifier != AssistiveKeyboard.bundleID
                else { return }
                self?.hideHistoryWindow()
            }
    }

    private func removePanelMonitors() {
        for token in [panelKeyMonitor, panelLocalClickMonitor, panelGlobalClickMonitor] {
            if let token { NSEvent.removeMonitor(token) }
        }
        if let panelActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(panelActivationObserver)
        }
        panelKeyMonitor = nil
        panelLocalClickMonitor = nil
        panelGlobalClickMonitor = nil
        panelActivationObserver = nil
    }

    private var root: URL? {
        guard let base = manager.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier
        else { return nil }
        return base
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("RecentCaptures", isDirectory: true)
    }

    func reload() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.store.loadIfNeeded() else { return }
            self.pruneMissingEntries()
            self.store.persist()
            self.publish()
        }
    }

    func recordScreenshot(_ capture: ScreenshotSelectionController.Capture) {
        let id = UUID()
        let created = Date()
        let image = capture.image
        let scale = capture.scale
        let anchor = capture.anchorRect
        queue.async { [weak self] in
            guard let self, let root = self.root, self.store.loadIfNeeded(),
                  let pixels = ScreenshotRenderer.pngData(from: image, scale: scale),
                  let preview = Self.thumbnail(from: image),
                  let small = ScreenshotRenderer.pngData(from: preview, scale: 1) else { return }
            let original = root.appendingPathComponent("\(id.uuidString).png")
            let thumb = root.appendingPathComponent("\(id.uuidString)-thumbnail.png")
            do {
                try RecentCaptureStore.write(pixels, to: original)
            } catch { return }
            do {
                try RecentCaptureStore.write(small, to: thumb)
            } catch {
                for file in [original, thumb] { try? self.manager.removeItem(at: file) }
                return
            }
            var entry = RecentCaptureEntry(
                id: id, kind: .screenshot, createdAt: created,
                screenshotName: original.lastPathComponent, recordingPath: nil,
                thumbnailName: thumb.lastPathComponent, scale: Double(scale),
                anchorX: Double(anchor.origin.x), anchorY: Double(anchor.origin.y),
                anchorWidth: Double(anchor.width), anchorHeight: Double(anchor.height))
            entry.screenshotDigest = Data(SHA256.hash(data: pixels))
            self.prepend(entry)
        }
    }

    func recordRecording(at url: URL, audioOnly: Bool = false) {
        guard RecentCaptureStore.isRegularFile(url) else { return }
        let id = UUID()
        let created = Date()
        let generation = currentClearGeneration()
        Task { @MainActor [weak self] in
            let image = audioOnly ? nil : await Self.recordingThumbnail(at: url)
            self?.storeRecording(url, id: id, date: created, audioOnly: audioOnly,
                                 preview: image, generation: generation)
        }
    }

    private func storeRecording(_ url: URL, id: UUID, date: Date, audioOnly: Bool,
                                preview: CGImage?, generation: Int) {
        queue.async { [weak self] in
            guard let self, self.currentClearGeneration() == generation, let root = self.root,
                  RecentCaptureStore.isRegularFile(url), self.store.loadIfNeeded() else { return }
            let thumbnail = preview.flatMap { image -> URL? in
                let destination = root.appendingPathComponent("\(id.uuidString)-thumbnail.png")
                guard let data = ScreenshotRenderer.pngData(from: image, scale: 1) else { return nil }
                do {
                    try RecentCaptureStore.write(data, to: destination)
                    return destination
                } catch { return nil }
            }
            guard self.currentClearGeneration() == generation else {
                if let thumbnail { try? self.manager.removeItem(at: thumbnail) }
                return
            }
            self.prepend(RecentCaptureEntry(
                id: id, kind: .recording, createdAt: date, screenshotName: nil,
                recordingPath: url.standardizedFileURL.path, thumbnailName: thumbnail?.lastPathComponent,
                scale: nil, anchorX: nil, anchorY: nil, anchorWidth: nil, anchorHeight: nil,
                audioOnly: audioOnly))
        }
    }

    func remove(_ entry: RecentCaptureEntry) {
        if pendingCopy?.entryID == entry.id { pendingCopy = nil }
        queue.async { [weak self] in
            guard let self else { return }
            guard self.store.loadIfNeeded() else { return }
            let remaining = self.store.entries.filter { $0.id != entry.id }
            guard remaining.count < self.store.entries.count else { return }
            self.store.entries = remaining
            self.store.persist()
            self.publish()
        }
    }

    func clear() {
        pendingCopy = nil
        generationLock.lock()
        clearGeneration &+= 1
        generationLock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            guard self.store.loadIfNeeded() else { return }
            self.store.entries.removeAll()
            self.store.persist()
            self.thumbnailCache.removeAllObjects()
            self.publish()
        }
    }

    func thumbnail(for entry: RecentCaptureEntry) -> NSImage? {
        guard let name = entry.thumbnailName, Self.isSafeName(name), let root else { return nil }
        let key = name as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let image = NSImage(contentsOf: root.appendingPathComponent(name)) else { return nil }
        thumbnailCache.setObject(image, forKey: key)
        return image
    }

    func open(_ entry: RecentCaptureEntry) {
        hideHistoryWindow()
        switch entry.kind {
        case .screenshot:
            restoreScreenshot(entry)
        case .recording:
            guard let url = entry.recordingURL, RecentCaptureStore.isRegularFile(url) else {
                remove(entry)
                NSSound.beep()
                return
            }
            appDelegate()?.closePopover()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - Copy a recent screenshot

    /// Arm the action before a click. A blocked pasteboard lane must never
    /// adopt a later external copy as the starting count for an earlier click.
    func prepareForCopy() {
        guard AppFeature.screenshot.isAvailable, !readingCopyCount else { return }
        readingCopyCount = true
        copyChangeCount = nil
        GeneralPasteboardAccess.shared.async({ NSPasteboard.general.changeCount }) { [weak self] count in
            self?.readingCopyCount = false
            self?.copyChangeCount = count
        }
    }

    private final class CopyRequest {
        let entryID: UUID
        let deadline = DispatchTime.now() + 5
        var output: CopyOutput?

        init(entryID: UUID) {
            self.entryID = entryID
        }
    }

    /// The request owns the staged file until the pasteboard accepts it.
    /// A queued write only holds a weak reference so expiry releases even a
    /// large payload while the pasteboard is still blocked.
    private final class CopyOutput {
        let payload: ScreenshotEditorController.ClipboardPayload
        private struct StagedFile {
            let url: URL
            let stamp: RecentCaptureFileVersion

            init?(png: Data, prefix: String) {
                let name = ScreenshotSupport.fileName(prefix: prefix, date: Date())
                guard let folder = ScreenshotSupport.copiedFilesDirectory() else { return nil }
                // Reject redirected cache parents before staging.
                let flags = O_DIRECTORY | O_CLOEXEC | O_EVTONLY | O_NOFOLLOW_ANY
                let parent = Darwin.open(folder.deletingLastPathComponent().path, flags)
                guard parent >= 0 else { return nil }
                close(parent)
                guard let path = try? ScreenshotSupport.copiedFile(data: png, name: name, directory: folder),
                      let current = RecentCaptureFileVersion.at(path) else { return nil }
                url = path
                stamp = current
            }
        }

        private let staged: StagedFile?
        private var published = false
        var file: URL? { staged?.url }
        var fileIdentity: (URL, RecentCaptureFileVersion)? {
            staged.map { ($0.url, $0.stamp) }
        }

        init?(_ export: ScreenshotRenderer.Export, imageOnly: Bool, prefix: String) {
            payload = ScreenshotEditorController.clipboardPayload(from: export)
            guard let png = payload.png else { return nil }
            staged = imageOnly ? nil : StagedFile(png: png, prefix: prefix)
            if !imageOnly && staged == nil { return nil }
        }

        func publish() -> Bool {
            published = ScreenshotEditorController.copyFile(file, payload: payload, imageOnly: file == nil)
            if published, let file {
                ScreenshotSupport.pruneCopiedFiles(in: file.deletingLastPathComponent(), preserving: file)
            }
            return published
        }

        deinit {
            guard !published, let (file, version) = fileIdentity else { return }
            DispatchQueue.global(qos: .utility).async {
                guard RecentCaptureFileVersion.at(file) == version else { return }
                unlink(file.path)
            }
        }
    }

    func copy(_ entry: RecentCaptureEntry) {
        guard let count = copyChangeCount, AppFeature.screenshot.isAvailable,
              entry.kind == .screenshot, entries.contains(entry) else { return }
        let request = CopyRequest(entryID: entry.id)
        pendingCopy = request
        let strings = FeatureStrings.screenshot(L10n.shared.language)
        let preferences = UserDefaults.standard
        let downscale = preferences.bool(forKey: DefaultsKey.screenshotDownscale)
        let imageOnly = preferences.bool(forKey: DefaultsKey.screenshotCopyImageOnly)

        // Only the active request owns the staged payload. Neither the timer
        // nor background rendering should extend that request's lifetime.
        let fail: () -> Void = { [weak self, weak request] in
            guard let self, let request, self.pendingCopy === request else { return }
            self.finishCopy(false, message: strings.copiedHUD)
        }
        DispatchQueue.main.asyncAfter(deadline: request.deadline) { fail() }
        queue.async { [weak self, weak request] in
            guard let self, request != nil else { return }
            autoreleasepool {
                guard let source = entry.screenshotURL(in: self.root),
                      let version = RecentCaptureFileVersion.at(source),
                      self.store.entries.contains(entry),
                      let capture = self.loadScreenshot(entry, matching: version), request != nil,
                      let export = ScreenshotService.flatten(capture, downscaleTo1x: downscale), request != nil,
                      let output = CopyOutput(export, imageOnly: imageOnly, prefix: strings.fileNamePrefix) else {
                    DispatchQueue.main.async { fail() }
                    return
                }
                DispatchQueue.main.async { [weak request] in
                    guard let request, self.pendingCopy === request else { return }
                    guard self.entries.contains(entry), DispatchTime.now() < request.deadline else {
                        fail()
                        return
                    }
                    request.output = output
                    self.publishCopy(request, source: source, version: version,
                                     count: count, message: strings.copiedHUD)
                }
            }
        }
    }

    private func publishCopy(_ request: CopyRequest, source: URL, version: RecentCaptureFileVersion,
                             count: Int, message: String) {
        // Carry just file identities across the blocking change-count read.
        // A timed-out request must be able to release its output at any point.
        let checks = [(source, version)] + (request.output?.fileIdentity.map { [$0] } ?? [])
        GeneralPasteboardAccess.shared.async({ [weak request] in
            func valid() -> Bool {
                guard request != nil, AppFeature.screenshot.isAvailable else { return false }
                return checks.allSatisfy { path, stamp in RecentCaptureFileVersion.at(path) == stamp }
            }
            guard valid(), NSPasteboard.general.changeCount == count else { return false }
            guard valid(), let current = request, DispatchTime.now() < current.deadline else { return false }
            return current.output?.publish() == true
        }) { [weak self, weak request] copied in
            guard let self, let request, self.pendingCopy === request else { return }
            self.finishCopy(copied, message: message)
        }
    }

    private func finishCopy(_ copied: Bool, message: String) {
        pendingCopy = nil
        prepareForCopy()
        // The user may have reopened or switched panels while rendering.
        if copied {
            QuickToolHUD.show(icon: "camera.viewfinder", message: message)
        } else {
            NSSound.beep()
        }
    }

    private func restoreScreenshot(_ entry: RecentCaptureEntry) {
        queue.async { [weak self] in
            guard let self, let capture = self.loadScreenshot(entry) else {
                DispatchQueue.main.async { [weak self] in
                    self?.remove(entry)
                    NSSound.beep()
                }
                return
            }
            DispatchQueue.main.async {
                appDelegate()?.closePopover()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    ScreenshotService.shared.restorePreview(capture)
                }
            }
        }
    }

    private func loadScreenshot(_ entry: RecentCaptureEntry, matching version: RecentCaptureFileVersion? = nil)
        -> ScreenshotSelectionController.Capture? {
        guard entry.kind == .screenshot,
              let name = entry.screenshotName,
              Self.isSafeName(name),
              let root,
              let scale = entry.scale,
              scale.isFinite, scale > 0 else { return nil }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        func sourceForRead() -> CGImageSource? {
            guard let version else {
                return CGImageSourceCreateWithURL(root.appendingPathComponent(name) as CFURL, options)
            }
            guard let file = entry.screenshotURL(in: root), let bytes = version.read(file) else { return nil }
            if let expected = entry.screenshotDigest, expected != Data(SHA256.hash(data: bytes)) { return nil }
            return CGImageSourceCreateWithData(bytes as CFData, options)
        }

        // A pre-digest index can authenticate a copy only via its independently
        // stored preview. Compare both after conversion to the same pixel format.
        func matchesLegacyPreview(_ image: CGImage) -> Bool {
            let filename = "\(entry.id.uuidString)-thumbnail.png"
            let file = root.appendingPathComponent(filename)
            guard entry.thumbnailName == filename,
                  let bytes = RecentCaptureFileVersion.at(file)?.read(file),
                  let source = CGImageSourceCreateWithData(bytes as CFData, options),
                  let saved = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let reference = Self.thumbnail(from: saved),
                  let candidate = Self.thumbnail(from: image),
                  reference.width == candidate.width, reference.height == candidate.height,
                  let lhs = reference.dataProvider?.data, let rhs = candidate.dataProvider?.data else { return false }
            return CFEqual(lhs, rhs)
        }

        let decode = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = sourceForRead(), let image = CGImageSourceCreateImageAtIndex(source, 0, decode) else {
            return nil
        }
        if version != nil, entry.screenshotDigest == nil, !matchesLegacyPreview(image) { return nil }
        let rect = CGRect(x: entry.anchorX ?? 0, y: entry.anchorY ?? 0,
                          width: entry.anchorWidth ?? 0, height: entry.anchorHeight ?? 0)
        return .init(image: image, scale: CGFloat(scale), anchorRect: rect)
    }

    private func pruneMissingEntries() {
        let existing = store.entries.filter(entryExists)
        let allowed = cappedIDs(for: existing)
        store.entries = existing.filter { allowed.contains($0.id) }
    }

    private func prepend(_ entry: RecentCaptureEntry) {
        var history = store.entries
        if let path = entry.recordingPath,
           let replaced = history.first(where: { $0.recordingPath == path })?.id {
            history.removeAll { $0.id == replaced }
        }
        history.append(entry)
        history.sort { $0.createdAt > $1.createdAt }
        let allowed = cappedIDs(for: history)
        store.entries = history.filter { allowed.contains($0.id) }
        store.persist()
        publish()
    }

    private func entryExists(_ entry: RecentCaptureEntry) -> Bool {
        switch entry.kind {
        case .screenshot:
            guard let name = entry.screenshotName, Self.isSafeName(name), let root else { return false }
            return RecentCaptureStore.isRegularFile(root.appendingPathComponent(name))
        case .recording:
            guard let url = entry.recordingURL else { return false }
            return RecentCaptureStore.isRegularFile(url)
        }
    }

    private func cappedIDs(for entries: [RecentCaptureEntry]) -> Set<UUID> {
        var ids = [UUID]()
        var sizes = [UUID: Int64]()
        let directory = root
        for entry in entries {
            ids.append(entry.id)
            guard entry.kind == .screenshot, let directory,
                  let name = entry.screenshotName, Self.isSafeName(name) else { continue }
            let file = directory.appendingPathComponent(name)
            if let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sizes[entry.id] = Int64(bytes)
            }
        }
        return Set(ScreenshotSupport.cappedRecentCaptureIDs(ids, screenshotBytes: sizes))
    }

    private func publish() {
        let value = store.entries
        DispatchQueue.main.async { [weak self] in
            if let id = self?.pendingCopy?.entryID, !value.contains(where: { $0.id == id }) {
                self?.pendingCopy = nil
            }
            self?.entries = value
            DispatchQueue.main.async { [weak self] in self?.refreshPanelLayout() }
        }
    }

    private func currentClearGeneration() -> Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return clearGeneration
    }

    private static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name == URL(fileURLWithPath: name).lastPathComponent
    }

    private static func thumbnail(from image: CGImage) -> CGImage? {
        let longest = max(image.width, image.height, 1)
        let factor = min(1, 360 / CGFloat(longest))
        func dimension(_ input: Int) -> Int {
            max(1, Int((CGFloat(input) * factor).rounded()))
        }
        return QuickToolsSupport.scaledSRGB(image, width: dimension(image.width), height: dimension(image.height))
    }

    private static func recordingThumbnail(at url: URL) async -> CGImage? {
        if url.pathExtension.lowercased() == "gif" {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 360,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        return try? await generator.image(at: .zero).image
    }
}
