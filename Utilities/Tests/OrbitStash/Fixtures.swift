// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions for Shelf service boundaries.

import AppKit
import UniformTypeIdentifiers

enum NotchSupport { static func isEnabled(in defaults: UserDefaults) -> Bool { false } }
enum DefaultsKey { static let shelfDockPlacement = "fixture" }

enum ShelfDragCompletionContract {
    final class Service {
        // Synthetic event owners. Never query WindowServer or the running Dock.
        struct NSEvent {
            struct Source {
                let pid: Int64
                func getIntegerValueField(_ field: CGEventField) -> Int64 { pid }
            }
            let cgEvent: Source?
            let windowNumber: Int
        }
        var owners: [CGWindowID: [String: Any]] = [:]
        var lookups: [CGWindowID] = []
        func CGWindowListCopyWindowInfo(_ option: CGWindowListOption, _ id: CGWindowID) -> Any? {
            lookups.append(id)
            return owners[id].map { [$0] }
        }
        func isDockProcess(_ pid: pid_t) -> Bool { pid == 42 }

        final class NSWindow { var isVisible = true }
        final class NSAlert {
            static var hosts: [NSWindow?] = []
            var alertStyle = AppKit.NSAlert.Style.informational
            var messageText = "", informativeText = "", button = ""
            func addButton(withTitle title: String) { button = title }
            func beginSheetModal(for host: NSWindow) {
                precondition(alertStyle == .warning && messageText == "Title" && informativeText == "Body" && button == "OK")
                Self.hosts.append(host)
            }
            func runModal() { Self.hosts.append(nil) }
        }
        struct ShelfPromiseDeliveryStrings {
            static func localized(_ language: String) -> Self { Self() }
            let okButton = "OK"
        }
        final class NotchService {
            static let shared = NotchService()
            let presentationWindow: NSWindow? = NSWindow()
            enum Module { case files }
            var selected = Module.files
            var expanded = true, showingAppPanel = false, showingSections = false, pinned = false, held = false
            func fileDragChanged(_ active: Bool, internalDrag: Bool) { held = active }
            func collapse() { precondition(!held); expanded = false }
        }
        struct L10n {
            static let shared = Self()
            var s: Self { self }
            let shelfFileMissing = "Missing", language = "en", shelfItemImage = "Image"
        }
        enum QuickToolHUD {
            static var warnings = 0
            static func show(icon: String, message: String) { warnings += 1 }
        }
        enum DefaultsKey { case shelfRemoveAfterDrop, shelfCloseAfterDrop }
        struct UserDefaults {
            static let standard = Self()
            func bool(forKey key: DefaultsKey) -> Bool { true }
        }
        var items: [Item] = [], replacements: [Item] = [], removed: [UUID] = []
        var selection: Set<UUID> = [], expandedBatches: Set<UUID> = [], protectedIDs: Set<UUID> = []
        var visibleItems: [Item] { visibleItems(in: items) }
        var panel: NSWindow? = NSWindow(), dockedPanel: NSWindow? = NSWindow(), internalDragWindow: NSWindow?
        var activeInternalDragIDs: [UUID] = []
        var internalDragHoldsPackageContent = false, internalDragWasMerged = false, isPinned = false
        var isVisible = true, dockedVisible = true, ended = 0
        func endInteraction() { ended += 1 }
        func hide() { isVisible = false }
        func collapseDocked() { dockedVisible = false }
        func removeItems(_ ids: [UUID]) { removed += ids }
        func replaceItem(_ item: Item) { replacements.append(item) }

        final class ShelfActionOrigin {
            var identity: ObjectIdentifier { ObjectIdentifier(self) }
            let generation: UUID? = UUID()
            var isCurrent = true
        }
        static let fileResolutionQueue = DispatchQueue(label: "stash.tests")
        var pendingFileActions = ShelfActionFlights<ShelfActionRequest>()

        static let contentThumbnailPointSize: CGFloat = 64
        enum ImageThumbnailer {
            static func thumbnail(for image: NSImage, pointSize: CGFloat) -> NSImage? { nil }
        }
        let fallback = NSImage()
        func symbol(_ name: String) -> NSImage { fallback }
        var frames: [UUID] = []
        private func patchContentThumbnail(for url: URL, id: UUID, kind: ContentThumbnailKind) {
            frames.append(id)
        }
        static var storeDirectory: URL?
        let tempDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent("temp", isDirectory: true)
        var legacyCleanups = 0
        func cleanLegacyTemporaryFiles() { legacyCleanups += 1 }
        func storePayloadData(_ data: Data, fileExtension: String) -> URL? {
            guard let store = Self.storeDirectory else { return nil }
            let url = store.appendingPathComponent("image." + fileExtension)
            do { try data.write(to: url); return url } catch { return nil }
        }
    }
}

