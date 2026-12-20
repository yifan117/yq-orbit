// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Rework paste planning, ordered reuse, capture decisions and durable save completion.
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import Carbon.HIToolbox
import Combine
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import SwiftUI

enum ClipboardHistoryMoveDirection {
    case up
    case down
}

/// Opt-in clipboard history. It records plain text and, optionally, copied
/// images and files; keeps a small local history. Confidential pasteboard
/// content is excluded; guessing sensitive text is a separate opt-in.
final class ClipboardHistoryService: ObservableObject {
    static let shared = ClipboardHistoryService()

    @Published private(set) var entries: [ClipboardHistoryEntry] = [] {
        didSet {
            entriesStamp &+= 1
            searchCache.prune(keeping: entries)
            // The result array holds full entry texts, so a cleared or edited
            // history's content must not linger in it until the next search.
            filterCache.removeAll()
            for work in deferredSearchWork.values { work.cancel() }
            deferredSearchWork.removeAll()
            // Keeps latestPasteboardEntry from outliving the entry it points
            // to: removing it, clearing recent/all, or trimming to a smaller
            // limit must stop the preview from claiming stale content is
            // still the latest copy. Editing history does not rewrite the
            // pasteboard, so only unchanged content may keep its preview.
            if let current = latestPasteboardEntry {
                latestPasteboardEntry = entries.first {
                    $0.id == current.id && $0.text == current.text
                }
            }
        }
    }
    /// The entry most recently put on the system pasteboard, whether from a
    /// fresh external copy or from reusing an existing entry. This is what
    /// the optional "show latest copy" menu bar item follows instead of
    /// `entries.first`, which is wrong whenever anything is pinned, since
    /// pinned entries always sort first there.
    @Published private(set) var latestPasteboardEntry: ClipboardHistoryEntry?
    let capturedEntry = PassthroughSubject<ClipboardHistoryEntry, Never>()
    @Published private(set) var isRunning = false {
        didSet {
            // A stop and restart can both finish before the next target check.
            if oldValue != isRunning { pendingCommandBarPaste?.cancel() }
        }
    }
    @Published private(set) var shortcutRegistrationFailed = false
    @Published private(set) var quickBatchEntryIDs: Set<UUID> = []
    @Published var quickQuery = "" {
        didSet {
            if quickQuery != oldValue {
                resetQuickSelection()
            }
        }
    }
    /// The highlighted entry itself, not its row: a copy arriving while the
    /// window is open inserts above it, and a position would then point at
    /// a different entry than the one Return is about to paste.
    @Published private(set) var quickSelectionID: UUID?
    @Published private(set) var quickSelectionIsVisible = false
    @Published private(set) var quickWindowPresentationID = UUID()
    @Published private(set) var quickPreviewPresented = UserDefaults.standard.bool(
        forKey: DefaultsKey.clipboardHistoryQuickPreview
    )
    /// Read again on every opening, so the window's frame and its content
    /// always agree, even if the setting changes while it is open.
    @Published private(set) var quickLayout = ClipboardHistoryLayout.current()
    /// ⌘ held over the shelf: its cards show their ⌘1 to ⌘9.
    @Published private(set) var quickCommandHeld = false

    private var timer: Timer?
    /// Entries age out with nothing new copied, so the retention window is
    /// also checked on its own clock instead of only after each capture.
    private var retentionTimer: Timer?
    /// The entry open in the preview editor. Expiring it mid-edit would swap
    /// the preview and throw the unsaved draft away, so the retention window
    /// skips it until the editor lets go; the next trim then applies as usual.
    var editingEntryID: UUID?
    private var lastChangeCount = 0
    /// Only an explicitly temporary write can make the previous clipboard's
    /// return silent. Ordinary copies never establish a pending restore.
    private var pendingRestore: (previous: ClipboardHistoryEntry, at: Date)?
    /// The poll reads the pasteboard off the main thread: while a password
    /// prompt is up the pasteboard server can take seconds to answer, and a
    /// blocked main thread stalls every event tap with it, so typing freezes
    /// system wide (issue #189). The shared access lane also keeps the URL
    /// cleaner from touching AppKit's mutable pasteboard cache concurrently.
    private var captureState = ClipboardHistoryCaptureState()
    /// Keep at most one history write queued or executing, even after its
    /// caller timed out. A blocked provider cannot accumulate user actions.
    private var copyInFlight = false
    private static let pasteboardTimeout: TimeInterval = 5
    private var panel: NSPanel?
    var historyWindow: NSWindow? { panel }
    private var panelResizeObserver: NSObjectProtocol?
    private var panelMoveObserver: NSObjectProtocol?
    private var adjustingPanelFrame = false
    private var panelSizeLimit: ClipboardPanelSizeLimit?
    private var keyMonitor: Any?
    private var modifierMonitor: Any?
    private var localClickMonitor: Any?
    private var outsideClickMonitor: Any?
    private var activationObserver: NSObjectProtocol?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var registeredShortcut: GlobalShortcut?
    private var pasteTargetApp: NSRunningApplication?
    private var plainPasteTargetPID: pid_t?
    private weak var pendingPlainPaste: ClipboardHistoryPasteRequest?
    private weak var pendingCommandBarPaste: ClipboardHistoryPasteRequest?
    private var promptedForAccessibility = false
    /// Writes coalesce per mutation cycle; the JSON encode and the disk write
    /// stay off the main thread (a full history of long texts is real work),
    /// serialized so blobs land in mutation order.
    private static let persistQueue = DispatchQueue(label: "com.yqsoftware.utilities.clipboard-persist",
                                                    qos: .utility)
    private var persistScheduled = false
    private var persistenceGeneration = 0
    /// True while the history still lives in the legacy UserDefaults blob;
    /// only a store-file write that really landed retires that blob, so a
    /// crash mid-migration never loses entries.
    private var migrateLegacyBlob = false

    private init() {
        load()
    }

    func syncWithPreferences() {
        if AppFeature.clipboardHistory.isAvailable,
           UserDefaults.standard.bool(forKey: DefaultsKey.clipboardHistoryEnabled) {
            start()
            syncHotkey()
        } else {
            stop()
            unregisterHotkey()
        }
    }

    /// Skips capturing pasteboard changes up to the given change count. Quick
    /// tools that rewrite the pasteboard transiently (paste as plain text)
    /// use this so their intermediate writes never churn the history.
    func ignoreNextChange(upTo changeCount: Int) {
        lastChangeCount = max(lastChangeCount, changeCount)
    }

    /// ClipboardAutoClearService calls this after it actually empties the
    /// system pasteboard, so the menu bar preview stops showing content that
    /// is no longer there. Deliberately separate from ignoreNextChange:
    /// a transient rewrite-then-restore (paste as plain text) also calls
    /// that, but the pasteboard's real content never changed there, so the
    /// preview must not clear in that case.
    func pasteboardWasCleared() {
        latestPasteboardEntry = nil
    }

    func copy(_ entry: ClipboardHistoryEntry, completion: @escaping (Bool) -> Void) {
        copy([entry], completion: completion)
    }

    func copy(_ selectedEntries: [ClipboardHistoryEntry], completion: @escaping (Bool) -> Void) {
        copyRecordingChangeCount(selectedEntries) { completion($0 != nil) }
    }

    private func copyRecordingChangeCount(_ selectedEntries: [ClipboardHistoryEntry],
                                          completion: @escaping (Int?) -> Void) {
        guard !selectedEntries.isEmpty else {
            completion(nil)
            return
        }
        writeToPasteboard(selectedEntries) { [weak self] changeCount in
            if changeCount != nil {
                self?.touch(selectedEntries.map(\.id))
                self?.latestPasteboardEntry = selectedEntries.count == 1 ? selectedEntries[0] : nil
            }
            completion(changeCount)
        }
    }

    /// Freeze the last count seen before the pick. When capture is off, the
    /// bar takes its own count while showing previously saved rows.
    var observedChangeCount: Int? {
        isRunning && !captureState.needsBaseline ? lastChangeCount : nil
    }

    /// Edits keep the ID. Only changes to metadata, including promotion
    /// after a successful copy, may leave a displayed row valid.
    func containsCommandBarEntry(_ entry: ClipboardHistoryEntry) -> Bool {
        guard let current = entries.first(where: { $0.id == entry.id }) else { return false }
        return current.kind == entry.kind && current.text.utf8.elementsEqual(entry.text.utf8)
            && current.imageFile == entry.imageFile && current.filePaths == entry.filePaths
    }

    func copyForCommandBar(_ entry: ClipboardHistoryEntry, expected: Int,
                           request: ClipboardHistoryPasteRequest, isCurrent: @escaping () -> Bool,
                           completion: @escaping (Int?) -> Void) {
        pendingCommandBarPaste = request
        writeToPasteboard([entry], paste: (expected, request, isCurrent)) { [weak self] count in
            guard let count else { completion(nil); return }
            guard isCurrent() else {
                if self?.lastChangeCount == count { self?.latestPasteboardEntry = nil }
                completion(nil)
                return
            }
            self?.touch([entry.id])
            self?.latestPasteboardEntry = entry
            completion(count)
        }
    }

    /// Failure includes an expired request. The lane remains serialized and
    /// admission stays occupied until the underlying operation actually ends.
    private func writeToPasteboard(_ list: [ClipboardHistoryEntry],
                                   paste: (expected: Int, request: ClipboardHistoryPasteRequest,
                                           isCurrent: () -> Bool)? = nil,
                                   completion: @escaping (Int?) -> Void) {
        guard !copyInFlight, let plan = Self.plannedWrite(for: list) else {
            completion(nil)
            return
        }

        func publish(isExpired: () -> Bool) -> ClipboardHistoryWriteResult? {
            let board = NSPasteboard.general
            guard let paste else { return plan.write(to: board, isExpired: isExpired) }
            return plan.writeForPaste(
                to: board, expected: paste.expected,
                isCurrent: { TransientPaste.confirmOnMain(paste.isCurrent) },
                isCancelled: { isExpired() || !paste.request.isValid }
            )
        }

        copyInFlight = true
        GeneralPasteboardAccess.shared.async(timeout: Self.pasteboardTimeout, publish, then: { result in
            completion(result.flatMap { $0.succeeded ? $0.changeCount : nil })
        }, didFinish: { [weak self] result in
            self?.finishHistoryWrite(result, request: paste?.request)
        })
    }

    // Delivery can time out while a provider still owns the lane. Only the
    // actual finish releases admission and accounts for partial writes.
    private func finishHistoryWrite(_ result: ClipboardHistoryWriteResult?,
                                    request: ClipboardHistoryPasteRequest?) {
        copyInFlight = false
        guard let result, result.changeCount >= lastChangeCount else { return }
        lastChangeCount = result.changeCount
        // A newer capture owns its preview, even when this request expired.
        if let request, !result.succeeded || !request.isValid {
            latestPasteboardEntry = nil
        }
    }

