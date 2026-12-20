// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Bind menu actions to snapshots and coalesce volume updates.

import AppKit
import FinderSync
import notify

@objc(FinderNewFileExtension)
final class FinderNewFileExtension: FIFinderSync {
    private struct Action {
        let id: UUID
        let directory: URL?

        func resolve(in snapshot: FinderNewFileSnapshot?) -> URL? {
            guard let snapshot, snapshot.enabled, snapshot.entries.contains(where: { $0.id == id }) else { return nil }
            let request = directory.map { FinderNewFileRequest(customID: id, directory: $0) }
                ?? FinderNewFileRequest(choosingDirectoryFor: id)
            return request.isValid() ? request.url : nil
        }
    }

    // Only the tag survives Finder's serialisation. Expiring old actions
    // never makes their numbers available to a later menu.
    private struct MenuActions {
        private var next = 1
        private var pending = [Int: Action]()

        mutating func beginMenu() {
            if pending.count > 256 { pending.removeAll(keepingCapacity: true) }
        }

        mutating func register(_ action: Action) -> Int? {
            guard next < Int.max else { return nil }
            defer { next += 1 }
            pending[next] = action
            return next
        }

        mutating func consume(_ tag: Int) -> Action? { pending.removeValue(forKey: tag) }
    }

    private var actions = MenuActions()

    private var volumeWatcher: FinderNewFileVolumeWatcher?

    override init() {
        super.init()
        // Finder manages observation; there is no filesystem crawl.
        volumeWatcher = FinderNewFileVolumeWatcher { FIFinderSyncController.default().directoryURLs = $0 }
    }

    override var toolbarItemName: String {
        let language = FinderNewFileExchange.snapshot()?.language ?? Bundle.main.preferredLocalizations.first ?? "en-US"
        return FinderNewFileStrings.localized(language).title
    }

    override var toolbarItemToolTip: String { toolbarItemName }

    override var toolbarItemImage: NSImage {
        let image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: toolbarItemName) ?? NSImage()
        image.isTemplate = true
        return image
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard let snapshot = FinderNewFileExchange.snapshot(), snapshot.enabled, !snapshot.entries.isEmpty else { return nil }
        let finder = FIFinderSyncController.default()
        let folder = Self.destination(for: menuKind, snapshot: snapshot,
                                      target: finder.targetedURL, selection: finder.selectedItemURLs)
        let toolbar = menuKind == .toolbarItemMenu
        guard toolbar || folder.map(FinderNewFileRequest.isLocalDirectoryURL) == true else { return nil }

        let appearance = NSApplication.shared.effectiveAppearance
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let menu = NSMenu()
        let list: NSMenu
        if toolbar {
            list = menu
        } else {
            let title = FinderNewFileStrings.localized(snapshot.language).title
            let parent = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            parent.image = Self.menuImage("doc.badge.plus", dark: dark)
            list = NSMenu()
            parent.submenu = list
        }
        actions.beginMenu()
        for entry in snapshot.entries {
            guard let tag = actions.register(Action(id: entry.id, directory: folder)) else { break }
            let option = list.addItem(withTitle: entry.title, action: #selector(create(_:)), keyEquivalent: "")
            option.tag = tag
            option.target = self
            option.image = Self.menuImage(entry.symbol, dark: dark)
        }
        return menu
    }

    /// Finder stops honoring `isTemplate` when it re-encodes extension menu
    /// images, so a plain template symbol would stay black in a dark menu.
    /// Bake the tone into the symbol's palette and clear the template flag.
    static func menuImage(_ name: String, dark: Bool) -> NSImage? {
        let color: NSColor = dark ? .white : .black
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color]))
        image?.isTemplate = false
        return image
    }

    static func destination(for kind: FIMenuKind, snapshot: FinderNewFileSnapshot,
                            target: () -> URL?, selection: () -> [URL]?) -> URL? {
        guard snapshot.enabled && !snapshot.entries.isEmpty else { return nil }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]
        switch kind {
        case .contextualMenuForItems:
            guard let chosen = selection(), chosen.count == 1 else { return nil }
            let item = chosen[0]
            let folder = (try? item.resourceValues(forKeys: keys)).map {
                $0.isDirectory == true && $0.isPackage != true
            } ?? item.hasDirectoryPath
            return folder ? item : item.deletingLastPathComponent()
        case .toolbarItemMenu:
            // A File Provider can omit the target. Never infer it from a selection.
            return target().flatMap { url in
                guard FinderNewFileRequest.isLocalDirectoryURL(url),
                      let facts = try? url.resourceValues(forKeys: keys),
                      facts.isDirectory == true && facts.isPackage == false else { return nil }
                return url
            }
        case .contextualMenuForSidebar, .contextualMenuForContainer: return target()
        default: return nil
        }
    }

    @objc private func create(_ item: NSMenuItem) {
        guard let action = actions.consume(item.tag),
              let url = action.resolve(in: FinderNewFileExchange.snapshot()) else { return }
        // Walk out of PlugIns and Contents to the containing app.
        let appURL = (0..<3).reduce(Bundle.main.bundleURL) { path, _ in path.deletingLastPathComponent() }
        guard appURL.pathExtension == "app" else { return }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { _, error in
            if let error { NSLog("YQUtilities Finder action could not open its host: %@", error.localizedDescription) }
        }
    }
}

