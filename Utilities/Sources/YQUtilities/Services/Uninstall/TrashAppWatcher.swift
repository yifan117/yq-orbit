// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Validate complete event batches before pairing moves.

import AppKit
import CoreServices

/// Offers to review an app moved from an Applications folder to the local Trash.
/// Builds on the approach first proposed by ilim-cell in #3755.
final class TrashAppWatcher {
    static let shared = TrashAppWatcher()

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var stream: FSEventStreamRef?
    private var renames = UninstallerSupport.TrashRenames()

    private init() {}

    func syncWithPreferences() {
        precondition(Thread.isMainThread)
        let wanted = AppFeature.uninstaller.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.uninstallerWatchesTrash)
            && Permissions.shared.fullDiskAccess
        wanted ? start() : stop()
    }

    /// A dropped event anywhere invalidates the whole batch, including any
    /// apparent move before the gap. Never advance the pairing state partway.
    private struct Rename {
        let path: String
        let inode: UInt64
        let id: FSEventStreamEventId

        static func batch(_ records: [[String: Any]], flags: UnsafeBufferPointer<FSEventStreamEventFlags>,
                          ids: UnsafeBufferPointer<FSEventStreamEventId>) -> [Rename]? {
            let gap = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagEventIdsWrapped)
            let required = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagItemIsDir)
            var result: [Rename] = []
            for (index, bits) in flags.enumerated() {
                guard bits & gap == 0 else { return nil }
                guard bits & required == required,
                      let path = records[index]["path"] as? String,
                      let number = records[index]["fileID"] as? NSNumber else { continue }
                result.append(Rename(path: path, inode: number.uint64Value, id: ids[index]))
            }
            return result
        }
    }

    private func receive(_ events: [Rename]?) {
        guard let events else {
            renames = UninstallerSupport.TrashRenames()
            return
        }
        for event in events {
            let url = URL(fileURLWithPath: event.path, isDirectory: true)
            if let move = renames.accept(url, inode: event.inode, eventID: event.id, home: home) {
                offer(move)
            }
        }
    }

    private func start() {
        guard stream == nil else { return }
        let roots = ["/Applications", home.appendingPathComponent("Applications").path,
                     UninstallerSupport.trashURL(home: home).path]
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagUseExtendedData)
        let callback: FSEventStreamCallback = { stream, _, count, paths, flags, ids in
            let watcher = TrashAppWatcher.shared
            guard stream == watcher.stream,
                  let records = unsafeBitCast(paths, to: NSArray.self) as? [[String: Any]],
                  records.count == count else { return }
            watcher.receive(Rename.batch(records, flags: UnsafeBufferPointer(start: flags, count: count),
                                          ids: UnsafeBufferPointer(start: ids, count: count)))
        }
        guard let created = FSEventStreamCreate(nil, callback, nil, roots as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                0.15, flags) else { return }
        FSEventStreamSetDispatchQueue(created, .main)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return
        }
        stream = created
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
        renames = UninstallerSupport.TrashRenames()
    }

    private func offer(_ move: UninstallerSupport.TrashMove) {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder",
              AppUninstaller.shared.canOfferTrashCleanup(of: move) else { return }
        appDelegate()?.openUninstaller(for: move.selection.url, trashMove: move)
    }
}