    /// What to put on the pasteboard once it is cleared, or nil when the
    /// content is gone (image purged from the store, files deleted or on an
    /// ejected volume) and the copy must abort with the user's clipboard
    /// intact. Resolving on the caller's thread also keeps the AppKit work a
    /// write may need — RTFD attachments, TIFF rendering — on the main thread
    /// it has always run on; only the pasteboard calls move to the lane.
    private static func plannedWrite(for list: [ClipboardHistoryEntry])
        -> ClipboardHistoryWrite? {
        guard let first = list.first else { return nil }
        func single() -> ClipboardHistoryWrite? {
            switch first.kind {
            case .files: return files(first.filePaths)
            case .text: return .text(first.text)
            case .image:
                guard let name = first.imageFile, let png = ClipboardImageStore.imageData(named: name) else {
                    return nil
                }
                return .image(png: png, tiff: NSBitmapImageRep(data: png)?.tiffRepresentation)
            }
        }
        func files(_ paths: [String]) -> ClipboardHistoryWrite? {
            let existing = paths.compactMap { path -> NSURL? in
                let file = URL(fileURLWithPath: path)
                return FileManager.default.fileExists(atPath: file.path) ? file as NSURL : nil
            }
            return existing.isEmpty ? nil : .files(existing)
        }
        guard list.count > 1, let mode = ClipboardHistoryBatch.pasteMode(for: list) else { return single() }
        switch mode {
        case .text(let value): return .text(value)
        case .files(let paths): return files(paths)
        case .rich(let parts):
            return richBatchAttributedString(parts).map {
                .rich($0, plain: ClipboardHistoryBatch.richPlainText(parts))
            }
        }
    }

    /// Text and images interleaved in list order, as one attributed string:
    /// rich targets (Notes, Mail, TextEdit) paste everything together. Image
    /// attachments travel as PNG file wrappers, which RTFD serializes intact.
    /// A selected image whose stored payload is gone aborts the whole write
    /// (returns nil), keeping the same invariant as the single-entry path:
    /// stale content never silently vanishes from a paste after the user's
    /// clipboard was already overwritten.
    private static func richBatchAttributedString(_ parts: [ClipboardHistoryBatch.RichPart])
        -> NSAttributedString? {
        let result = NSMutableAttributedString()
        for part in parts {
            switch part {
            case let .text(text):
                result.append(NSAttributedString(string: text + "\n"))
            case let .image(name):
                guard let data = ClipboardImageStore.imageData(named: name) else { return nil }
                let wrapper = FileWrapper(regularFileWithContents: data)
                wrapper.preferredFilename = name
                let attachment = NSTextAttachment(fileWrapper: wrapper)
                result.append(NSAttributedString(attachment: attachment))
                result.append(NSAttributedString(string: "\n"))
            }
        }
        return result.length > 0 ? result : nil
    }

    /// A reused recent entry moves to the top of the recent ones, the way a
    /// fresh copy of the same content does, and a selection keeps the order
    /// it was pasted in. A pinned entry keeps its place: pinned entries hold
    /// an order set by hand and the first ⌘1 to ⌘9 shortcuts.
    private func touch(_ entryIDs: [UUID]) {
        let requested = Set(entryIDs)
        guard entries.contains(where: { requested.contains($0.id) }) else { return }
        let timestamp = Date()
        var pins: [ClipboardHistoryEntry] = []
        var rest: [ClipboardHistoryEntry] = []
        var promoted: [UUID: [ClipboardHistoryEntry]] = [:]
        for var row in entries {
            let touched = requested.contains(row.id)
            if touched { row.copiedAt = timestamp }
            if row.isPinned { pins.append(row) }
            else if touched { promoted[row.id, default: []].append(row) }
            else { rest.append(row) }
        }
        // Drain each bucket once, in paste order. A repeated request ID
        // neither duplicates a row nor changes its first position.
        for id in entryIDs {
            if let rows = promoted.removeValue(forKey: id) { pins.append(contentsOf: rows) }
        }
        entries = pins + rest
        save()
    }

    func togglePin(_ entry: ClipboardHistoryEntry) {
        let original = entries
        guard let index = original.firstIndex(where: { $0.id == entry.id }) else { return }
        let preview = latestPasteboardEntry
        var moved = original[index]
        if moved.isPinned {
            moved = ClipboardHistoryEditing.unpinned(moved)
        } else {
            moved.pinnedAt = Date()
        }

        // Publish both groups together. The preview observer must never see
        // the row disappear during a move between groups.
        var pins: [ClipboardHistoryEntry] = moved.isPinned ? [moved] : []
        var recent: [ClipboardHistoryEntry] = moved.isPinned ? [] : [moved]
        for position in original.indices where position != index {
            let row = original[position]
            if row.isPinned { pins.append(row) } else { recent.append(row) }
        }
        entries = pins + recent
        if !keepEdit(of: moved.id, from: original), let preview,
           preview.id == moved.id, preview.text == moved.text {
            // Trimming can drop the moved row before keepEdit rolls back.
            latestPasteboardEntry = original[index]
        }
    }

    func remove(_ entry: ClipboardHistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        var selected = quickBatchEntryIDs
        selected.remove(entry.id)
        quickBatchEntryIDs = selected
        save()
    }

    @discardableResult
    func updateText(_ entry: ClipboardHistoryEntry, to draft: String) -> Bool {
        guard entry.kind == .text,
              let text = ClipboardHistoryEditing.storableText(draft),
              let index = entries.firstIndex(where: { $0.id == entry.id })
        else { return false }
        if entries[index].text == text { return true }
        let previousEntries = entries
        entries[index].text = text
        return keepEdit(of: entry.id, from: previousEntries)
    }