/// Finder asks for a menu only inside an observed directory, and a directory
/// on the startup disk does not cover the volumes mounted below it. Keep
/// every visible mount point (network shares, external disks) observed.
final class FinderNewFileVolumeWatcher {
    static let workspaceEvents = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                                  NSWorkspace.didRenameVolumeNotification]
    // NSWorkspace may not report network shares. The kernel reports every
    // mount, unmount and mount point rename.
    static let kernelEvents = [kNotifyVFSMount, kNotifyVFSUnmount, kNotifyVFSUpdate]

    private let mountedVolumes: () -> [URL]
    private let apply: (Set<URL>) -> Void
    private var cancelSubscriptions: [() -> Void] = []
    private var observed: Set<URL>?
    // Registration counts as a read so no event can trigger an early snapshot.
    private var reading = true
    private var needsSnapshot = false

    init(workspace: NotificationCenter? = nil,
         kernelEvents: [String] = FinderNewFileVolumeWatcher.kernelEvents,
         mountedVolumes: @escaping () -> [URL] = FinderNewFileVolumeWatcher.visibleMountPoints,
         apply: @escaping (Set<URL>) -> Void) {
        self.mountedVolumes = mountedVolumes
        self.apply = apply
        Self.onMain { [weak self] in
            self?.start(workspace: workspace ?? NSWorkspace.shared.notificationCenter, kernelEvents: kernelEvents)
        }
    }

    // Keep startup and updates on the same thread without making a posting
    // thread wait for Finder. Preserve synchronous delivery on main.
    private static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func start(workspace: NotificationCenter, kernelEvents: [String]) {
        let update = { [weak self] in self?.refresh() }
        cancelSubscriptions = Self.workspaceEvents.map { name in
            let handle = workspace.addObserver(forName: name, object: nil, queue: nil) { _ in
                Self.onMain { update() }
            }
            return { workspace.removeObserver(handle) }
        }
        for event in kernelEvents {
            var token = NOTIFY_TOKEN_INVALID
            guard notify_register_dispatch(event, &token, .main, { _ in update() }) == NOTIFY_STATUS_OK else { continue }
            cancelSubscriptions.append { [token] in _ = notify_cancel(token) }
        }
        reading = false
        refresh()
    }

    deinit { cancelSubscriptions.forEach { $0() } }

    private func refresh() {
        needsSnapshot = true
        guard !reading else { return }
        reading = true
        defer { reading = false }
        while needsSnapshot {
            needsSnapshot = false
            let next = Self.observedDirectoryURLs(mountedVolumes: mountedVolumes())
            guard next != observed else { continue }
            observed = next
            apply(next)
        }
    }

    static func observedDirectoryURLs(mountedVolumes: [URL]) -> Set<URL> {
        let roots = ["/", "/Volumes"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return Set(mountedVolumes).union(roots)
    }

    /// Read the kernel's mount table. FileManager's volume list is cached and
    /// can still be stale when a mount or rename notification arrives. This
    /// returns the cached statistics and never waits for a slow server.
    static func visibleMountPoints() -> [URL] {
        let estimate = getfsstat(nil, 0, MNT_NOWAIT)
        guard estimate > 0 else { return [] }
        // Allow for additional mounts between sizing and reading the table.
        return withUnsafeTemporaryAllocation(of: statfs.self, capacity: Int(estimate) + 8) { buffer in
            guard let bytes = Int32(exactly: buffer.count * MemoryLayout<statfs>.stride) else { return [] }
            let count = Int(getfsstat(buffer.baseAddress, bytes, MNT_NOWAIT))
            guard count > 0 else { return [] }
            var visible = [URL]()
            for var mount in buffer.prefix(count) where mount.f_flags & UInt32(MNT_DONTBROWSE) == 0 {
                withUnsafeBytes(of: &mount.f_mntonname) { bytes in
                    guard let path = bytes.bindMemory(to: CChar.self).baseAddress else { return }
                    visible.append(URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil))
                }
            }
            return visible
        }
    }
}
