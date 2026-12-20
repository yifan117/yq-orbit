// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: keep observations, publication state and file evidence together per progress.
// Modified by YQ Software Solutions on 2026-12-20. Revalidate progress updates.

import Foundation

/// Native observations and file evidence share the existing download queue.
/// Only immutable display values leave it; stopping never waits for file I/O.
final class NotchDownloadProgressObserver {
    private let folder: URL
    private let queue: DispatchQueue
    private let changed: ([NotchDownloadItem], [NotchDownloadItem]) -> Void
    private let cancellation = DispatchWorkItem {}
    private let refreshLock = NSLock()
    private var refreshQueued = false // Protected by refreshLock, including native callbacks.
    // Everything below is confined to queue.
    private final class Entry {
        let progress: Progress
        var publication: NotchDownloadPublication?
        var source: NotchDownloadSource?
        var observations: [NSKeyValueObservation] = []

        init(_ progress: Progress) { self.progress = progress }
    }

    private var entries: [UUID: Entry] = [:]
    private var finishedSources: [NotchDownloadSource: Date] = [:]

    init(folder: URL, queue: DispatchQueue,
         changed: @escaping ([NotchDownloadItem], [NotchDownloadItem]) -> Void) {
        self.folder = folder
        self.queue = queue
        self.changed = changed
    }

    func add(_ value: Progress, id: UUID) {
        let initial = NotchDownloadProgressSnapshot(value)
        queue.async { [self] in
            guard !cancellation.isCancelled, entries[id] == nil,
                  entries.count < NotchDownloadSupport.maximumObservedFiles else { return }
            let entry = Entry(value)
            if initial.fileURL != nil && initial.fileOperationKind != nil {
                guard attach(entry, to: initial) else { return }
            }
            entries[id] = entry
            let update: () -> Void = { [weak self] in self?.requestRefresh() }
            entry.observations = [
                value.observe(\.fractionCompleted) { _, _ in update() },
                value.observe(\.isPaused) { _, _ in update() },
                value.observe(\.isCancelled) { _, _ in update() },
                value.observe(\.isFinished) { _, _ in update() },
                // File metadata lives in userInfo. Foundation notifies the
                // dependent descriptions, not the fileURL convenience getter.
                value.observe(\.localizedDescription) { _, _ in update() },
                value.observe(\.localizedAdditionalDescription) { _, _ in update() },
            ]
            requestRefresh()
        }
    }

    func requestRefresh() {
        let schedule = refreshLock.withLock {
            guard !cancellation.isCancelled && !refreshQueued else { return false }
            refreshQueued = true
            return true
        }
        guard schedule else { return }
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.refreshLock.withLock { self.refreshQueued = false }
            self.refresh()
        }
    }

    func remove(_ id: UUID) {
        queue.async { [self] in
            guard !cancellation.isCancelled, let entry = entries.removeValue(forKey: id) else { return }
            entry.observations.removeAll()
            let snapshot = NotchDownloadProgressSnapshot(entry.progress)
            rememberCompletion(entry.source, snapshot: snapshot)
            let last = entry.publication?.item(snapshot, folder: folder)
            refresh(completed: last.flatMap { $0.completed ? [$0] : nil } ?? [])
        }
    }

    // Publishers may supply their URL and operation after registration.
    // Capture the file baseline only when both are available.
    private func attach(_ entry: Entry, to snapshot: NotchDownloadProgressSnapshot) -> Bool {
        guard let publication = NotchDownloadPublication(snapshot, folder: folder) else { return false }
        entry.publication = publication
        entry.source = source(of: entry.progress, matching: snapshot)
        return true
    }

    private func refresh(completed: [NotchDownloadItem] = []) {
        var items: [NotchDownloadItem] = []
        var expired: [UUID] = []
        for (id, entry) in entries {
            guard !cancellation.isCancelled else { return }
            let snapshot = NotchDownloadProgressSnapshot(entry.progress)
            if entry.publication == nil {
                if snapshot.fileURL == nil || snapshot.fileOperationKind == nil {
                    if snapshot.isCancelled || snapshot.isFinished { expired.append(id) }
                    continue
                }
                guard attach(entry, to: snapshot) else {
                    expired.append(id)
                    continue
                }
            }
            if let item = entry.publication?.item(snapshot, folder: folder) {
                items.append(item)
            } else {
                expired.append(id)
            }
        }
        for id in expired {
            guard let entry = entries.removeValue(forKey: id) else { continue }
            rememberCompletion(entry.source, snapshot: NotchDownloadProgressSnapshot(entry.progress))
        }
        if !cancellation.isCancelled { changed(items, completed) }
    }

    /// Called by the folder scan on this same queue. A browser's final path
    /// can name an extracted folder, so only the original publisher can prove
    /// that its missing partial finished instead of being cancelled.
    func didFinish(_ partial: NotchPartialDownload, at now: Date = Date()) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !cancellation.isCancelled, let source = partial.source else { return false }
        finishedSources = finishedSources.filter { now.timeIntervalSince($0.value) < 5 }
        var observed = false
        for entry in entries.values where entry.source == source {
            guard finished(NotchDownloadProgressSnapshot(entry.progress)) else { return false }
            observed = true
        }
        return observed || finishedSources[source] != nil
    }

    private func finished(_ snapshot: NotchDownloadProgressSnapshot) -> Bool {
        snapshot.isFinished && !snapshot.isCancelled
            && NotchDownloadSupport.publishedURL(snapshot, folder: folder) != nil
    }

    private func source(of value: Progress, matching initial: NotchDownloadProgressSnapshot) -> NotchDownloadSource? {
        // Check both sides of the filesystem lookup. Progress may have
        // moved to another destination or finished while the lookup ran.
        func activeURL() -> URL? {
            let observed = NotchDownloadProgressSnapshot(value)
            guard !observed.isCancelled, !observed.isFinished else { return nil }
            return NotchDownloadSupport.publishedURL(observed, folder: folder)
        }
        guard let url = activeURL(), url == NotchDownloadSupport.publishedURL(initial, folder: folder)
        else { return nil }
        let identity = NotchDownloadSupport.partialSource(at: url)
        return activeURL() == url ? identity : nil
    }

    private func rememberCompletion(_ source: NotchDownloadSource?, snapshot: NotchDownloadProgressSnapshot) {
        guard let source else { return }
        finishedSources.removeValue(forKey: source)
        guard finished(snapshot) else { return }
        let now = Date()
        finishedSources = finishedSources.filter { now.timeIntervalSince($0.value) < 5 }
        finishedSources[source] = now
        if finishedSources.count > NotchDownloadSupport.maximumObservedFiles,
           let oldest = finishedSources.min(by: { $0.value < $1.value })?.key {
            finishedSources.removeValue(forKey: oldest)
        }
    }

    func stop() {
        cancellation.cancel()
        queue.async { [self] in
            entries.removeAll()
            finishedSources.removeAll()
        }
    }
}