    @discardableResult
    func setNote(_ entry: ClipboardHistoryEntry, to draft: String) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return false }
        let note = ClipboardHistoryEditing.normalizedNote(draft)
        if entries[index].note == note { return true }
        let previousEntries = entries
        entries[index].note = note
        return keepEdit(of: entry.id, from: previousEntries, mustStaySaved: true)
    }

    /// Asks for the entry's note above whatever is showing it; beeps when the note can't be kept.
    func promptNote(for entry: ClipboardHistoryEntry, in window: @escaping () -> NSWindow?) {
        let text = FeatureStrings.clipboard(L10n.shared.language)
        // Let the context menu close before the dialog opens.
        DispatchQueue.main.async { [weak self] in
            guard let value = NSAlert.textAboveIsland(text.noteTitle, initial: entry.note ?? "",
                                                      placeholder: text.noteTitle,
                                                      action: text.save, cancel: text.cancel,
                                                      over: window())
            else { return }
            if self?.setNote(entry, to: value) == false { NSSound.beep() }
        }
    }

    /// Keeps an in-place edit of one entry and saves it, or puts `previousEntries`
    /// back when trimming would drop the entry or any pinned entry. A note also
    /// needs an unpinned entry to still fit the saved file.
    private func keepEdit(of id: UUID, from previousEntries: [ClipboardHistoryEntry],
                          mustStaySaved: Bool = false) -> Bool {
        trimToLimit()
        guard let edited = entries.first(where: { $0.id == id }),
              ClipboardHistoryEditing.preservesPinnedEntries(from: previousEntries, in: entries),
              edited.isPinned
                ? ClipboardHistoryEditing.pinnedEntriesFit(entries, byteLimit: encodedHistoryByteLimit)
                : !mustStaySaved
                    || ClipboardHistoryEditing.recentEntryFits(id, in: entries, byteLimit: encodedHistoryByteLimit)
        else {
            entries = previousEntries
            return false
        }
        save()
        return true
    }

    /// Deletes only the unpinned entries the confirmation counted, as they
    /// were then, so a copy that lands while it is open survives, even one
    /// that copies a counted entry again, and the count shown is the count
    /// removed.
    func clearRecent(_ confirmed: [UUID: Date]) {
        entries.removeAll { !$0.isPinned && confirmed[$0.id] == $0.copiedAt }
        pruneQuickBatchSelection()
        save()
    }

    func canMove(_ entry: ClipboardHistoryEntry, _ direction: ClipboardHistoryMoveDirection) -> Bool {
        moveDestination(for: entry, direction) != nil
    }

    func move(_ entry: ClipboardHistoryEntry, _ direction: ClipboardHistoryMoveDirection) {
        guard let from = entries.firstIndex(where: { $0.id == entry.id }),
              let to = moveDestination(for: entry, direction)
        else { return }
        entries.swapAt(from, to)
        save()
    }

    var pinnedEntries: [ClipboardHistoryEntry] {
        entries.filter(\.isPinned)
    }

    var recentEntries: [ClipboardHistoryEntry] {
        entries.filter { !$0.isPinned }
    }

    /// What a "Clear unpinned" confirmation counts: each unpinned entry and
    /// when it was last copied.
    var recentEntriesSnapshot: [UUID: Date] {
        Dictionary(recentEntries.map { ($0.id, $0.copiedAt) }, uniquingKeysWith: { first, _ in first })
    }

    var filteredQuickEntries: [ClipboardHistoryEntry] {
        filteredEntries(matching: quickQuery)
    }

    var selectedQuickEntryID: UUID? {
        selectedQuickEntry?.id
    }

    var quickBatchCount: Int {
        quickBatchEntries.count
    }

    var selectedQuickEntry: ClipboardHistoryEntry? {
        let matches = filteredQuickEntries
        return matches.first { $0.id == quickSelectionID } ?? matches.first
    }

    func isQuickBatchSelected(_ entry: ClipboardHistoryEntry) -> Bool {
        quickBatchEntryIDs.contains(entry.id)
    }

    func toggleQuickBatchSelection(_ entry: ClipboardHistoryEntry) {
        quickSelectionID = entry.id
        var selected = quickBatchEntryIDs
        if selected.contains(entry.id) {
            selected.remove(entry.id)
        } else {
            selected.insert(entry.id)
        }
        quickBatchEntryIDs = selected
    }

    /// Finder-style shift-click: selects everything between the last row the
    /// user touched and the clicked one.
    func extendQuickBatchSelection(to entry: ClipboardHistoryEntry) {
        let matches = filteredQuickEntries
        guard let target = matches.firstIndex(where: { $0.id == entry.id }) else { return }
        let anchor = selectedQuickIndex(in: matches)
        let ids = ClipboardHistoryBatch.rangeSelectionIDs(allIDs: matches.map(\.id),
                                                          anchor: anchor,
                                                          target: target)
        quickBatchEntryIDs = quickBatchEntryIDs.union(ids)
        quickSelectionID = entry.id
        quickSelectionIsVisible = true
    }

    /// Selects every visible result, so "search, select all, copy" works.
    func selectAllQuickEntries() {
        let visible = filteredQuickEntries.map(\.id)
        guard !visible.isEmpty else { return }
        quickBatchEntryIDs = quickBatchEntryIDs.union(visible)
    }

    func toggleSelectedQuickEntryBatchSelection() {
        guard let entry = selectedQuickEntry else { return }
        toggleQuickBatchSelection(entry)
    }

    func clearQuickBatchSelection() {
        quickBatchEntryIDs = []
    }

    /// Bumped by the `entries` didSet; lets the search cache below notice any
    /// mutation without every mutating site having to remember it.
    private var entriesStamp = 0
    private var filterCache: [ClipboardHistorySearchSurface: ClipboardHistorySearchResults] = [:]
    private var searchCache = ClipboardHistorySearchCache()
    private var deferredSearchWork: [ClipboardHistorySearchSurface: Task<Void, Never>] = [:]

    func cancelSearch(on surface: ClipboardHistorySearchSurface) {
        deferredSearchWork.removeValue(forKey: surface)?.cancel()
        filterCache[surface] = nil
    }

    func filteredEntries(matching query: String, surface: ClipboardHistorySearchSurface = .quick,
                         onDeferredResults: (() -> Void)? = nil) -> [ClipboardHistoryEntry] {
        // One ranking pass over a large history of long texts costs real
        // time, and SwiftUI asks for the filtered list many times per
        // render. The last result is reused until the query, the language
        // or the history itself changes.
        let imageLabel = FeatureStrings.clipboard(L10n.shared.language).imageEntryLabel
        if let cache = filterCache[surface], cache.query == query,
           cache.stamp == entriesStamp, cache.imageLabel == imageLabel {
            return cache.result
        }
        deferredSearchWork.removeValue(forKey: surface)?.cancel()
        guard !entries.isEmpty else {
            searchCache.clear()
            filterCache[surface] = (query, entriesStamp, imageLabel, [])
            return []
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty {
            filterCache[surface] = (query, entriesStamp, imageLabel, entries)
            return entries
        }
        let candidates = searchCache.candidates(for: entries,
                                                stamp: entriesStamp,
                                                imageLabel: imageLabel)
        let ranked = ClipboardHistorySearch.rankedIndexes(candidates: candidates, matching: query)
        let result = ranked.compactMap { entries.indices.contains($0) ? entries[$0] : nil }
        filterCache[surface] = (query, entriesStamp, imageLabel, result)
        scheduleDeferredSearch(candidates: candidates,
                               indexedRanking: ranked,
                               query: query,
                               imageLabel: imageLabel,
                               stamp: entriesStamp, surface: surface, onDeferredResults: onDeferredResults)
        return result
    }

    /// Scores complete documents off-main so suffix-only and already visible
    /// matches both settle in the same order as a full-text search.
    private func scheduleDeferredSearch(candidates: [ClipboardHistorySearchCandidate],
                                        indexedRanking: [Int], query: String, imageLabel: String,
                                        stamp: Int, surface: ClipboardHistorySearchSurface,
                                        onDeferredResults: (() -> Void)?) {
        guard candidates.contains(where: \.isIndexTruncated) else { return }
        let snapshot = entries
        let finish: @MainActor ([ClipboardHistoryEntry]?) -> Void = { [weak self] replacement in
            guard let self, !Task.isCancelled, self.entriesStamp == stamp,
                  var cache = self.filterCache[surface], cache.query == query, cache.imageLabel == imageLabel
            else { return }
            self.deferredSearchWork.removeValue(forKey: surface)
            guard let replacement else { return }
            cache.result = replacement
            self.filterCache[surface] = cache
            self.objectWillChange.send()
            onDeferredResults?()
        }

        deferredSearchWork[surface] = Task.detached(priority: .utility) {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let order = ClipboardHistorySearch.rankedIndexes(
                candidates: candidates, matching: query,
                completeText: { snapshot[$0].searchableText(imageLabel: imageLabel) },
                isCancelled: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            // Resolve indexes against the same snapshot that was ranked, off main.
            await finish(order == indexedRanking ? nil : order.map { snapshot[$0] })
        }
    }

    func copyQuickEntry(at index: Int) {
        let matches = filteredQuickEntries
        guard matches.indices.contains(index) else { return }
        copyQuickEntry(matches[index])
    }

    func copySelectedQuickEntry() {
        let selectedEntries = quickEntriesForPrimaryAction()
        guard !selectedEntries.isEmpty else { return }
        if selectedEntries.count == 1 {
            copyQuickEntry(selectedEntries[0])
        } else {
            copyQuickEntries(selectedEntries)
        }
    }

    func copySelectedQuickEntryOnly() {
        let selectedEntries = quickEntriesForPrimaryAction()
        guard !selectedEntries.isEmpty else { return }
        if selectedEntries.count == 1 {
            copyOnlyQuickEntry(selectedEntries[0])
        } else {
            copyOnlyQuickEntries(selectedEntries)
        }
    }

    func togglePinSelectedQuickEntry() {
        guard let entry = selectedQuickEntry else { return }
        togglePin(entry)
    }

    func removeSelectedQuickEntries() {
        let selectedEntries = quickEntriesForPrimaryAction()
        guard !selectedEntries.isEmpty else { return }
        let idsToRemove = Set(selectedEntries.map(\.id))
        let position = selectedQuickIndex(in: filteredQuickEntries)
        entries.removeAll { idsToRemove.contains($0.id) }
        var selected = quickBatchEntryIDs
        selected.subtract(idsToRemove)
        quickBatchEntryIDs = selected
        // The highlight stays where the removed entry was.
        let remaining = filteredQuickEntries
        quickSelectionID = remaining.isEmpty ? nil : remaining[min(position, remaining.count - 1)].id
        save()
    }

    /// Where the pointer sat when the keyboard last moved the selection. Rows
    /// scrolling under a still pointer report hover, and hover would otherwise
    /// take the preview back from the row the arrow keys chose.
    private(set) var keyboardSelectionPointer: NSPoint?

    func moveQuickSelection(_ delta: Int) {
        // Out of the way while the keys drive, back at the first real move.
        NSCursor.setHiddenUntilMouseMoves(true)
        keyboardSelectionPointer = NSEvent.mouseLocation
        let matches = filteredQuickEntries
        guard !matches.isEmpty else {
            quickSelectionID = nil
            quickSelectionIsVisible = false
            return
        }
        let current = selectedQuickIndex(in: matches)
        let index = quickSelectionIsVisible ? min(max(current + delta, 0), matches.count - 1) : current
        quickSelectionID = matches[index].id
        quickSelectionIsVisible = true
    }

    /// The window leaves the screen at once; the paste waits for the write,
    /// because pasting before it lands would paste whatever the user had
    /// copied before. A stale entry leaves the clipboard untouched and pastes
    /// nothing at all.
    func copyQuickEntry(_ entry: ClipboardHistoryEntry) {
        copyQuickEntries([entry])
    }

    func copyQuickEntries(_ selectedEntries: [ClipboardHistoryEntry]) {
        let target = pasteTargetApp
        let presentation = quickWindowPresentationID
        hideHistoryWindow()
        pasteTargetApp = nil
        copyRecordingChangeCount(selectedEntries) { [weak self] changeCount in
            guard let changeCount else {
                NSSound.beep()
                return
            }
            self?.pasteIntoPreviousApp(target, presentation: presentation, changeCount: changeCount)
        }
    }

    func editImage(_ entry: ClipboardHistoryEntry) {
        guard AppFeature.screenshot.isAvailable else { return }
        func dismissHistory() {
            hideHistoryWindow()
            (NSApp.delegate as? AppDelegate)?.closePopover()
        }

        switch entry.kind {
        case .text:
            return
        case .files:
            guard let file = ClipboardHistoryImageSupport.copiedImageFileURL(entry) else { return }
            dismissHistory()
            ScreenshotService.shared.editImage(at: file)
        case .image:
            guard let directory = ClipboardImageStore.directory else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let capture = autoreleasepool { () -> ScreenshotSelectionController.Capture? in
                    guard let image = ClipboardHistoryImageSupport.editorImage(for: entry, directory: directory)
                    else { return nil }
                    return ScreenshotService.imageCapture(from: image)
                }
                DispatchQueue.main.async {
                    guard AppFeature.screenshot.isAvailable else { return }
                    guard let capture else { return NSSound.beep() }
                    dismissHistory()
                    NotchService.shared.perform { ScreenshotService.shared.openEditor(with: capture) }
                }
            }
        }
    }

    /// No paste follows these two, so nothing has to wait for the write: the
    /// window closes now and a stale entry simply leaves the clipboard as the
    /// user left it.
    func copyOnlyQuickEntry(_ entry: ClipboardHistoryEntry) {
        // Closing first lets its last check read what the panel copied
        // before this write replaces it.
        hideHistoryWindow()
        copy(entry) { if !$0 { NSSound.beep() } }
        pasteTargetApp = nil
    }

    func copyOnlyQuickEntries(_ selectedEntries: [ClipboardHistoryEntry]) {
        hideHistoryWindow()
        copy(selectedEntries) { if !$0 { NSSound.beep() } }
        pasteTargetApp = nil
    }

    private func start() {
        guard timer == nil else {
            isRunning = true
            return
        }
        let timer = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            self?.captureIfChanged()
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        let retentionTimer = Timer(timeInterval: 3_600, repeats: true) { [weak self] _ in
            self?.trimToLimit()
        }
        retentionTimer.tolerance = 600
        RunLoop.main.add(retentionTimer, forMode: .common)
        self.retentionTimer = retentionTimer
        isRunning = true
        ClipboardIgnoredApps.shared.setHistoryRunning(true)
        captureState.restart()
        captureIfChanged()
    }

    private func stop() {
        invalidatePlainPaste()
        timer?.invalidate()
        timer = nil
        retentionTimer?.invalidate()
        retentionTimer = nil
        isRunning = false
        ClipboardIgnoredApps.shared.setHistoryRunning(false)
        captureState.invalidate()
        pendingRestore = nil
        // Otherwise the last known copy keeps showing in the menu bar preview
        // for the moment between history starting to watch again and the
        // baseline check actually answering, instead of going blank right
        // away like the rest of the feature does while stopped.
        latestPasteboardEntry = nil
    }

    /// What the background pasteboard read hands back to the main thread.
    private enum CapturedContent {
        case transient
        case files([String])
        case image((data: Data, width: Int, height: Int), containsSensitiveText: Bool = false)
        case text(String, original: String? = nil)
    }

    private func captureIfChanged(historyPanelClosing: Bool = false) {
        guard isRunning, let ticket = captureState.begin() else { return }
        let initial = captureState.needsBaseline
        let start = lastChangeCount
        let includeMedia = UserDefaults.standard.bool(forKey: DefaultsKey.clipboardHistoryIncludeImagesFiles)
        let panelOwnedKeys = historyPanelClosing || panel?.isKeyWindow == true
        typealias Poll = (count: Int, payload: CapturedContent?, writer: String?, remote: Bool)

        func read(_ expired: () -> Bool) -> Poll? {
            let board = NSPasteboard.general
            let count = board.changeCount
            if expired() { return nil }
            guard initial || count != start, let payload = Self.readPasteboard(includeImagesFiles: includeMedia) else {
                return (count, nil, nil, false)
            }
            return (count, payload, board.string(forType: .source), board.types?.contains(.remoteClipboard) == true)
        }

        GeneralPasteboardAccess.shared.async(timeout: Self.pasteboardTimeout, read, then: { [weak self] poll in
            guard let self else { return }
            guard let poll else {
                self.captureState.expire(ticket)
                return
            }
            guard self.isRunning, self.captureState.accepts(ticket) else { return }

            // Decide privacy on delivery. A spreadsheet may return as the
            // unformatted original after a paste.
            func filtersSecrets() -> Bool {
                UserDefaults.standard.bool(forKey: DefaultsKey.clipboardHistoryFilterSensitiveText)
            }
            func normalize(_ payload: CapturedContent) -> CapturedContent? {
                switch payload {
                case .image(_, true) where filtersSecrets(): return nil
                case .text(_, let raw?) where self.entries.contains(where: { $0.kind == .text && $0.text == raw }):
                    return .text(raw)
                default: return payload
                }
            }
            let payload = poll.payload.flatMap(normalize)
            if initial {
                self.lastChangeCount = max(self.lastChangeCount, poll.count)
                self.captureState.didBaseline()
                self.latestPasteboardEntry = payload.flatMap(self.matchingEntry)
                return
            }

            // Every completed non-baseline poll rotates the app window,
            // including a poll with an unchanged count.
            let origin = ClipboardIgnoredApps.shared.sourceSinceLastCheck(
                declared: poll.writer, remote: poll.remote, historyPanelIsKey: panelOwnedKeys,
                historyPanelClosing: historyPanelClosing)
            guard let count = ClipboardHistoryChangeCount.accepted(read: poll.count, since: start,
                                                                    last: self.lastChangeCount) else { return }
            self.lastChangeCount = count
            let previous = poll.count > start ? self.latestPasteboardEntry : nil
            let restore = poll.count > start ? self.pendingRestore : nil
            self.pendingRestore = nil
            self.latestPasteboardEntry = nil
            guard let payload else { return }
            if case .transient = payload {
                self.pendingRestore = previous.map { (previous: $0, at: Date()) } ?? restore
                return
            }
            guard !origin.excluded else { return }

            func restoredID() -> UUID? {
                guard let restore, self.matchingEntry(for: payload)?.id == restore.previous.id,
                      ClipboardHistoryPasteRestore.isWithinWindow(capturedAt: restore.at, now: Date()) else { return nil }
                return restore.previous.id
            }
            if let id = restoredID() {
                if case .text(let raw, _) = payload {
                    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty, raw.count <= ClipboardHistoryEditing.maxCharacters,
                          !filtersSecrets() || !self.looksSensitive(value) else { return }
                }
                self.touch([id])
                self.latestPasteboardEntry = self.entries.first { $0.id == id }
                return
            }
            let preserve = origin.fromHistoryPanel
            switch payload {
            case .transient: return
            case .text(let value, _): self.promote(value, source: origin.bundleID, keepsSource: preserve)
            case .files(let values): self.promoteFiles(values, source: origin.bundleID, keepsSource: preserve)
            case .image(let value, _): self.promoteImage(value, source: origin.bundleID, keepsSource: preserve)
            }
        }, didFinish: { [weak self] _ in self?.captureState.finish() })
    }

    /// The saved entry, if any, whose content is exactly what was just read
    /// off the pasteboard — the same field comparisons promote/promoteImage/
    /// promoteFiles use to recognize a re-copy of something already saved.
    private func matchingEntry(for content: CapturedContent) -> ClipboardHistoryEntry? {
        switch content {
        case .transient: return nil
        case .text(let text, _):
            return entries.first(where: { $0.kind == .text && $0.text == text })
        case .image(let image, _):
            let hash = Self.sha256Hex(image.data)
            return entries.first(where: { $0.kind == .image && $0.imageHash == hash })
        case .files(let paths):
            return entries.first(where: { $0.kind == .files && $0.filePaths == paths })
        }
    }

    /// Runs on the shared pasteboard lane: everything in here may block behind
    /// the pasteboard server, which is exactly why it stays off the main thread.
    private static func readPasteboard(includeImagesFiles: Bool) -> CapturedContent? {
        let board = NSPasteboard.general
        let formats = board.types ?? []
        let names = formats.map(\.rawValue)
        guard !ClipboardHistorySensitiveText.isConcealed(names) else { return nil }
        if ClipboardHistorySensitiveText.isTransient(names) { return .transient }

        if includeImagesFiles, let files = copiedFilePaths(from: board) {
            let screenshot = ClipboardHistoryCapturePolicy.isCopiedScreenshot(
                files, in: ScreenshotSupport.copiedFilesDirectory())
            if screenshot { return copiedPNGImage(from: board).map { .image($0) } }
            return .files(files)
        }

        func bitmap(cells: String?) -> CapturedContent? {
            guard includeImagesFiles, let png = copiedPNGImage(from: board) else { return nil }
            let sensitive = cells.map {
                ClipboardHistorySensitiveText.looksSensitive($0.trimmingCharacters(in: .whitespacesAndNewlines))
            } ?? false
            return .image(png, containsSensitiveText: sensitive)
        }
        if let cells = ClipboardHistoryPasteboardText.cellText(from: board, types: formats) {
            return cells.count <= ClipboardHistoryEditing.maxCharacters ? .text(cells) : bitmap(cells: cells)
        }
        if let image = bitmap(cells: nil) { return image }
        let raw = board.string(forType: .string)
        let link = webURLString(from: board)
        guard let preferred = ClipboardHistoryPasteboardText.preferredText(webURLString: link, plainText: raw) else {
            return nil
        }
        let hasLink = formats.contains(.URL) || names.contains("NSURLPboardType")
        return .text(preferred, original: hasLink || raw == preferred ? nil : raw)
    }

    private static let maxCopiedFiles = 100
    private static let maxImageBytes = 16 * 1024 * 1024
    private static let maxRawImageBytes = 64 * 1024 * 1024

    private static func copiedFilePaths(from pasteboard: NSPasteboard) -> [String]? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                                options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty,
              urls.count <= maxCopiedFiles
        else { return nil }
        return urls.map { $0.standardizedFileURL.path }
    }

    private static func copiedPNGImage(from pasteboard: NSPasteboard)
        -> (data: Data, width: Int, height: Int)? {
        func bitmap(_ bytes: Data, limit: Int) -> NSBitmapImageRep? {
            guard bytes.count <= limit, let image = NSBitmapImageRep(data: bytes),
                  image.pixelsWide > 0, image.pixelsHigh > 0 else { return nil }
            return image
        }

        // Keep original PNG bytes for deduplication. TIFF is an alternative
        // only when no PNG was supplied, never a retry for a rejected PNG.
        if let png = pasteboard.data(forType: .png) {
            guard let image = bitmap(png, limit: maxImageBytes) else { return nil }
            return (png, image.pixelsWide, image.pixelsHigh)
        }
        guard let tiff = pasteboard.data(forType: .tiff),
              let image = bitmap(tiff, limit: maxRawImageBytes),
              let png = image.representation(using: .png, properties: [:]),
              png.count <= maxImageBytes else { return nil }
        return (png, image.pixelsWide, image.pixelsHigh)
    }

    private func promoteImage(_ image: (data: Data, width: Int, height: Int), source: String?,
                              keepsSource: Bool) {
        let digest = Self.sha256Hex(image.data)
        let prior = entries.first { $0.kind == .image && $0.imageHash == digest }
        let row: ClipboardHistoryEntry
        if let prior {
            entries.removeAll { $0.id == prior.id }
            row = ClipboardHistoryEntry(id: prior.id, text: "", pinnedAt: prior.pinnedAt, kind: .image,
                                        imageFile: prior.imageFile, imageHash: digest, imageWidth: prior.imageWidth,
                                        imageHeight: prior.imageHeight, note: prior.note)
        } else {
            guard let file = ClipboardImageStore.store(image.data) else { return }
            row = ClipboardHistoryEntry(text: "", kind: .image, imageFile: file, imageHash: digest,
                                        imageWidth: image.width, imageHeight: image.height)
        }
        insertPromoted(row, source: keepsSource && prior != nil ? prior?.sourceBundleID : source)
    }

    private func promoteFiles(_ paths: [String], source: String?, keepsSource: Bool) {
        let matches: (ClipboardHistoryEntry) -> Bool = { $0.kind == .files && $0.filePaths == paths }
        let prior = entries.first(where: matches)
        entries.removeAll(where: matches)
        let row = ClipboardHistoryEntry(id: prior?.id ?? UUID(), text: "", pinnedAt: prior?.pinnedAt,
                                        kind: .files, filePaths: paths, note: prior?.note)
        insertPromoted(row, source: keepsSource && prior != nil ? prior?.sourceBundleID : source)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func webURLString(from pasteboard: NSPasteboard) -> String? {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]
        if let url = urls?.first(where: { isWebURL($0) }) {
            return url.absoluteString
        }
        for type in [NSPasteboard.PasteboardType("public.url"),
                     NSPasteboard.PasteboardType("NSURLPboardType")] {
            if let value = pasteboard.string(forType: type),
               let url = URL(string: value),
               isWebURL(url) {
                return url.absoluteString
            }
        }
        return nil
    }

    private static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host != nil
    }

    private func promote(_ text: String, source: String?, keepsSource: Bool) {
        guard text.count <= ClipboardHistoryEditing.maxCharacters else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if UserDefaults.standard.bool(forKey: DefaultsKey.clipboardHistoryFilterSensitiveText),
           looksSensitive(trimmed) {
            return
        }

        let matches: (ClipboardHistoryEntry) -> Bool = { $0.kind == .text && $0.text == text }
        let prior = entries.first(where: matches)
        entries.removeAll(where: matches)
        let row = ClipboardHistoryEntry(id: prior?.id ?? UUID(), text: text, pinnedAt: prior?.pinnedAt, note: prior?.note)
        insertPromoted(row, source: keepsSource && prior != nil ? prior?.sourceBundleID : source)
    }

    func trimToLimit() {
        let limit = Defaults.sanitizedClipboardHistoryLimit(
            UserDefaults.standard.integer(forKey: DefaultsKey.clipboardHistoryLimit)
        )
        let retentionDays = Defaults.sanitizedClipboardHistoryRetentionDays(
            UserDefaults.standard.integer(forKey: DefaultsKey.clipboardHistoryRetentionDays)
        )
        let trimmed = ClipboardHistoryEditing.retainedEntries(entries,
                                                              recentLimit: limit,
                                                              retentionDays: retentionDays,
                                                              ageExemptIDs: Set([editingEntryID].compactMap { $0 }))
        if trimmed != entries {
            entries = trimmed
            save()
        }
    }

    /// The saved file drops whatever it cannot hold, pinned items included, so
    /// a pin or an edit that would push them past it is refused instead.
    private var encodedHistoryByteLimit: Int { ClipboardHistoryEditing.maxEncodedHistoryBytes }

    private var firstRecentIndex: Int {
        entries.firstIndex { !$0.isPinned } ?? entries.endIndex
    }

    /// A copy taken again takes the app it came from this time.
    private func insertPromoted(_ entry: ClipboardHistoryEntry, source: String?) {
        var entry = entry
        entry.sourceBundleID = source
        let insertion = entry.isPinned ? entries.startIndex : firstRecentIndex
        entries.insert(entry, at: insertion)
        latestPasteboardEntry = entry
        capturedEntry.send(entry)
        normalizeEntryOrder()
        trimToLimit()
        save()
    }

    private func normalizeEntryOrder() {
        let pinned = entries.filter(\.isPinned)
        let recent = entries.filter { !$0.isPinned }
        entries = pinned + recent
    }

    private func moveDestination(for entry: ClipboardHistoryEntry,
                                 _ direction: ClipboardHistoryMoveDirection) -> Int? {
        // Slices preserve the indices used by move, even for interleaved groups.
        func sameGroup(_ row: ClipboardHistoryEntry) -> Bool { row.isPinned == entry.isPinned }
        guard let current = entries.firstIndex(where: { sameGroup($0) && $0.id == entry.id })
        else { return nil }
        switch direction {
        case .up: return entries[..<current].lastIndex(where: sameGroup)
        case .down: return entries[(current + 1)...].firstIndex(where: sameGroup)
        }
    }

    private func looksSensitive(_ text: String) -> Bool {
        ClipboardHistorySensitiveText.looksSensitive(text)
    }

    /// The history file. Entries used to live as one blob inside UserDefaults,
    /// but the preferences plist is rewritten whole on every copy and macOS
    /// pushes back past a few megabytes, which a large history of long texts
    /// can reach. Without a resolvable home the blob stays in UserDefaults.
    private static var storeURL: URL? {
        PrivateFileStore.containerURL?.appendingPathComponent("ClipboardHistory.json")
    }

    private static func storedHistoryData(at url: URL) -> Data? {
        guard let values = try? url.resourceValues(
            forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              ClipboardHistoryEditing.canLoadEncodedHistory(byteCount: values.fileSize),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              ClipboardHistoryEditing.canLoadEncodedHistory(byteCount: data.count)
        else { return nil }
        return data
    }

    private func load() {
        let defaults = UserDefaults.standard
        let key = DefaultsKey.clipboardHistoryEntries
        let disk = Self.storeURL.flatMap(Self.storedHistoryData(at:))
        guard let bytes = disk ?? defaults.data(forKey: key) else { return }
        if disk == nil { migrateLegacyBlob = Self.storeURL != nil }
        guard ClipboardHistoryEditing.canLoadEncodedHistory(byteCount: bytes.count),
              let history = try? JSONDecoder().decode([ClipboardHistoryEntry].self, from: bytes) else { return }

        // Only a decoded file supersedes a legacy blob. The first poll
        // independently establishes which saved entry the board still holds.
        if disk != nil && defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
        entries = ClipboardHistoryEntry.restoringUniqueIDs(history)
        normalizeEntryOrder()
        trimToLimit()
        let images = Set(entries.compactMap(\.imageFile))
        let files = Set(entries.flatMap(\.filePaths))
        ClipboardImageStore.cleanup(keeping: images, filePaths: files)
        if migrateLegacyBlob { save() }
    }

    /// Coalesces the saves of one mutation cycle into a single persist.
    private func save() {
        persistenceGeneration &+= 1
        guard !persistScheduled else { return }
        persistScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.persistScheduled = false
            self.persist()
        }
    }

    private func persist() {
        let snapshot = entries
        let revision = persistenceGeneration
        let migrating = migrateLegacyBlob
        Self.persistQueue.async { [weak self] in
            guard let saved = ClipboardHistoryEditing.encodedHistory(snapshot) else { return }
            let destination = Self.storeURL
            let key = DefaultsKey.clipboardHistoryEntries
            if let destination {
                PrivateFileStore.createDirectory(at: destination.deletingLastPathComponent())
                guard PrivateFileStore.write(saved.data, to: destination) else { return }
            } else {
                UserDefaults.standard.set(saved.data, forKey: key)
            }

            // Only the matching revision may adopt a truncated snapshot.
            // Always sweep against live references after a successful save.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.persistenceGeneration == revision && saved.entries != snapshot {
                    self.entries = saved.entries
                }
                let live = self.entries
                ClipboardImageStore.cleanup(keeping: Set(live.compactMap(\.imageFile)),
                                            filePaths: Set(live.flatMap(\.filePaths)))
            }
            if migrating && destination != nil {
                UserDefaults.standard.removeObject(forKey: key)
                DispatchQueue.main.async { [weak self] in self?.migrateLegacyBlob = false }
            }
        }
    }

    /// Runs any deferred persist right now and waits for the write to land.
    /// Quit must not race the async pipeline: the last mutation of a session
    /// (often a privacy minded Clear) has to be durable before the process
    /// dies.
    func flushBeforeTermination() {
        invalidatePlainPaste()
        TransientPaste.shared.finishHistoryRestoreBeforeTermination()
        if persistScheduled {
            persistScheduled = false
            persist()
        }
        Self.persistQueue.sync {}
    }

    // MARK: - Shortcut

    func syncHotkey() {
        let wanted = UserDefaults.standard.bool(forKey: DefaultsKey.clipboardHistoryEnabled)
            && UserDefaults.standard.bool(forKey: DefaultsKey.clipboardHistoryShortcutEnabled)
        wanted ? registerHotkey() : unregisterHotkey()
    }

    private func registerHotkey() {
        enum HistoryKey {
            static let identifier = EventHotKeyID(signature: 0x5655_434C, id: 3) // VUCL
        }
        let key = DefaultsKey.clipboardHistoryShortcut
        let wanted = GlobalShortcut.saved(for: key, fallback: .clipboardDefault)
        guard hotKeyRef == nil || registeredShortcut != wanted else { return }
        unregisterHotkey()

        let dispatcher = GetEventDispatcherTarget()
        if hotKeyHandler == nil {
            var press = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
            let context = Unmanaged.passUnretained(self).toOpaque()
            InstallEventHandler(dispatcher, { _, event, context in
                let ignored = OSStatus(eventNotHandledErr)
                guard let event, let context else { return ignored }
                var received = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &received)
                guard status == noErr, received.signature == HistoryKey.identifier.signature,
                      received.id == HistoryKey.identifier.id else { return ignored }
                let owner = Unmanaged<ClipboardHistoryService>.fromOpaque(context).takeUnretainedValue()
                DispatchQueue.main.async { owner.toggleHistoryWindow() }
                return noErr
            }, 1, &press, context, &hotKeyHandler)
        }

        // unregisterHotkey cleared both fields. Publish a replacement only
        // when Carbon returned a usable registration.
        var registration: EventHotKeyRef?
        let result = RegisterEventHotKey(wanted.carbonKeyCode, wanted.carbonModifiers,
                                         HistoryKey.identifier, dispatcher, 0, &registration)
        guard result == noErr, let registration else {
            shortcutRegistrationFailed = true
            return
        }
        hotKeyRef = registration
        registeredShortcut = wanted
        SystemShortcutTakeover.claim(key, shortcut: wanted)
    }

    /// Lets go of the global key while a shortcut field is listening, so the
    /// user can record the very combination this feature uses. The next
    /// `syncWithPreferences` takes it back.
    func suspendShortcut() {
        invalidatePlainPaste()
        pendingCommandBarPaste?.cancel()
        unregisterHotkey()
    }

    private func unregisterHotkey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            SystemShortcutTakeover.release(DefaultsKey.clipboardHistoryShortcut)
        }
        hotKeyRef = nil
        registeredShortcut = nil
        shortcutRegistrationFailed = false
    }

    // MARK: - Quick window

    func toggleQuickPreview() {
        setQuickPreviewPresented(!quickPreviewPresented)
    }

    func setQuickPreviewPresented(_ presented: Bool) {
        guard presented != quickPreviewPresented else { return }
        quickPreviewPresented = presented
        UserDefaults.standard.set(presented, forKey: DefaultsKey.clipboardHistoryQuickPreview)
        // The list window grows to make room for the preview. The shelf keeps
        // its frame and gives the preview part of the strip.
        guard quickLayout == .list, let panel, panel.isVisible else { return }
        let previousFrame = panel.frame
        resize(panel, to: preferredPanelSize(visibleFrame: panel.screen?.visibleFrame
                                            ?? NSScreen.pointerVisibleFrame),
               around: previousFrame, animated: true)
    }

    func toggleHistoryWindow() {
        if NotchSupport.routesClipboardWindow(), NotchService.shared.showClipboard(toggle: true) { return }
        if panel?.isVisible == true, !shelfIsSlidingOut {
            hideHistoryWindow()
        } else {
            showHistoryWindow()
        }
    }

    func showHistoryWindow(preferNotch: Bool = true) {
        if preferNotch, NotchSupport.routesClipboardWindow(), NotchService.shared.showClipboard() { return }
        let panel = ensurePanel()
        // Invalidate the old completion before replacing its frame animation.
        // A plain setFrame would let the slide move the reopened window again.
        shelfSlideGeneration += 1
        shelfIsSlidingOut = false
        shelfDepartureWork = []
        if let shelf = panel as? ClipboardShelfPanel, shelf.allowsFrameBelowScreen {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                shelf.animator().setFrame(shelf.frame, display: false)
            }
            shelf.allowsFrameBelowScreen = false
        }
        rememberPasteTarget()
        refreshQuickLayout()
        quickQuery = ""
        clearQuickBatchSelection()
        resetQuickSelection()
        position(panel)
        installKeyMonitor(for: panel)
        installDismissMonitors(for: panel)
        // A copy made just before opening is read while the panel does not
        // hold the keys yet, so it keeps the app it came from.
        captureIfChanged()
        panel.alphaValue = 1
        if quickLayout == .cards, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            slideShelf(panel, in: true)
            return
        }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// Bumped by every opening and closing, so a slide that finishes after a
    /// newer one began leaves the window to the newer one.
    private var shelfSlideGeneration = 0
    private var shelfIsSlidingOut = false
    /// What waits for the shelf to finish sliding away: until then it keeps
    /// the keyboard, so a Command-V sent to the app behind would land in the
    /// shelf instead.
    private var shelfDepartureWork: [() -> Void] = []

    private func afterShelfLeaves(_ work: @escaping () -> Void) {
        guard shelfIsSlidingOut else {
            work()
            return
        }
        shelfDepartureWork.append(work)
    }

    private func shelfDidLeave() {
        shelfIsSlidingOut = false
        let work = shelfDepartureWork
        shelfDepartureWork = []
        work.forEach { $0() }
    }

    /// The shelf rises from below the screen's bottom edge and sinks back
    /// there. The window is placed fully off screen at the far end, so the
    /// whole height travels.
    private func slideShelf(_ panel: NSPanel, in comingIn: Bool) {
        if !comingIn { shelfSlideGeneration += 1 }
        let generation = shelfSlideGeneration
        shelfIsSlidingOut = !comingIn
        let shown = panel.frame
        let hidden = shown.offsetBy(dx: 0, dy: -(shown.height + 8))
        (panel as? ClipboardShelfPanel)?.allowsFrameBelowScreen = true
        if comingIn {
            panel.setFrame(hidden, display: false)
            panel.orderFrontRegardless()
            panel.makeKey()
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = comingIn ? 0.3 : 0.2
            context.timingFunction = comingIn
                ? CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                : CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(comingIn ? shown : hidden, display: true)
        }, completionHandler: { [weak self, weak panel] in
            guard let self, let panel, self.shelfSlideGeneration == generation else { return }
            if !comingIn {
                panel.orderOut(nil)
                self.shelfDidLeave()
            }
            (panel as? ClipboardShelfPanel)?.allowsFrameBelowScreen = false
        })
    }

    func hideHistoryWindow(forPlainPaste: Bool = false) {
        if !forPlainPaste { invalidatePlainPaste() }
        cancelSearch(on: .quick)
        // Attribute the last copy before removing the panel from view.
        if !forPlainPaste, panel?.isVisible == true {
            captureIfChanged(historyPanelClosing: true)
        }
        removeKeyMonitor()
        removeDismissMonitors()
        defer { clearQuickBatchSelection() }

        // End any confirmation before deciding how to dismiss the shelf.
        if let panel, let sheet = panel.attachedSheet {
            panel.endSheet(sheet)
        }
        guard let panel, panel.isVisible, quickLayout == .cards,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            shelfSlideGeneration += 1
            panel?.orderOut(nil)
            shelfDidLeave()
            return
        }
        guard !shelfIsSlidingOut else { return }
        slideShelf(panel, in: false)
    }

    func rememberPasteTarget() {
        invalidatePlainPaste()
        quickWindowPresentationID = UUID()
        let ownBundleID = Bundle.main.bundleIdentifier
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != ownBundleID,
              app.activationPolicy == .regular,
              !app.isTerminated
        else {
            pasteTargetApp = nil
            return
        }
        pasteTargetApp = app
        plainPasteTargetPID = app.processIdentifier
    }

    private func invalidatePlainPaste() {
        plainPasteTargetPID = nil
        pendingPlainPaste?.cancel()
    }

    func canPastePlainText(_ entry: ClipboardHistoryEntry, presentation: UUID) -> Bool {
        guard entry.kind == .text, !entry.text.isEmpty, isRunning,
              presentation == quickWindowPresentationID,
              let app = pasteTargetApp, !app.isTerminated,
              let pid = plainPasteTargetPID, pid > 0, app.processIdentifier == pid
        else { return false }
        return ClipboardHistoryPasteTarget.acceptsSyntheticPaste(bundleID: app.bundleIdentifier)
    }

    var canPasteFromCommandBar: Bool {
        plainPasteSessionIsActive && panel?.isVisible != true && !anotherWindowHasKeys
    }

    private var plainPasteSessionIsActive: Bool {
        guard SessionActivity.shared.isActive, !ShortcutCapture.isCapturing, !IsSecureEventInputEnabled(),
              !CleaningModeManager.shared.isActive, NSApp.modalWindow == nil,
              let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true
        else { return false }
        return !KeepAwakeAutomationSupport.isScreenLocked(sessionDictionary: session)
    }

    /// A history pick is already plain text. Unlike ordinary Paste, this
    /// action must leave the previous clipboard in place, even on failure.
    func pasteQuickEntryAsPlainText(_ entry: ClipboardHistoryEntry, presentation: UUID) {
        guard canPastePlainText(entry, presentation: presentation),
              let app = pasteTargetApp, let pid = plainPasteTargetPID,
              let panel, panel.isVisible, panel.attachedSheet == nil,
              !shelfIsSlidingOut, !captureState.needsBaseline, !copyInFlight
        else { return NSSound.beep() }

        // Bind the request to what was observed at the click, before closing the shelf.
        let expected = lastChangeCount
        let filterKey = DefaultsKey.clipboardHistoryFilterSensitiveText
        let filtering = UserDefaults.standard.bool(forKey: filterKey)
        let request = ClipboardHistoryPasteRequest()
        let eligible = { [weak self] in
            guard let self, request.isValid, self.isRunning, AppFeature.clipboardHistory.isAvailable,
                  UserDefaults.standard.bool(forKey: DefaultsKey.clipboardHistoryEnabled),
                  UserDefaults.standard.bool(forKey: filterKey) == filtering else { return false }
            guard self.quickWindowPresentationID == presentation, self.plainPasteTargetPID == pid,
                  self.plainPasteSessionIsActive, !self.anotherWindowHasKeys else { return false }
            return !app.isTerminated && app.processIdentifier == pid
                && NSWorkspace.shared.frontmostApplication == app
                && self.entries.contains(entry) && AXIsProcessTrusted()
        }
        guard eligible() else { return NSSound.beep() }
        if filtering {
            let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ClipboardHistorySensitiveText.looksSensitive(trimmed) else { return NSSound.beep() }
        }

        // A temporary write changes the count itself. Only check the local count
        // before handing off, but keep validating the session throughout delivery.
        let ready = { [weak self] in eligible() && self?.panel?.isVisible == false }
        let send = { [weak self] in
            guard let self else { return }
            guard ready(), self.lastChangeCount == expected else { return NSSound.beep() }
            TransientPaste.shared.pasteHistoryText(
                entry.text, targetPID: pid, expectedChangeCount: expected, request: request,
                isCurrent: ready, didFail: { NSSound.beep() })
        }
        pendingPlainPaste = request
        pasteTargetApp = nil
        hideHistoryWindow(forPlainPaste: true)
        afterShelfLeaves {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { send() }
        }
    }

    /// The entry is already on the clipboard, so a paste that cannot follow
    /// says so the way Paste as Plain Text does (#186) instead of doing nothing.
    /// No target means the window opened over YQUtilities itself or an app
    /// without a Dock icon, where a pick is only a copy and stays silent.
    private func pasteIntoPreviousApp(_ app: NSRunningApplication?, presentation: UUID, changeCount: Int) {
        guard presentation == quickWindowPresentationID, let app else { return }
        if app.isTerminated { return NSSound.beep() }

        let pid = app.processIdentifier
        guard pid > 0, !anotherWindowHasKeys,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        // Copy-only destinations still get focus, without an Accessibility prompt.
        app.activate(options: [])
        guard ClipboardHistoryPasteTarget.acceptsSyntheticPaste(bundleID: app.bundleIdentifier) else { return }
        if !AXIsProcessTrusted() {
            guard !promptedForAccessibility else { return NSSound.beep() }
            promptedForAccessibility = true
            return Permissions.shared.requestAccessibility()
        }

        // Reading a promised clipboard item may outlast the original focus.
        let verifyAndPaste = { [weak self] in
            guard let self, self.pasteStillLands(in: app, presentation: presentation) else { return }
            self.readPasteboardChangeCount { observed in
                guard observed == changeCount else { return }
                if self.pasteStillLands(in: app, presentation: presentation) {
                    Self.postPasteShortcut(to: pid)
                }
            }
        }
        afterShelfLeaves {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { verifyAndPaste() }
        }
    }

    /// Checked right before Command-V goes out, well after the pick: the
    /// window it came from must still be the last one shown and closed, and
    /// the app it was meant for must still own the keyboard. A reopened
    /// window or a switch to another app keeps the entry on the clipboard
    /// and sends nothing, so the keystroke never lands somewhere else.
    private func pasteStillLands(in app: NSRunningApplication, presentation: UUID) -> Bool {
        guard quickWindowPresentationID == presentation, panel?.isVisible != true, !anotherWindowHasKeys, !app.isTerminated
        else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    // A nonactivating panel can take the keyboard while the target remains
    // frontmost. Only this shelf, while it is sliding out, may still hold it.
    private var anotherWindowHasKeys: Bool {
        guard let window = NSApp.keyWindow, window !== panel else { return false }
        return window.isVisible && window.isKeyWindow
    }

    func readPasteboardChangeCount(_ completion: @escaping (Int?) -> Void) {
        GeneralPasteboardAccess.shared.async(timeout: Self.pasteboardTimeout, { _ in
            NSPasteboard.general.changeCount
        }, then: completion)
    }

    private static func postPasteShortcut(to targetPID: pid_t) {
        preparePasteShortcut(to: targetPID)?()
    }

    /// Resolve the layout and construct both events on main. The history
    /// action can then check clipboard ownership and send without a queue hop.
    static func preparePasteShortcut(to targetPID: pid_t,
                                     key paste: CGKeyCode = GlobalShortcut.pasteKeyCode) -> (() -> Void)? {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source,
                                    virtualKey: paste,
                                    keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source,
                                  virtualKey: paste,
                                  keyDown: false)
        else { return nil }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        return {
            keyDown.postToPid(targetPID)
            keyUp.postToPid(targetPID)
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = ClipboardShelfPanel(contentRect: .zero,
                                        styleMask: [.titled, .closable,
                                                    .fullSizeContentView, .nonactivatingPanel],
                                        backing: .buffered,
                                        defer: false)
        panel.title = FeatureStrings.clipboard(L10n.shared.language).title
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        // Movable-by-background turns ⌘-click into a window-background grab
        // before any row sees it, which silently broke modifier clicks on
        // rows. The title bar strip still drags the window.
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = ClipboardShelfPanel.historyLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let sizeLimit = ClipboardPanelSizeLimit(minimumContentSize: { [weak self] in self?.panelMinimumContentSize() },
                                               visibleFrame: { $0.screen?.visibleFrame ?? NSScreen.pointerVisibleFrame })
        panel.delegate = sizeLimit
        panelSizeLimit = sizeLimit
        let host = NSHostingController(rootView: ClipboardQuickPanelView())
        // AppKit owns the window size; SwiftUI fills its content view.
        host.sizingOptions = []
        panel.contentViewController = host
        observePanelGeometry(panel)
        self.panel = panel
        return panel
    }

    private func observePanelGeometry(_ panel: NSPanel) {
        panelResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didEndLiveResizeNotification, object: panel, queue: .main
        ) { [weak self, weak panel] _ in
            guard let self, let panel, panel.isVisible, !self.adjustingPanelFrame else { return }
            self.savePanelSize(panel)
            // Resizing from the left or bottom also moves the origin, but
            // AppKit does not send didMove when the size changes with it.
            self.savePanelPosition(panel)
        }
        panelMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: panel, queue: .main
        ) { [weak self, weak panel] _ in
            guard let self, let panel else { return }
            self.savePanelPosition(panel)
        }
    }

    /// Read on every opening, so a layout picked in Settings applies the next
    /// time the window opens.
    private func refreshQuickLayout() {
        let layout = ClipboardHistoryLayout.current(in: UserDefaults.standard)
        if quickLayout != layout { quickLayout = layout }
    }

    /// The list keeps room for the batch actions and the preview while the
    /// user resizes it. The shelf does not resize.
    private func panelMinimumContentSize() -> NSSize? {
        quickLayout == .list ? ClipboardHistoryWindowSizing.minimumSize(preview: quickPreviewPresented) : nil
    }

    private func preferredPanelSize(visibleFrame: NSRect) -> NSSize {
        let defaults = UserDefaults.standard
        return ClipboardHistoryWindowSizing.contentSize(
            preview: quickPreviewPresented,
            savedWidth: defaults.double(forKey: DefaultsKey.clipboardHistoryWindowWidth),
            savedHeight: defaults.double(forKey: DefaultsKey.clipboardHistoryWindowHeight),
            visibleFrame: visibleFrame)
    }

    private func savePanelSize(_ panel: NSPanel) {
        guard quickLayout == .list,
              let size = ClipboardHistoryWindowSizing.savedCompactSize(
                  from: panel.contentRect(forFrameRect: panel.frame).size,
                  preview: quickPreviewPresented)
        else { return }
        UserDefaults.standard.set(Double(size.width), forKey: DefaultsKey.clipboardHistoryWindowWidth)
        UserDefaults.standard.set(Double(size.height), forKey: DefaultsKey.clipboardHistoryWindowHeight)
    }

    private func savePanelPosition(_ panel: NSPanel) {
        guard panel.isVisible, quickLayout == .list, !adjustingPanelFrame else { return }
        UserDefaults.standard.set(Double(panel.frame.minX), forKey: DefaultsKey.clipboardHistoryWindowX)
        UserDefaults.standard.set(Double(panel.frame.minY), forKey: DefaultsKey.clipboardHistoryWindowY)
    }

    /// Placed again on every open, so a changed display never strands it.
    /// Cards make a shelf along the bottom edge of the screen the pointer is
    /// on, over the Dock. The list keeps its chosen location when that
    /// display is still usable.
    private func position(_ panel: NSPanel) {
        adjustingPanelFrame = true
        defer { adjustingPanelFrame = false }
        panel.level = ClipboardShelfPanel.historyLevel
        let screen = NSScreen.pointerVisibleFrame
        switch quickLayout {
        case .cards:
            panel.styleMask.remove(.resizable)
            // The shelf draws its own rounded glass or material; the window
            // behind it stays clear so the desktop shows through the glass.
            panel.isOpaque = false
            panel.backgroundColor = .clear
            let full = NSScreen.pointerFrame
            panel.setFrame(NSRect(x: full.minX + 8, y: full.minY + 8,
                                  width: full.width - 16,
                                  height: min(ClipboardHistoryWindowSizing.shelfHeight, screen.height - 16)),
                           display: true,
                           animate: false)
        case .list:
            panel.isOpaque = true
            panel.backgroundColor = .windowBackgroundColor
            panel.styleMask.insert(.resizable)
            let defaults = UserDefaults.standard
            if defaults.object(forKey: DefaultsKey.clipboardHistoryWindowX) != nil,
               defaults.object(forKey: DefaultsKey.clipboardHistoryWindowY) != nil,
               let restored = ClipboardHistoryWindowPlacement.restoredFrame(
                   origin: NSPoint(x: defaults.double(forKey: DefaultsKey.clipboardHistoryWindowX),
                                   y: defaults.double(forKey: DefaultsKey.clipboardHistoryWindowY)),
                   visibleFrames: NSScreen.screens.map(\.visibleFrame),
                   size: preferredPanelSize(visibleFrame:)) {
                panel.setFrame(restored, display: true, animate: false)
                return
            }
            let size = preferredPanelSize(visibleFrame: screen)
            let x = screen.midX - size.width / 2
            let y = min(screen.maxY - size.height - 54, screen.midY - size.height / 2)
            panel.setFrame(NSRect(x: max(screen.minX + 16, min(x, screen.maxX - size.width - 16)),
                                  y: max(screen.minY + 16, y),
                                  width: size.width,
                                  height: size.height),
                           display: true,
                           animate: false)
        }
    }

    private func resize(_ panel: NSPanel, to contentSize: NSSize,
                        around current: NSRect, animated: Bool) {
        adjustingPanelFrame = true
        defer { adjustingPanelFrame = false }
        var target = NSRect(origin: .zero, size: contentSize)
        target.origin.x = current.midX - target.width / 2
        target.origin.y = current.midY - target.height / 2

        let visibleFrame = panel.screen?.visibleFrame ?? NSScreen.pointerVisibleFrame
        target.origin.x = max(visibleFrame.minX + 16,
                              min(target.origin.x, visibleFrame.maxX - target.width - 16))
        target.origin.y = max(visibleFrame.minY + 16,
                              min(target.origin.y, visibleFrame.maxY - target.height - 16))
        panel.setFrame(target,
                       display: true,
                       animate: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func installKeyMonitor(for panel: NSPanel) {
        removeKeyMonitor()
        modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            let held = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command]
            if held != self.quickCommandHeld { self.quickCommandHeld = held }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            // An open confirmation owns Return and Escape.
            guard let self, let panel, event.window === panel, panel.attachedSheet == nil else { return event }
            // A multiline editor owns its normal editing keys, and any field
            // still composing owns them too. Outside composition the search
            // box keeps the list's shortcuts, as does the read-only preview:
            // only ⌘C and ⌘A, which the list declines below when nothing is
            // batch-selected, reach it.
            if let textView = panel.firstResponder as? NSTextView,
               ClipboardHistoryFocus.textViewOwnsKeys(isComposing: textView.hasMarkedText(),
                                                      isFieldEditor: textView.isFieldEditor,
                                                      isEditable: textView.isEditable) {
                return event
            }
            guard let action = self.quickAction(for: event) else { return event }
            action()
            return nil
        }
    }

    /// A nil action leaves the keystroke with the current editor. Check
    /// layout-independent actions before consulting the keyboard layout.
    private func quickAction(for event: NSEvent) -> (() -> Void)? {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let code = Int(event.keyCode)
        switch code {
        case kVK_Escape:
            switch ClipboardHistoryEscape.action(batchCount: quickBatchCount) {
            case .clearBatchSelection: return clearQuickBatchSelection
            case .hideWindow: return { self.hideHistoryWindow() }
            }
        case kVK_Space:
            if ClipboardHistoryPreview.handlesSpace(selectionIsVisible: quickSelectionIsVisible,
                                                    hasModifiers: !flags.isEmpty) {
                return toggleQuickPreview
            }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if flags.isEmpty { return copySelectedQuickEntry }
            if flags == [.shift] { return copySelectedQuickEntryOnly }
            if flags == [.command] && quickLayout == .list { return toggleSelectedQuickEntryBatchSelection }
            return nil
        default: break
        }

        let letter = event.charactersIgnoringModifiers?.lowercased()
        let deletion = code == kVK_Delete || code == kVK_ForwardDelete
        if flags == [.command] {
            // C and A follow the user's layout, including non-QWERTY keyboards.
            if letter == "c", ClipboardHistoryBatch.listOwnsCopyShortcut(batchCount: quickBatchCount) {
                return copySelectedQuickEntryOnly
            }
            if letter == "a", quickLayout == .list,
               ClipboardHistoryBatch.listOwnsSelectAllShortcut(
                    batchCount: quickBatchCount,
                    queryIsEmpty: quickQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                return selectAllQuickEntries
            }
            if deletion && ClipboardHistoryBatch.listOwnsDeleteShortcut(batchCount: quickBatchCount) {
                return removeSelectedQuickEntries
            }
        } else if flags == [.option] {
            if code == kVK_ANSI_P { return togglePinSelectedQuickEntry }
            if deletion { return removeSelectedQuickEntries }
        }
        if let step = ClipboardHistoryNavigation.step(keyCode: event.keyCode, modifiers: flags,
                                                      key: letter, layout: quickLayout) {
            return { self.moveQuickSelection(step) }
        }
        if flags == [.command], let index = Self.digitIndex(for: event.keyCode) {
            return { self.copyQuickEntry(at: index) }
        }
        return nil
    }

    private func installDismissMonitors(for panel: NSPanel) {
        removeDismissMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let handleClick = { [weak self, weak panel] (event: NSEvent, local: Bool) in
            guard let self, let panel, panel.isVisible,
                  Self.isDismissClick(event, local: local, panel: panel) else { return }
            self.hideHistoryWindow()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { event in
            handleClick(event, true)
            return event
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { event in
            handleClick(event, false)
        }

        let center = NSWorkspace.shared.notificationCenter
        activationObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            let id = app.bundleIdentifier
            if id == Bundle.main.bundleIdentifier || id == AssistiveKeyboard.bundleID { return }
            self.hideHistoryWindow()
        }
    }

    private static func isDismissClick(_ event: NSEvent, local: Bool, panel: NSPanel) -> Bool {
        if local {
            // Owned previews and the modal note editor are part of the interaction.
            return !window(event.window, belongsTo: panel) && !mouseIsInside(panel) && NSApp.modalWindow == nil
        }
        // A click on the Accessibility Keyboard can be typing into the panel.
        return event.windowNumber != panel.windowNumber && !mouseIsInside(panel)
            && !AssistiveKeyboard.ownsCocoaPoint(NSEvent.mouseLocation)
    }

    private static func mouseIsInside(_ panel: NSPanel) -> Bool {
        panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    /// The panel or a window it owns, such as a card's preview popover: a
    /// click there is not a click away from the history.
    private static func window(_ window: NSWindow?, belongsTo panel: NSPanel) -> Bool {
        var current = window
        while let candidate = current {
            if candidate === panel || candidate.sheetParent === panel { return true }
            current = candidate.parent
        }
        return false
    }

    private func removeDismissMonitors() {
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let modifierMonitor {
            NSEvent.removeMonitor(modifierMonitor)
            self.modifierMonitor = nil
        }
        quickCommandHeld = false
    }

    private func resetQuickSelection() {
        quickSelectionID = nil
        // The shelf shows its first card chosen until a search starts: Space
        // then types instead of previewing.
        quickSelectionIsVisible = quickLayout == .cards && quickQuery.isEmpty
    }

    func activateQuickCard(_ entry: ClipboardHistoryEntry, selectingOnly: Bool) {
        // A second click during dismissal must not replace the pending paste.
        guard !shelfIsSlidingOut else { return }
        if selectingOnly {
            selectQuickEntry(entry)
        } else {
            copyQuickEntry(entry)
        }
    }

    private func selectQuickEntry(_ entry: ClipboardHistoryEntry) {
        // Each publish redraws the window; a click on the chosen card changes nothing.
        if quickSelectionID != entry.id { quickSelectionID = entry.id }
        if !quickSelectionIsVisible { quickSelectionIsVisible = true }
    }

    func previewQuickEntry(_ entry: ClipboardHistoryEntry) {
        selectQuickEntry(entry)
        setQuickPreviewPresented(true)
    }

    func openClipboardSettings() {
        hideHistoryWindow()
        SettingsRouter.shared.page = .clipboard
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    private var quickBatchEntries: [ClipboardHistoryEntry] {
        let allIDs = entries.map(\.id)
        let indexes = ClipboardHistoryBatch.orderedSelectedIndexes(allIDs: allIDs,
                                                                  selectedIDs: quickBatchEntryIDs)
        return indexes.map { entries[$0] }
    }

    private func quickEntriesForPrimaryAction() -> [ClipboardHistoryEntry] {
        let batch = quickBatchEntries
        if !batch.isEmpty { return batch }
        guard let entry = selectedQuickEntry else { return [] }
        return [entry]
    }

    private func pruneQuickBatchSelection() {
        let validIDs = Set(entries.map(\.id))
        quickBatchEntryIDs = Set(quickBatchEntryIDs.filter { validIDs.contains($0) })
    }

    private static func digitIndex(for keyCode: UInt16) -> Int? {
        switch Int(keyCode) {
        case kVK_ANSI_1, kVK_ANSI_Keypad1: return 0
        case kVK_ANSI_2, kVK_ANSI_Keypad2: return 1
        case kVK_ANSI_3, kVK_ANSI_Keypad3: return 2
        case kVK_ANSI_4, kVK_ANSI_Keypad4: return 3
        case kVK_ANSI_5, kVK_ANSI_Keypad5: return 4
        case kVK_ANSI_6, kVK_ANSI_Keypad6: return 5
        case kVK_ANSI_7, kVK_ANSI_Keypad7: return 6
        case kVK_ANSI_8, kVK_ANSI_Keypad8: return 7
        case kVK_ANSI_9, kVK_ANSI_Keypad9: return 8
        default: return nil
        }
    }

    /// A highlighted entry that left the results falls back to the first.
    private func selectedQuickIndex(in matches: [ClipboardHistoryEntry]) -> Int {
        matches.firstIndex { $0.id == quickSelectionID } ?? 0
    }
}

/// File-backed storage for copied images: PNGs live in Application Support
/// (UserDefaults would balloon with base64), named by UUID and swept against
/// the live entry list after every save.
enum ClipboardImageStore {
    /// Decoded thumbnails retained between panel uses. Visible rows retain
    /// their own images; an evicted preview is decoded again from disk when
    /// needed. The cache itself enforces the budget: 32 MiB and at most 120
    /// entries, least recently used first, and gives half of it back on memory
    /// pressure.
    private static let thumbnails: ThumbnailCache<String, NSImage> = {
        let cache = ThumbnailCache<String, NSImage>(byteBudget: 32 * 1024 * 1024,
                                                    countLimit: 120)
        cache.monitorMemoryPressure()
        return cache
    }()

    static var directory: URL? {
        PrivateFileStore.containerURL?
            .appendingPathComponent("ClipboardImages", isDirectory: true)
    }

    static func store(_ data: Data) -> String? {
        guard let directory else { return nil }
        PrivateFileStore.createDirectory(at: directory)
        let name = UUID().uuidString + ".png"
        guard PrivateFileStore.write(data, to: directory.appendingPathComponent(name)) else {
            return nil
        }
        return name
    }

    static func imageData(named name: String) -> Data? {
        guard let directory else { return nil }
        return try? Data(contentsOf: directory.appendingPathComponent(name))
    }

    /// Downsampled preview for list rows, cached; loading full PNGs per row
    /// would drag the quick window. The decode itself lives in `Downsampler`.
    static func thumbnail(named name: String) -> NSImage? {
        thumbnail(for: .stored(name: name))
    }

    /// Where a list thumbnail comes from; also its identity for a row that
    /// loads it asynchronously.
    enum ThumbnailSource: Hashable {
        case stored(name: String)
        case file(path: String, maxPixelSize: CGFloat = 480)
    }

    static func cachedThumbnail(_ source: ThumbnailSource) -> NSImage? {
        thumbnails.value(for: key(for: source))
    }

    /// The same downsample as the synchronous lookups, off the main thread.
    /// A screenshot PNG takes tens of milliseconds to decode, and once the
    /// history held more screenshots than the cache fits, rows that decoded
    /// while drawing redid it on every search keystroke and froze the field.
    /// A row that is filtered out or scrolled away before its turn cancels
    /// its decode instead of queueing work nobody will see. The cache owns the
    /// decode lane and does nothing on the caller's thread on a miss.
    static func loadThumbnail(_ source: ThumbnailSource) async -> NSImage? {
        await thumbnails.value(for: key(for: source)) {
            guard let decoded = decodeThumbnail(source) else { return nil }
            return (value: decoded.image, cost: decoded.cost)
        }
    }

    private static func key(for source: ThumbnailSource) -> String {
        switch source {
        case .stored(let name):
            return "stored:\(name)"
        case .file(let path, let maxPixelSize):
            return "file:\(path):\(Int(maxPixelSize))"
        }
    }

    /// One decode for both thumbnail sources, on the caller's thread.
    private static func decodeThumbnail(_ source: ThumbnailSource) -> Downsampler.Thumbnail? {
        switch source {
        case .stored(let name):
            guard let directory else { return nil }
            return Downsampler.thumbnail(at: directory.appendingPathComponent(name), maxPixelSize: 480)
        case .file(let path, let maxPixelSize):
            guard isImageFile(atPath: path) else { return nil }
            return Downsampler.thumbnail(at: URL(fileURLWithPath: path), maxPixelSize: maxPixelSize)
        }
    }

    /// The Finder icon for a path, cached: the workspace lookup is a round
    /// trip, and a list row asks for it every time it is drawn.
    static func fileIcon(atPath path: String) -> NSImage {
        if let cached = fileIcons.object(forKey: path as NSString) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        fileIcons.setObject(icon, forKey: path as NSString)
        fileIconPaths = fileIconPaths.filter { fileIcons.object(forKey: $0 as NSString) != nil }
        fileIconPaths.insert(path)
        return icon
    }

    private static var fileIconPaths: Set<String> = []
    private static let fileIcons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 120
        return cache
    }()

    static func isImageFile(atPath path: String) -> Bool {
        ClipboardHistoryImageSupport.isImageFilePath(path)
    }

    /// Downsampled preview for a copied image file on disk, cached.
    static func fileThumbnail(atPath path: String, maxPixelSize: CGFloat = 480) -> NSImage? {
        thumbnail(for: .file(path: path, maxPixelSize: maxPixelSize))
    }

    /// A cache hit returns the retained image; a miss decodes once on the
    /// caller's thread and stores it with the bitmap cost it really occupies.
    private static func thumbnail(for source: ThumbnailSource) -> NSImage? {
        let key = key(for: source)
        if let cached = thumbnails.value(for: key) { return cached }
        guard let decoded = decodeThumbnail(source) else { return nil }
        thumbnails.insert(decoded.image, cost: decoded.cost, for: key)
        return decoded.image
    }

    static func imageDimensions(atPath path: String) -> (width: Int, height: Int)? {
        guard isImageFile(atPath: path),
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }

        func pixels(_ axis: CFString) -> Int? {
            guard let number = metadata[axis] as? NSNumber, number.intValue > 0 else { return nil }
            return number.intValue
        }
        guard let width = pixels(kCGImagePropertyPixelWidth),
              let height = pixels(kCGImagePropertyPixelHeight) else { return nil }
        let code = (metadata[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        switch CGImagePropertyOrientation(rawValue: code) {
        case .left, .right, .leftMirrored, .rightMirrored: return (height, width)
        default: return (width, height)
        }
    }

    static func imageDimensionsLabel(atPath path: String) -> String? {
        guard let dim = imageDimensions(atPath: path) else { return nil }
        return "\(dim.width)×\(dim.height)"
    }

    static func fileSizeString(atPath path: String) -> String? {
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]),
              let bytes = values.fileSize, bytes >= 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    static func cleanup(keeping names: Set<String>, filePaths: Set<String>) {
        // File icons do not depend on the availability of the image store.
        let obsolete = fileIconPaths.subtracting(filePaths)
        for path in obsolete { fileIcons.removeObject(forKey: path as NSString) }
        fileIconPaths.subtract(obsolete)

        let manager = FileManager.default
        guard let directory,
              let contents = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        for file in contents {
            let name = file.lastPathComponent
            guard !names.contains(name) else { continue }
            // Retire the preview even if the file has to be swept again later.
            try? manager.removeItem(at: file)
            thumbnails.removeValue(for: key(for: .stored(name: name)))
        }
    }
}

/// The hosting view rewrites the window's size limits on its first layout
/// pass, so a contentMinSize set on the panel is lost. Enforce the minimum
/// while the user resizes instead. The shelf has no minimum: it does not
/// resize and takes the size of the screen.
private final class ClipboardPanelSizeLimit: NSObject, NSWindowDelegate {
    private let minimumContentSize: () -> NSSize?
    private let visibleFrame: (NSWindow) -> NSRect

    init(minimumContentSize: @escaping () -> NSSize?, visibleFrame: @escaping (NSWindow) -> NSRect) {
        self.minimumContentSize = minimumContentSize
        self.visibleFrame = visibleFrame
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let contentSize = minimumContentSize() else { return frameSize }
        let minimum = sender.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
        return ClipboardHistoryWindowSizing.constrainedSize(
            NSSize(width: max(minimum.width, frameSize.width),
                   height: max(minimum.height, frameSize.height)),
            visibleFrame: visibleFrame(sender))
    }
}

/// AppKit keeps a titled window's frame on screen, which would cut the
/// shelf's slide short at the bottom edge. The constraint is lifted only
/// while the shelf slides.
private final class ClipboardShelfPanel: OverlayPanel {
    // A focused floating window can reach status bar level in full screen.
    // Stay one step above it, below pop-up menus and screen shields.
    static let historyLevel = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    var allowsFrameBelowScreen = false

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        allowsFrameBelowScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}