extension ShelfDragCompletionContract.Service {
    func tile(_ payload: Item.Payload, ready: Bool = false, bookmark: Data? = nil) -> Item {
        Item(payload: payload, title: "test", icon: fallback, isImage: false,
             hasContentThumbnail: ready, bookmark: bookmark)
    }

    func check(_ suite: TestSuite) {
        checkWindows(suite)
        let root = tempDir.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: false)
            try checkActions(suite)
            try checkStore(suite, root: root)
        } catch {
            suite.expect(false, "Shelf fixture setup failed: \(error)")
        }
    }

    private func checkWindows(_ suite: TestSuite) {
        owners[1] = [kCGWindowOwnerPID as String: NSNumber(value: 42)]
        owners[2] = [kCGWindowOwnerPID as String: NSNumber(value: 8), kCGWindowOwnerName as String: "Dock"]
        owners[3] = [kCGWindowOwnerName as String: "dock"]
        suite.expect(eventBelongsToDock(.init(cgEvent: .init(pid: 42), windowNumber: 3))
                     && !eventBelongsToDock(.init(cgEvent: nil, windowNumber: 0)) && lookups.isEmpty,
                     "Dock sources and invalid windows skip owner lookup")
        suite.expect(eventBelongsToDock(.init(cgEvent: nil, windowNumber: 1))
                     && eventBelongsToDock(.init(cgEvent: .init(pid: 1), windowNumber: 2))
                     && !eventBelongsToDock(.init(cgEvent: nil, windowNumber: 3))
                     && !eventBelongsToDock(.init(cgEvent: nil, windowNumber: 4)),
                     "owner PID or exact Dock name suffices, unknown owners do not")
        let notch = NotchService.shared
        for host in [panel, dockedPanel, notch.presentationWindow, nil] {
            reportPromiseDeliveryProblem(title: "Title", body: "Body")
            suite.expect(NSAlert.hosts.removeFirst() === host, "warnings prefer floating, docked, notch, then modal")
            host?.isVisible = false
        }

        let a = tile(.text("a")), b = tile(.text("b"))
        protectedIDs = [a.id]
        beginInternalDrag(items: [a, b], from: dockedPanel, containsPackageContent: true)
        completeInternalDrag(dropAccepted: true)
        suite.expect(removed == [b.id] && isVisible && !dockedVisible && !internalDragHoldsPackageContent,
                     "only unprotected IDs leave and only the originating dock closes")
        beginInternalDrag(items: [a], from: notch.presentationWindow, containsPackageContent: false)
        notch.showingSections = true
        completeInternalDrag(dropAccepted: true)
        suite.expect(!notch.held && notch.expanded, "a new notch surface survives a successful drag")
        notch.showingSections = false
        beginInternalDrag(items: [a], from: notch.presentationWindow, containsPackageContent: false)
        completeInternalDrag(dropAccepted: true)
        suite.expect(!notch.expanded && removed == [b.id], "an all-protected drag still dismisses Files")
        beginInternalDrag(items: [b], from: panel, containsPackageContent: false)
        internalDragWasMerged = true
        completeInternalDrag(dropAccepted: true)
        suite.expect(ended == 4 && removed == [b.id] && isVisible, "a merge ends interaction without dismissal")
    }

    private func checkActions(_ suite: TestSuite) throws {
        let original = tempDir.appendingPathComponent("original")
        let second = tempDir.appendingPathComponent("second")
        try Data([1]).write(to: original)
        try Data([2]).write(to: second)
        let clicked = tile(.file(original), bookmark: ShelfFileResolution.bookmark(for: original))
        let other = tile(.file(second))
        let origin = ShelfActionOrigin()
        items = [clicked, other]
        selection = [other.id]
        let file = clicked.fileCandidate!
        func drain() {
            let limit = Date().addingTimeInterval(3)
            while pendingFileActions.count > 0 && Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            suite.expect(pendingFileActions.count == 0, "all action flights finish")
        }

        var opened: [NSURL] = [], shared: [URL] = []
        for _ in 0..<2 {
            resolveFileForOpening(file, from: origin) {
                precondition(Thread.isMainThread)
                opened.append($0)
            }
            resolveActionFiles(.shareSheet, from: origin) { shared += $0 }
        }
        resolveActionFiles(.contextMenu, from: origin) { _ in preconditionFailure() }
        suite.expect(pendingFileActions.count == 2, "only distinct open and toolbar flights begin")
        selection = [clicked.id]
        drain()
        suite.expect(opened.count == 1 && opened.first?.isFileReferenceURL() == true
                     && opened.first?.filePathURL?.standardizedFileURL == original.standardizedFileURL && shared == [second],
                     "a click opens one native reference independently of the captured toolbar selection")

        resolveFileForOpening(file, from: origin) { _ in preconditionFailure("hidden tile opened") }
        items = [tile(.batch([clicked, other]))]
        drain()
        resolveFileForOpening(file, from: origin) { _ in preconditionFailure("collapsed child opened") }
        suite.expect(pendingFileActions.count == 0, "a hidden tile cannot schedule a fresh open")
        resolveActionFiles(.mediaTools, from: origin) { _ in preconditionFailure("stale presentation") }
        origin.isCurrent = false
        drain()
        origin.isCurrent = true
        selection = []
        items = [tile(.text("only text"))]
        let warnings = QuickToolHUD.warnings
        var deliveredText = false
        resolveActionFiles(.mediaTools, from: origin) { deliveredText = $0.isEmpty }
        drain()
        suite.expect(deliveredText && QuickToolHUD.warnings == warnings, "text-only actions do not report a missing file")

        let missing = tile(.file(tempDir.appendingPathComponent("missing")))
        items = [missing]
        removed = []
        var emptyDelivered = false
        resolveActionFiles(.shareSheet, from: origin) { urls in
            emptyDelivered = urls.isEmpty && self.removed == [missing.id]
        }
        drain()
        suite.expect(emptyDelivered && QuickToolHUD.warnings == warnings + 1,
                     "missing IDs retire before the empty toolbar callback")
    }

    private func checkStore(_ suite: TestSuite, root: URL) throws {
        let manager = FileManager.default
        let store = root.appendingPathComponent("store", isDirectory: true)
        try manager.createDirectory(at: store, withIntermediateDirectories: false)
        let image = NSImage(size: NSSize(width: 2, height: 2))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 8, bitsPerPixel: 32)!
        image.addRepresentation(bitmap)
        suite.expect(imageItem(for: image) == nil, "a failed write cannot publish an image tile")
        Self.storeDirectory = store
        guard let pasted = imageItem(for: image), case let .file(png) = pasted.payload else {
            suite.expect(false, "encoded image creates a file tile")
            return
        }
        let bytes = try Data(contentsOf: png)
        suite.expect(bytes.starts(with: [137, 80, 78, 71]) && pasted.icon === fallback && pasted.isImage
                     && pasted.hasContentThumbnail && pasted.bookmark != nil, "PNG storage keeps fallback and bookmark")
        let photo = tile(.file(png)), video = tile(.file(store.appendingPathComponent("a.mov")))
        let pile = tile(.batch([photo, tile(.batch([pasted, tile(.text("note")), video]))]), ready: true)
        startContentThumbnails(for: [pile, tile(.file(store.appendingPathComponent("other.txt")))])
        suite.expect(frames == [photo.id, video.id], "a ready cover does not suppress missing child frames")

        let cutoff = Date(timeIntervalSince1970: 1_700_000_000)
        func write(_ url: URL, age: TimeInterval = 5) throws -> URL {
            try Data([1]).write(to: url)
            try manager.setAttributes([.modificationDate: cutoff.addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
        func exists(_ url: URL) -> Bool { manager.fileExists(atPath: url.path) }
        let outside = try write(root.appendingPathComponent("external"))
        let orphan = try write(store.appendingPathComponent("orphan"))
        items = [tile(.batch([tile(.file(store.appendingPathComponent("./image.png")))]))]
        discardOwnedPayloads(in: [tile(.batch([pasted, tile(.file(outside)), tile(.file(orphan))]))])
        suite.expect(exists(outside) && exists(png) && !exists(orphan), "discard protects external and shared files")
        let equal = try write(store.appendingPathComponent("equal"), age: 0)
        let fresh = try write(store.appendingPathComponent("fresh"), age: -1)
        let old = try write(store.appendingPathComponent("old"))
        let folder = store.appendingPathComponent("folder", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let kept = try write(folder.appendingPathComponent("kept"))
        try manager.setAttributes([.modificationDate: cutoff.addingTimeInterval(-5)], ofItemAtPath: folder.path)
        sweepOwnedFiles(keeping: [kept.standardizedFileURL.path], writtenBefore: cutoff)
        suite.expect(exists(kept) && exists(equal) && exists(fresh) && !exists(old),
                     "sweep keeps referenced parents and the exact cutoff")
        Self.storeDirectory = nil
        let abandoned = try write(tempDir.appendingPathComponent("abandoned"))
        sweepOwnedFiles(keeping: [], writtenBefore: cutoff)
        suite.expect(!exists(abandoned) && legacyCleanups == 2, "both temp cleanups run without a store")
    }
}
