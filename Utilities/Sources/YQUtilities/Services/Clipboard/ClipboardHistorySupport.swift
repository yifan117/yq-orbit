// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Preserve original indices during token highlighting.
// YQ modification 2026-12-20: Stream JSON previews and share text rendering and paste classification.
// YQ modification 2026-12-20: Rework clipboard matching, cache reuse and edit storage limits.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// How the history window shows its entries: a list in a window that keeps
/// the size the user gives it, or a shelf of cards along the bottom of the
/// screen.
enum ClipboardHistoryLayout: String, CaseIterable {
    case cards
    case list

    /// A value this version does not know, such as one from a newer
    /// version, reads as the default.
    static func current(in defaults: UserDefaults = .standard) -> ClipboardHistoryLayout {
        defaults.string(forKey: DefaultsKey.clipboardHistoryLayout).flatMap(Self.init(rawValue:)) ?? .list
    }

    /// Cards run left to right, so a plain side arrow walks them. A list
    /// leaves the side arrows to the search field's caret.
    var sideArrowsMoveSelection: Bool { self == .cards }
}

enum ClipboardHistoryWindowSizing {
    static let compactDefault = NSSize(width: 560, height: 420)
    static let compactMinimum = NSSize(width: 560, height: 300)
    static let previewExtra = NSSize(width: 280, height: 80)
    /// The cards' shelf: a toolbar row over one row of cards with room for
    /// their shadows and selection ring.
    static let shelfHeight: CGFloat = 335

    static func minimumSize(preview: Bool) -> NSSize {
        NSSize(width: compactMinimum.width + (preview ? previewExtra.width : 0),
               height: compactMinimum.height + (preview ? previewExtra.height : 0))
    }

    static func contentSize(preview: Bool, savedWidth: Double, savedHeight: Double,
                            visibleFrame: NSRect) -> NSSize {
        func dimension(_ saved: Double, minimum: CGFloat, fallback: CGFloat, extra: CGFloat) -> CGFloat {
            let compact = saved.isFinite && saved >= minimum ? CGFloat(saved) : fallback
            return compact + (preview ? extra : 0)
        }
        let width = dimension(savedWidth, minimum: compactMinimum.width,
                              fallback: compactDefault.width, extra: previewExtra.width)
        let height = dimension(savedHeight, minimum: compactMinimum.height,
                               fallback: compactDefault.height, extra: previewExtra.height)
        return constrainedSize(NSSize(width: width, height: height), visibleFrame: visibleFrame)
    }

    /// A small display takes precedence over the preferred minimum, both
    /// when opening the window and when dragging its resize handle.
    static func constrainedSize(_ size: NSSize, visibleFrame: NSRect) -> NSSize {
        NSSize(width: min(size.width, max(1, visibleFrame.width - 32)),
               height: min(size.height, max(1, visibleFrame.height - 32)))
    }

    static func savedCompactSize(from contentSize: NSSize, preview: Bool) -> NSSize? {
        let width = contentSize.width - (preview ? previewExtra.width : 0)
        let height = contentSize.height - (preview ? previewExtra.height : 0)
        guard width.isFinite, height.isFinite,
              width >= compactMinimum.width, height >= compactMinimum.height else { return nil }
        return NSSize(width: width, height: height)
    }
}

enum ClipboardHistoryWindowPlacement {
    static func restoredFrame(origin: NSPoint, visibleFrames: [NSRect],
                              size: (NSRect) -> NSSize) -> NSRect? {
        guard origin.x.isFinite, origin.y.isFinite else { return nil }
        let best = visibleFrames.reduce(nil as (area: CGFloat, screen: NSRect, frame: NSRect)?) { best, screen in
            let proposed = NSRect(origin: origin, size: size(screen))
            let overlap = screen.intersection(proposed)
            let area = overlap.width * overlap.height
            guard !overlap.isNull, area > (best?.area ?? 0) else { return best }
            return (area, screen, proposed)
        }
        guard let (_, screen, frame) = best else { return nil }
        let x = max(screen.minX, min(origin.x, screen.maxX - frame.width))
        let y = max(screen.minY, min(origin.y, screen.maxY - frame.height))
        return NSRect(x: x, y: y, width: frame.width, height: frame.height)
    }
}

/// Main-thread capture admission. Expiring a result does not release the
/// actual queued read; stop/start must not release it either.
struct ClipboardHistoryCaptureState {
    private(set) var generation = 0
    private(set) var inFlight = false
    private(set) var needsBaseline = true

    mutating func restart() {
        generation &+= 1
        needsBaseline = true
    }

    mutating func invalidate() {
        generation &+= 1
    }

    mutating func begin() -> Int? {
        guard !inFlight else { return nil }
        inFlight = true
        generation &+= 1
        return generation
    }

    func accepts(_ token: Int) -> Bool {
        token == generation
    }

    mutating func expire(_ token: Int) {
        if accepts(token) { invalidate() }
    }

    mutating func finish() {
        inFlight = false
    }

    mutating func didBaseline() {
        needsBaseline = false
    }
}

/// Dictation apps such as Superwhisper type by putting their text on the
/// clipboard, pasting it, and putting back whatever was there a moment later.
/// An explicit temporary-content mark lets history recognize that return
/// without treating ordinary repeated copies as a paste-and-restore.
enum ClipboardHistoryPasteRestore {
    /// How long after an explicitly temporary write the previous clipboard
    /// can come back without a second copy notice.
    static let window: TimeInterval = 3

    static func isWithinWindow(capturedAt: Date, now: Date) -> Bool {
        now >= capturedAt && now.timeIntervalSince(capturedAt) <= window
    }
}

/// Apps a history pick only copies into. Remote desktop clients rebuild the
/// remote keyboard from the physical keys, so a synthetic ⌘V or ⌃V arrives
/// without its modifier and types a bare "v" into the session (#3781). The
/// pick stays on the clipboard, which the client shares with the session, for
/// the user to paste themselves.
enum ClipboardHistoryPasteTarget {
    /// Windows App keeps the bundle identifier of Microsoft Remote Desktop.
    static let copyOnlyBundleIDs: Set<String> = [
        "com.microsoft.rdc.macos",
        "com.microsoft.rdc.mac",
    ]

    static func acceptsSyntheticPaste(bundleID: String?) -> Bool {
        bundleID.map { !copyOnlyBundleIDs.contains($0) } ?? true
    }
}

/// A trip to a different app or login session cancels a pick even if the
/// same app is back in front by the time a promised clipboard item renders.
/// Only the cancellation flag crosses onto the pasteboard queue.
final class ClipboardHistoryPasteRequest {
    private let lock = NSLock()
    private var cancelled = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let deadline = ContinuousClock.now + .seconds(5)
    var onCancel: (() -> Void)?

    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         local: NotificationCenter = .default,
         distributed: NotificationCenter = DistributedNotificationCenter.default()) {
        for name in [NSWorkspace.didDeactivateApplicationNotification,
                     NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            observe(name, in: workspace)
        }
        observe(Notification.Name("com.apple.screenIsLocked"), in: distributed)
        observe(NSWindow.didBecomeKeyNotification, in: local)
        observe(NSMenu.didBeginTrackingNotification, in: local)
        observe(NSApplication.willTerminateNotification, in: local)
    }

    private func observe(_ name: Notification.Name, in center: NotificationCenter) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.cancel()
        }
        observers.append((center, token))
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }

    var isValid: Bool { lock.withLock { !cancelled } && ContinuousClock.now < deadline }

    func cancel() {
        lock.withLock { cancelled = true }
        let restore = onCancel
        onCancel = nil
        restore?()
    }
}

/// Decides whether a polled pasteboard change count is a new copy.
///
/// The count normally only grows, but it lives in the pasteboard server
/// (pboard): when that process crashes or is restarted, launchd starts a new
/// one whose count begins again near zero. A plain `read > last` check then
/// rejects every later copy until the new count climbs past the old one,
/// which can take days, so history silently stops recording.
enum ClipboardHistoryChangeCount {
    /// The count to adopt, or nil when the read carries nothing new.
    /// - Parameters:
    ///   - read: the count observed by this poll.
    ///   - since: the last known count when this poll was scheduled. Every
    ///     count known then came from the same server before the read was
    ///     queued, so only a server restart can make `read` lower than it.
    ///   - last: the last known count now, which a write finishing while the
    ///     read was in flight (history copy, paste as plain text, auto-clear)
    ///     may have raised past `read`. That stale read stays rejected.
    static func accepted(read: Int, since: Int, last: Int) -> Int? {
        if read < since { return read }
        return read > last ? read : nil
    }
}

enum ClipboardHistoryEntryKind: String, Codable {
    case text
    case image
    case files
}

struct ClipboardHistoryEntry: Codable, Equatable, Identifiable {
    private(set) var id: UUID
    /// The content for text entries; empty for images and files, whose display
    /// strings are derived so they never go stale in storage.
    var text: String {
        didSet { characterCount = text.count }
    }
    private(set) var characterCount: Int
    var copiedAt: Date
    var pinnedAt: Date?
    let kind: ClipboardHistoryEntryKind
    /// Absolute paths for `.files` entries, in the order they were copied.
    let filePaths: [String]
    /// PNG file name inside the clipboard image store for `.image` entries.
    let imageFile: String?
    /// SHA-256 of the PNG data, so re-copying the same image refreshes the
    /// existing entry instead of storing a duplicate file.
    let imageHash: String?
    let imageWidth: Int?
    let imageHeight: Int?
    /// The app the copy came from, when the history could tell. Optional, so
    /// a history written before it existed still decodes, and an older
    /// version reading this file skips the key.
    var sourceBundleID: String?
    /// A short user-written label. Optional, so older histories decode and an
    /// older version reading this file skips the key.
    var note: String?

    init(id: UUID = UUID(),
         text: String,
         copiedAt: Date = Date(),
         pinnedAt: Date? = nil,
         kind: ClipboardHistoryEntryKind = .text,
         filePaths: [String] = [],
         imageFile: String? = nil,
         imageHash: String? = nil,
         imageWidth: Int? = nil,
         imageHeight: Int? = nil,
         note: String? = nil) {
        self.id = id
        self.text = text
        self.characterCount = text.count
        self.copiedAt = copiedAt
        self.pinnedAt = pinnedAt
        self.kind = kind
        self.filePaths = filePaths
        self.imageFile = imageFile
        self.imageHash = imageHash
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.note = note
    }

    /// Older or externally restored history can contain the same ID more than once.
    /// Keep every entry and give only the later copies a new identity.
    static func restoringUniqueIDs(_ entries: [Self]) -> [Self] {
        var seen: Set<UUID> = []
        return entries.map { original in
            var entry = original
            while !seen.insert(entry.id).inserted { entry.id = UUID() }
            return entry
        }
    }

    var isPinned: Bool {
        pinnedAt != nil
    }

    var fileNames: [String] {
        filePaths.map { ($0 as NSString).lastPathComponent }
    }

    var imageDimensionsLabel: String {
        guard let imageWidth, let imageHeight else { return "" }
        return "\(imageWidth)×\(imageHeight)"
    }

    var preview: String {
        switch kind {
        case .text: return excerpt(singleLine: true)
        case .image:
            return imageDimensionsLabel
        case .files:
            return fileNames.joined(separator: ", ")
        }
    }

    /// `preview` with its line breaks kept, for a card tall enough to show
    /// the shape of a snippet or a list. Tabs still become spaces.
    var cardPreview: String {
        kind == .text ? excerpt(singleLine: false) : preview
    }

    private func excerpt(singleLine: Bool) -> String {
        let slice = text.prefix(ClipboardHistoryEditing.previewCharacters)
        var value = String(slice)
        if singleLine { value = value.replacingOccurrences(of: "\n", with: " ") }
        value = value.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { value = String(slice) }
        if slice.endIndex < text.endIndex { value.append("…") }
        return value
    }

    /// The color a text entry spells out, if that is all it holds.
    var color: ColorValue? {
        kind == .text ? ColorValue(text: text) : nil
    }

    /// The web address a text entry holds, if it holds nothing else, so a
    /// card can show it as a link. Only http and https with a host qualify.
    var linkURL: URL? {
        guard kind == .text, text.utf8.count <= 16_384 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    /// `preview` collapsed further to a menu bar sized excerpt, for the
    /// optional "show latest copy" status item. `preview` itself renders an
    /// image as bare dimensions (nothing else displays it raw — every other
    /// image row builds its own labeled string instead), so this adds the
    /// same localized "Image" label those rows show next to the dimensions.
    func menuBarText(maxCharacters: Int) -> String {
        let base: String
        if kind == .image {
            let imageLabel = FeatureStrings.clipboard(L10n.shared.language).imageEntryLabel
            base = "\(imageLabel) · \(imageDimensionsLabel)"
        } else {
            // The preview folds line feeds and tabs; a single-line menu bar
            // title also cannot carry a carriage return or a Unicode line break.
            base = preview.components(separatedBy: .newlines).joined(separator: " ")
        }
        guard base.count > maxCharacters else { return base }
        return String(base.prefix(maxCharacters)) + "…"
    }

    /// Same clipboard content, regardless of when it was copied: re-copying
    /// refreshes the existing entry instead of duplicating it.
    func matchesContent(of other: ClipboardHistoryEntry) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .text: return text == other.text
        case .image: return imageHash != nil && imageHash == other.imageHash
        case .files: return filePaths == other.filePaths
        }
    }

    /// How much of an entry the search index folds. A saved document can run
    /// to `ClipboardHistoryEditing.maxCharacters`, and folding all of it for
    /// every rebuild of the history's search cache cost tens of megabytes and
    /// hundreds of milliseconds for a handful of long entries. The index
    /// covers the opening of each entry; the deferred pass in
    /// `ClipboardHistoryService` covers the rest of the text.
    static let indexCharacters = 4_096

    /// `text` cut to `limit` grapheme clusters, without splitting a Character,
    /// plus whether anything was cut.
    static func indexedText(_ text: String, limit: Int = indexCharacters) -> (text: String, isTruncated: Bool) {
        // Native strings count UTF-8 bytes without walking the text, and a
        // grapheme cluster is never fewer than one byte, so a text within the
        // byte limit is within the character limit too.
        guard text.utf8.count > limit else { return (text, false) }
        let end = text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
        return end == text.endIndex ? (text, false) : (String(text[..<end]), true)
    }

    /// Includes the localized image label and dimensions for image entries,
    /// and the note when there is one.
    func searchableText(imageLabel: String) -> String {
        let base = contentSearchText(imageLabel: imageLabel)
        return note.map { "\($0) \(base)" } ?? base
    }

    /// The searchable text without the note, for places that show it as a title.
    func contentSearchText(imageLabel: String) -> String {
        switch kind {
        case .text: return text
        case .image: return "\(imageLabel) png \(imageDimensionsLabel)"
        case .files:
            let names = fileNames.joined(separator: " ")
            let hasImage = filePaths.contains { ClipboardHistoryImageSupport.isImageFileName($0) }
            return hasImage ? "\(imageLabel) \(names)" : names
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, copiedAt, pinnedAt, kind, filePaths, imageFile, imageHash, imageWidth, imageHeight
        case sourceBundleID, note
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // Use the same character count and initial state as a newly copied item.
        // Only text was required in the original history format.
        try self.init(
            id: fields.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
            text: fields.decode(String.self, forKey: .text),
            copiedAt: fields.decodeIfPresent(Date.self, forKey: .copiedAt) ?? Date(),
            pinnedAt: fields.decodeIfPresent(Date.self, forKey: .pinnedAt),
            kind: fields.decodeIfPresent(ClipboardHistoryEntryKind.self, forKey: .kind) ?? .text,
            filePaths: fields.decodeIfPresent([String].self, forKey: .filePaths) ?? [],
            imageFile: fields.decodeIfPresent(String.self, forKey: .imageFile),
            imageHash: fields.decodeIfPresent(String.self, forKey: .imageHash),
            imageWidth: fields.decodeIfPresent(Int.self, forKey: .imageWidth),
            imageHeight: fields.decodeIfPresent(Int.self, forKey: .imageHeight))
        sourceBundleID = try fields.decodeIfPresent(String.self, forKey: .sourceBundleID)
        note = try fields.decodeIfPresent(String.self, forKey: .note)
    }
}

enum ClipboardHistoryEditing {
    /// A copied document should stay available, while a pathological
    /// pasteboard payload still has a firm in-memory and on-disk bound.
    static let maxCharacters = 1_000_000
    static let maxStoredTextUTF8Bytes = 64 * 1_024 * 1_024
    static let maxEncodedHistoryBytes = 96 * 1_024 * 1_024
    /// Rows only need enough text to fill their three visible lines. Keeping
    /// this bounded prevents a very large saved document from being copied
    /// again merely to draw its list preview.
    static let previewCharacters = 2_000
    /// A hover tooltip is a transient popup, not a list row: previewCharacters
    /// would let a whole page of prose through and read as a wall of text.
    static let tooltipCharacters = 200
    static let maxNoteCharacters = 60

    /// One trimmed line capped at `maxNoteCharacters`; nil when nothing is left.
    static func normalizedNote(_ raw: String) -> String? {
        let line = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let capped = String(line.prefix(maxNoteCharacters)).trimmingCharacters(in: .whitespaces)
        return capped.isEmpty ? nil : capped
    }

    struct EncodedHistory {
        let entries: [ClipboardHistoryEntry]
        let data: Data
    }

    static func storableText(_ text: String) -> String? {
        guard text.count <= maxCharacters,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    static func canSave(original: String, draft: String) -> Bool {
        guard let text = storableText(draft) else { return false }
        return text != original
    }

    /// `retentionDays` drops recent entries copied longer ago than that, even
    /// under `recentLimit`; 0 keeps them. Pinned entries never expire, and
    /// `ageExemptIDs` (an entry open in the editor) wait until they are let go.
    /// An unpinned entry lands at the top of the recent list, so it counts as
    /// just used: keeping its original copy date would let the retention
    /// window drop it on the spot and silently undo the unpin.
    static func unpinned(_ entry: ClipboardHistoryEntry, now: Date = Date()) -> ClipboardHistoryEntry {
        var entry = entry
        entry.pinnedAt = nil
        entry.copiedAt = now
        return entry
    }

    static func retainedEntries(_ entries: [ClipboardHistoryEntry],
                                recentLimit: Int,
                                retentionDays: Int = 0,
                                ageExemptIDs: Set<UUID> = [],
                                now: Date = Date(),
                                textByteLimit: Int = maxStoredTextUTF8Bytes) -> [ClipboardHistoryEntry] {
        let cutoff = retentionDays > 0 ? now.addingTimeInterval(-86_400 * Double(retentionDays)) : nil
        var kept: [ClipboardHistoryEntry] = []
        var available = max(0, textByteLimit)

        func keepIfItFits(_ entry: ClipboardHistoryEntry) {
            let cost = entry.kind == .text ? entry.text.utf8.count : 0
            guard cost <= available else { return }
            available -= cost
            kept.append(entry)
        }

        // Walk the original list twice so neither group needs a temporary
        // array. Rejected entries consume neither a recent slot nor bytes.
        for entry in entries where entry.isPinned {
            keepIfItFits(entry)
        }
        let pinCount = kept.count
        for entry in entries where !entry.isPinned {
            if recentLimit > 0 && kept.count - pinCount == recentLimit { break }
            if let cutoff, !ageExemptIDs.contains(entry.id) {
                guard entry.copiedAt >= cutoff else { continue }
            }
            keepIfItFits(entry)
        }
        return kept
    }

    static func preservesPinnedEntries(from original: [ClipboardHistoryEntry],
                                       in retained: [ClipboardHistoryEntry]) -> Bool {
        let retainedIDs = Set(retained.map(\.id))
        return original.lazy.filter(\.isPinned).allSatisfy { retainedIDs.contains($0.id) }
    }

    static func canLoadEncodedHistory(byteCount: Int?) -> Bool {
        guard let byteCount else { return false }
        return byteCount >= 0 && byteCount <= maxEncodedHistoryBytes
    }

    /// Whether the pinned entries alone still fit the saved file. The encoder
    /// below keeps pinned entries first and drops whatever no longer fits, so
    /// a pin or an edit that fails this check would lose a pinned entry.
    static func pinnedEntriesFit(_ entries: [ClipboardHistoryEntry],
                                 byteLimit: Int = maxEncodedHistoryBytes) -> Bool {
        entriesFit(entries.lazy.filter(\.isPinned), byteLimit: byteLimit)
    }

    /// Earlier oversized entries are skipped, just as they are when saving.
    static func recentEntryFits(_ id: UUID, in entries: [ClipboardHistoryEntry],
                                byteLimit: Int = maxEncodedHistoryBytes) -> Bool {
        let ordered = entries.filter(\.isPinned) + entries.filter { !$0.isPinned }
        guard let index = ordered.firstIndex(where: { $0.id == id }) else { return false }
        return entriesFit(ordered[...index], byteLimit: byteLimit, requiringOnly: id)
    }

    // Preflight and persistence must make the same decision for each row.
    // Nil means skip this row. An encoder error invalidates the whole attempt.
    private struct HistoryEncoder {
        private let encoder = JSONEncoder()
        private var remaining: Int
        private var separatorBytes = 0

        init(byteLimit: Int) {
            remaining = byteLimit - 2 // Reserve both array brackets.
        }

        mutating func admit(_ entry: ClipboardHistoryEntry) throws -> Data? {
            let bytes = try encoder.encode(entry)
            guard bytes.count <= remaining - separatorBytes else { return nil }
            remaining -= bytes.count + separatorBytes
            separatorBytes = 1
            return bytes
        }
    }

    private static func entriesFit(_ entries: some Collection<ClipboardHistoryEntry>,
                                   byteLimit: Int, requiringOnly id: UUID? = nil) -> Bool {
        guard byteLimit >= 2 else { return false }
        // Allow six bytes per input byte for JSON escapes and ample room for
        // fixed fields. Only histories near the limit need exact encoding.
        var allowance = (byteLimit - 2) / 6
        for entry in entries {
            allowance -= 512 + entry.text.utf8.count
            allowance -= entry.imageFile?.utf8.count ?? 0
            allowance -= entry.imageHash?.utf8.count ?? 0
            allowance -= entry.sourceBundleID?.utf8.count ?? 0
            allowance -= entry.note?.utf8.count ?? 0
            for path in entry.filePaths { allowance -= path.utf8.count + 3 }
            if allowance < 0 { break }
        }
        if allowance >= 0 { return true }

        var encoder = HistoryEncoder(byteLimit: byteLimit)
        do {
            for entry in entries {
                let fits = try encoder.admit(entry) != nil
                if !fits && (id == nil || entry.id == id) { return false }
            }
            return true
        } catch {
            return false
        }
    }

    /// Encodes a readable snapshot without ever writing a file the next
    /// launch would reject. JSON escaping can make stored data much larger
    /// than the raw UTF-8 text budget, so the encoded bound must be enforced
    /// on the actual bytes rather than estimated from the strings.
    static func encodedHistory(_ entries: [ClipboardHistoryEntry],
                               byteLimit: Int = maxEncodedHistoryBytes) -> EncodedHistory? {
        guard byteLimit >= 2 else { return nil }
        var encoder = HistoryEncoder(byteLimit: byteLimit)
        var retained: [ClipboardHistoryEntry] = []
        var data = Data([0x5B])
        do {
            // Append each accepted row immediately instead of retaining all
            // its encoded bytes alongside the finished snapshot.
            for pinned in [true, false] {
                for entry in entries where entry.isPinned == pinned {
                    guard let bytes = try encoder.admit(entry) else { continue }
                    if !retained.isEmpty { data.append(0x2C) }
                    data.append(bytes)
                    retained.append(entry)
                }
            }
        } catch {
            return nil
        }
        data.append(0x5D)
        return EncodedHistory(entries: retained, data: data)
    }
}

/// Lays copied JSON out for reading in the preview. Only the whitespace
/// between tokens changes: re-encoding through JSONSerialization would also
/// reorder keys and respell numbers, and the preview has to show what the
/// paste will give.
enum ClipboardJSONFormat {
    static let maxBytes = 256 * 1_024
    /// Deep nesting indents every line again, so a small input can lay out
    /// to many times its size; past this the preview keeps the copied text.
    static let maxOutputBytes = 4 * maxBytes

    static func pretty(_ text: String) -> String? {
        guard text.utf8.count <= maxBytes,
              let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
              (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil
        else { return nil }
        // Validation above lets us copy the exact spelling of strings and
        // numbers. Delay indentation until we know whether a container is empty.
        enum State { case value, quoted, escape, opened, comma }
        var state = State.value
        var result = String.UnicodeScalarView()
        var indent = 0
        var budget = maxOutputBytes - text.utf8.count
        func line(prepaid: Bool = false) {
            result.append("\n")
            result.append(contentsOf: String(repeating: " ", count: indent).unicodeScalars)
            if !prepaid { budget -= indent + 1 }
        }
        for token in text.unicodeScalars {
            guard budget >= 0 else { return nil }
            switch state {
            case .quoted, .escape:
                result.append(token)
                if state == .escape { state = .quoted }
                else if token == "\\" { state = .escape }
                else if token == "\"" { state = .value }
                continue
            default: break
            }
            switch token {
            case " ", "\t", "\n", "\r": continue
            case "]", "}":
                if state != .opened {
                    indent -= 2
                    line()
                }
                result.append(token)
                state = .value
                continue
            default: break
            }
            if state == .opened {
                indent += 2
                line()
                guard budget >= 0 else { return nil }
            } else if state == .comma {
                // Already charged on the comma, even for an accepted trailing comma.
                line(prepaid: true)
            }
            result.append(token)
            switch token {
            case "\"": state = .quoted
            case "[", "{": state = .opened
            case ",":
                budget -= indent + 1
                state = .comma
            case ":":
                result.append(" ")
                budget -= 1
                state = .value
            default: state = .value
            }
        }
        return String(result)
    }
}

/// How large a picture from the history or a screen capture is read for
/// text recognition. Screen OCR hands Vision its whole capture, so a 5K or
/// 6K screenshot keeps every pixel and its small text; only a larger
/// picture, like a long scrolling capture, is scaled down to this area to
/// bound its bitmap.
enum ClipboardImageRecognition {
    static let maxPixels = 24_000_000

    /// The longest side to decode a `width` by `height` picture at.
    static func decodeMaxPixelSize(width: Int, height: Int) -> Int {
        let longest = max(width, height, 1)
        let pixels = Double(max(width, 1)) * Double(max(height, 1))
        guard pixels > Double(maxPixels) else { return longest }
        return max(1, Int(Double(longest) * (Double(maxPixels) / pixels).squareRoot()))
    }

    /// The same bound for a picture already in memory, like a capture in a
    /// screenshot preview: the size to scale it to, or nil to read it whole.
    static func scaledSize(width: Int, height: Int) -> (width: Int, height: Int)? {
        let longest = max(width, height, 1)
        let side = decodeMaxPixelSize(width: width, height: height)
        guard side < longest else { return nil }
        let shorter = max(1, Int(Double(min(width, height)) * Double(side) / Double(longest)))
        return width >= height ? (width: side, height: shorter) : (width: shorter, height: side)
    }
}

struct ClipboardHistorySearchFolded: Equatable {
    /// Shares the source string with the entry so an unchanged entry can reuse its fold without copying a prefix.
    let source: String
    let normalizedText: String
    /// The words of `normalizedText`, or nil when the index is only the
    /// opening of a longer text. A truncated word set would rank a match that
    /// happens to fall on a word boundary deep inside a document as a whole
    /// word hit over the same match in a short entry.
    let words: Set<String>?
    /// Whether the index covers the whole entry.
    let isComplete: Bool

    init(source: String, limit: Int = ClipboardHistoryEntry.indexCharacters) {
        self.source = source
        let indexed = ClipboardHistoryEntry.indexedText(source, limit: limit)
        isComplete = !indexed.isTruncated
        let folded = ClipboardHistorySearch.normalized(indexed.text)
        self.normalizedText = folded
        self.words = isComplete ? ClipboardHistorySearch.words(in: folded) : nil
    }
}

struct ClipboardHistorySearchCandidate: Equatable {
    var index: Int
    var isPinned: Bool
    /// True when the entry runs past `ClipboardHistoryEntry.indexCharacters`,
    /// so `normalizedText` covers only its opening and a match further in
    /// needs the service's deferred full-text pass.
    let isIndexTruncated: Bool
    private(set) var normalizedText: String
    private(set) var words: Set<String>?

    init(index: Int,
         isPinned: Bool,
         normalizedText: String,
         words: Set<String>?,
         isIndexTruncated: Bool) {
        self.index = index
        self.isPinned = isPinned
        self.normalizedText = normalizedText
        self.words = words
        self.isIndexTruncated = isIndexTruncated
    }

    /// A candidate folded from scratch in one call, for tests and one-off
    /// comparisons against the cached index.
    init(index: Int,
         text: String,
         isPinned: Bool,
         limit: Int = ClipboardHistoryEntry.indexCharacters) {
        let folded = ClipboardHistorySearchFolded(source: text, limit: limit)
        self.init(index: index,
                  isPinned: isPinned,
                  normalizedText: folded.normalizedText,
                  words: folded.words,
                  isIndexTruncated: !folded.isComplete)
    }
}

struct ClipboardHistorySearchCache {
    // Row positions and pin flags expire together. Folds can outlive those
    // rows, but only while the full searchable source for the ID still agrees.
    private struct Rows {
        let stamp: Int
        let candidates: [ClipboardHistorySearchCandidate]
    }

    private var rows: Rows?
    private var imageLabel: String?
    private var folds: [UUID: ClipboardHistorySearchFolded] = [:]
    private(set) var foldCount = 0

    var cachedEntryCount: Int { folds.count }
    var candidateCount: Int { rows?.candidates.count ?? 0 }

    mutating func candidates(for entries: [ClipboardHistoryEntry],
                             stamp: Int,
                             imageLabel: String) -> [ClipboardHistorySearchCandidate] {
        if let rows, rows.stamp == stamp, self.imageLabel == imageLabel {
            return rows.candidates
        }

        let candidates = refresh(entries, label: imageLabel, buildRows: true)
        self.imageLabel = imageLabel
        rows = Rows(stamp: stamp, candidates: candidates)
        return candidates
    }

    mutating func prune(keeping entries: [ClipboardHistoryEntry], imageLabel: String? = nil) {
        guard !entries.isEmpty else { return clear() }
        guard !folds.isEmpty, let label = imageLabel ?? self.imageLabel else { return }
        rows = nil
        _ = refresh(entries, label: label, buildRows: false)
    }

    // Both paths drop removed IDs and compare the same source. Pruning
    // never folds new text or builds candidates ahead of the next search.
    private mutating func refresh(_ entries: [ClipboardHistoryEntry], label: String,
                                  buildRows: Bool) -> [ClipboardHistorySearchCandidate] {
        var retained: [UUID: ClipboardHistorySearchFolded] = [:]
        retained.reserveCapacity(buildRows ? entries.count : min(entries.count, folds.count))
        var candidates: [ClipboardHistorySearchCandidate] = []
        if buildRows { candidates.reserveCapacity(entries.count) }

        for (index, entry) in entries.enumerated() {
            let cached = folds[entry.id]
            guard buildRows || cached != nil else { continue }
            let source = entry.searchableText(imageLabel: label)
            let fold: ClipboardHistorySearchFolded
            if let cached, cached.source == source {
                fold = cached
            } else {
                guard buildRows else { continue }
                fold = ClipboardHistorySearchFolded(source: source)
                foldCount += 1
            }
            retained[entry.id] = fold
            if buildRows {
                candidates.append(ClipboardHistorySearchCandidate(
                    index: index, isPinned: entry.isPinned, normalizedText: fold.normalizedText,
                    words: fold.words, isIndexTruncated: !fold.isComplete
                ))
            }
        }
        folds = retained
        return candidates
    }

    func isCached(id: UUID) -> Bool {
        folds[id] != nil
    }

    mutating func clear() {
        rows = nil
        imageLabel = nil
        folds.removeAll()
    }
}

enum ClipboardHistorySearchSurface: Hashable { case quick, view(UUID), commandBar }
typealias ClipboardHistorySearchResults = (query: String, stamp: Int, imageLabel: String, result: [ClipboardHistoryEntry])

enum ClipboardHistorySearch {
    private struct Query {
        let phrase: String
        // Each distinct term needs one substring and word lookup. Repetitions
        // still contribute to the score, and the phrase keeps its spacing.
        let frequencies: [String: Int]

        init(_ raw: String) {
            phrase = normalized(raw)
            frequencies = searchTokens(for: phrase).reduce(into: [:]) { counts, token in
                counts[token, default: 0] += 1
            }
        }

        func accepts(_ text: String) -> Bool {
            frequencies.keys.allSatisfy { text.contains($0) }
        }

        func relevance(in text: String, words: Set<String>?) -> Int {
            var points = 0
            if text.contains(phrase) { points += 700 }
            if text.hasPrefix(phrase) { points += 900 }
            if words != nil && text == phrase { points += 1_200 }

            // Without a complete index, only substring evidence is reliable.
            for (term, count) in frequencies {
                if words?.contains(term) == true {
                    points += count * 140
                } else if words?.contains(where: { $0.hasPrefix(term) }) == true {
                    points += count * 80
                } else {
                    points += count * 40
                }
            }
            return points
        }
    }

    static func rankedIndexes(candidates: [ClipboardHistorySearchCandidate],
                              matching query: String,
                              completeText: ((Int) -> String)? = nil,
                              isCancelled: () -> Bool = { false }) -> [Int] {
        let request = Query(query)
        guard !request.frequencies.isEmpty else { return candidates.map(\.index) }

        var hits: [(index: Int, points: Int)] = []
        for row in candidates {
            guard !isCancelled() else { return [] }
            // Keep the deferred fold local to this row. Only matching rows
            // need a full word set, which can be much larger than the index.
            let fullText = row.isIndexTruncated ? completeText?(row.index) : nil
            let text = fullText.map(normalized) ?? row.normalizedText
            guard request.accepts(text) else { continue }
            guard !isCancelled() else { return [] }
            let vocabulary = fullText == nil ? row.words : words(in: text)
            let points = request.relevance(in: text, words: vocabulary) + (row.isPinned ? 30 : 0)
            hits.append((row.index, points))
        }
        hits.sort { lhs, rhs in
            if lhs.points != rhs.points { return lhs.points > rhs.points }
            return lhs.index < rhs.index
        }
        return hits.map(\.index)
    }

    static func matches(_ text: String, query: String) -> Bool {
        let request = Query(query)
        return request.frequencies.isEmpty || request.accepts(normalized(text))
    }

    /// Non-empty search tokens from a raw query, split by whitespace.
    static func searchTokens(for query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Finds all matching character ranges in `text` for the given tokens,
    /// matching case-insensitively, diacritic-insensitively, and width-insensitively.
    static func highlightRanges(in text: String, tokens: [String]) -> [Range<String.Index>] {
        guard !text.isEmpty else { return [] }
        let folding: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        // Each token gets its own cursor in the original string. Different
        // tokens may overlap and repeated tokens keep their original order.
        return tokens.reduce(into: []) { matches, token in
            guard !token.isEmpty else { return }
            var cursor = text.startIndex
            while cursor < text.endIndex {
                let remainder = cursor..<text.endIndex
                guard let hit = text.range(of: token, options: folding, range: remainder) else { return }
                matches.append(hit)
                guard hit.upperBound > cursor else { return }
                cursor = hit.upperBound
            }
        }
    }

    static func words(in normalizedText: String) -> Set<String> {
        Set(searchTokens(for: normalizedText))
    }

    static func normalized(_ value: String) -> String {
        value
            // No locale: Turkish folds a dotted I to a dotless one, and a
            // search that inherited the Mac's locale would stop finding
            // "ISTANBUL" for someone who typed "istanbul".
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: nil)
            .lowercased()
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Marks what a clipboard search matched in a row's text. Only the matches
/// change: the rest keeps the font and color modifiers of the `Text` it goes
/// into, so a row looks the same with and without a search.
enum SearchHighlightText {
    /// More than any history row shows within its line limit, even in a wide
    /// history window. A long preview is searched and styled only this far,
    /// so typing in a large history of long texts stays cheap.
    static let visibleCharacters = 500

    /// The part of `string` a highlighted row draws, with an ellipsis when
    /// it is cut.
    static func excerpt(_ string: String) -> String {
        guard let end = string.index(string.startIndex, offsetBy: visibleCharacters, limitedBy: string.endIndex),
              end < string.endIndex else { return string }
        return String(string[..<end]) + "…"
    }

    /// A nil `highlightColor` keeps the text's own color, so the matches
    /// stand out by weight alone.
    static func highlighted(_ string: String,
                            tokens: [String],
                            fontSize: CGFloat,
                            highlightColor: Color? = .accentColor,
                            highlightWeight: Font.Weight = .semibold) -> AttributedString {
        let visible = excerpt(string)
        var attributed = AttributedString(visible)
        for range in ClipboardHistorySearch.highlightRanges(in: visible, tokens: tokens) {
            guard let attributedRange = Range(range, in: attributed) else { continue }
            if let highlightColor { attributed[attributedRange].foregroundColor = highlightColor }
            attributed[attributedRange].font = .system(size: fontSize, weight: highlightWeight)
        }
        return attributed
    }

    /// A row's text: the plain string while nothing is searched.
    static func text(_ string: String,
                     tokens: [String],
                     fontSize: CGFloat,
                     highlightColor: Color? = .accentColor) -> Text {
        guard !tokens.isEmpty else { return Text(string) }
        return Text(highlighted(string, tokens: tokens, fontSize: fontSize, highlightColor: highlightColor))
    }
}

enum ClipboardHistorySelection {
    static func previewEntry(preferredID: UUID?,
                             visibleEntries: [ClipboardHistoryEntry],
                             selectedEntry: ClipboardHistoryEntry?) -> ClipboardHistoryEntry? {
        if let preferredID,
           let entry = visibleEntries.first(where: { $0.id == preferredID }) {
            return entry
        }
        return selectedEntry
    }
}

enum ClipboardHistoryPreview {
    static func handlesSpace(selectionIsVisible: Bool, hasModifiers: Bool) -> Bool {
        selectionIsVisible && !hasModifiers
    }
}

enum ClipboardHistoryNavigation {
    /// How far a key moves the highlight, or nil when it is not a move.
    /// Down and Control-N go forward and up and Control-P back in both
    /// layouts. The cards run left to right, so a plain side arrow walks
    /// them too; with a modifier, or in the list, it stays with the search
    /// field's caret.
    static func step(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, key: String?,
                     layout: ClipboardHistoryLayout) -> Int? {
        let sideArrowsMove = modifiers.isEmpty && layout.sideArrowsMoveSelection
        if keyCode == UInt16(kVK_DownArrow) || (modifiers == [.control] && key == "n")
            || (sideArrowsMove && keyCode == UInt16(kVK_RightArrow)) {
            return 1
        }
        if keyCode == UInt16(kVK_UpArrow) || (modifiers == [.control] && key == "p")
            || (sideArrowsMove && keyCode == UInt16(kVK_LeftArrow)) {
            return -1
        }
        return nil
    }
}

enum ClipboardHistoryEscape {
    enum Action: Equatable {
        case clearBatchSelection
        case hideWindow
    }

    /// Esc backs out one layer at a time - selection, then the window.
    /// Preview is a persistent view setting, not a layer: only clicking its
    /// own toggle turns it off (or Space, but only once arrow-key navigation
    /// has made a row's selection visible - see `ClipboardHistoryPreview
    /// .handlesSpace`; while the search field has focus, Space just types),
    /// so a keystroke meant to close the panel can never silently re-hide
    /// it first.
    static func action(batchCount: Int) -> Action {
        batchCount > 0 ? .clearBatchSelection : .hideWindow
    }
}

enum ClipboardHistoryFocus {
    /// Which side owns an ordinary key press while a text view holds focus in
    /// the quick panel. A composing input method always wins: Return confirms
    /// the candidate, the arrows walk it and Esc drops it, so claiming those
    /// keys leaves the search field unusable in Chinese, Japanese and Korean.
    /// Outside composition the multiline editor keeps its editing keys, while
    /// the search field (a field editor) and the read-only preview leave the
    /// list's shortcuts intact.
    static func textViewOwnsKeys(isComposing: Bool, isFieldEditor: Bool, isEditable: Bool) -> Bool {
        isComposing || (isEditable && !isFieldEditor)
    }
}

enum ClipboardHistoryBatch {
    static func combinedText(_ texts: [String]) -> String {
        texts.joined(separator: "\n")
    }

    static func orderedSelectedIndexes<ID: Hashable>(allIDs: [ID], selectedIDs: Set<ID>) -> [Int] {
        allIDs.indices.filter { selectedIDs.contains(allIDs[$0]) }
    }

    /// The ids a shift-click covers, Finder style: from the anchor row (the
    /// last one the user touched) to the clicked one, inclusive, in either
    /// direction.
    static func rangeSelectionIDs<ID>(allIDs: [ID], anchor: Int, target: Int) -> [ID] {
        guard !allIDs.isEmpty else { return [] }
        let low = min(max(min(anchor, target), 0), allIDs.count - 1)
        let high = min(max(max(anchor, target), 0), allIDs.count - 1)
        return Array(allIDs[low...high])
    }

    /// How a multi-item selection travels on the pasteboard. A selection made
    /// only of file items pastes as the files themselves, so Finder receives
    /// real files. A selection with any image in it pastes as rich text with
    /// the images embedded (Notes, Mail and TextEdit take both together),
    /// with the text parts doubling as the plain-text fallback. Anything else
    /// combines as text, file items contributing their paths.
    enum PasteMode: Equatable {
        case files([String])
        case text(String)
        case rich([RichPart])
    }

    enum RichPart: Equatable {
        case text(String)
        /// The image store file name for an `.image` entry.
        case image(String)
    }

    static func pasteMode(for entries: [ClipboardHistoryEntry]) -> PasteMode? {
        guard let first = entries.first else { return nil }
        if first.kind == .files && entries.dropFirst().allSatisfy({ $0.kind == .files }) {
            return .files(entries.flatMap(\.filePaths))
        }
        var rich = false
        var parts: [RichPart] = []
        for row in entries {
            switch row.kind {
            case .files: parts.append(.text(combinedText(row.filePaths)))
            case .text: parts.append(.text(row.text))
            case .image:
                rich = true
                if let file = row.imageFile { parts.append(.image(file)) }
            }
        }
        guard !parts.isEmpty else { return nil }
        return rich ? .rich(parts) : .text(richPlainText(parts))
    }

    /// Whether a window-level ⌘C/⌘A belongs to the entry list instead of the
    /// search field. Only an explicit multi-selection claims the shortcut:
    /// arrow-key highlight alone must not steal copy or select-all from text
    /// editing in the field (⇧Enter still copies the highlighted row).
    /// ⌘A additionally falls to the list while the query is empty, where the
    /// field has nothing to select.
    static func listOwnsCopyShortcut(batchCount: Int) -> Bool {
        batchCount > 0
    }

    static func listOwnsSelectAllShortcut(batchCount: Int, queryIsEmpty: Bool) -> Bool {
        batchCount > 0 || queryIsEmpty
    }

    static func listOwnsDeleteShortcut(batchCount: Int) -> Bool {
        batchCount > 0
    }

    /// The plain-text side of a rich batch, for targets that only take text.
    static func richPlainText(_ parts: [RichPart]) -> String {
        combinedText(parts.compactMap { part in
            if case let .text(text) = part { return text }
            return nil
        })
    }
}

enum ClipboardHistoryCapturePolicy {
    static func isCopiedScreenshot(_ paths: [String], in directory: URL?) -> Bool {
        guard paths.count == 1,
              let directory else { return false }
        return ScreenshotSupport.isCopiedScreenshot(URL(fileURLWithPath: paths[0]), in: directory)
    }
}

enum ClipboardHistoryPasteboardText {
    /// RTFD and HTML can describe a copied image too. Look for cells on a
    /// single item before preferring its text over the bitmap. Refs #3818.
    static func cellText(from pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> String? {
        let table = types.first { $0 == .tabularText || $0.rawValue == "public.tab-separated-values-text" }
        if table == nil {
            guard types.contains(.html), types.contains(.string),
                  types.contains(.png) || types.contains(.tiff) else { return nil }
        }
        guard let rows = pasteboard.pasteboardItems, rows.count == 1, let row = rows.first else { return nil }
        if table == nil, row.string(forType: .html).map(containsHTMLCells) != true { return nil }
        let priorities: [NSPasteboard.PasteboardType] = table.map { [$0, .string] } ?? [.string]
        for format in priorities {
            if let value = row.string(forType: format),
               value.rangeOfCharacter(from: .whitespacesAndNewlines.inverted) != nil { return value }
        }
        return nil
    }

    static func containsHTMLCells(_ html: String) -> Bool {
        // Inspect the markup without rendering HTML or loading its resources.
        // An image can itself be wrapped in a layout table.
        let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
        var start = html.startIndex
        for pattern in [#"<table(?=[\s>])"#, #"<tr(?=[\s>])"#, #"<t[dh](?=[\s>])"#] {
            guard let tag = html.range(of: pattern, options: options, range: start..<html.endIndex) else { return false }
            start = tag.upperBound
        }
        return html.range(of: #"<(?:img|picture|svg)(?=[\s/>])"#, options: options) == nil
    }

    static func preferredText(webURLString: String?, plainText: String?) -> String? {
        let plain = trimmed(plainText)
        if let plain,
           let normalizedPlain = normalizedWebURL(plain) {
            return normalizedPlain
        }

        guard let webURL = normalizedWebURL(webURLString) else { return plain }
        guard let plain else { return webURL }
        return shouldPreferWebURL(webURL, over: plain) ? webURL : plain
    }

    private static func shouldPreferWebURL(_ webURL: String, over plain: String) -> Bool {
        guard !plain.contains(where: \.isWhitespace) else { return false }
        if plain.hasPrefix("//") { return true }
        let stripped = stripWebScheme(webURL)
        return plain == stripped.withSlashes || plain == stripped.withoutSlashes
    }

    private static func normalizedWebURL(_ raw: String?) -> String? {
        guard let text = trimmed(raw),
              // A copy of several links keeps them apart with a line break, a
              // spreadsheet cell tab, or a space before the next word, and
              // `url` escapes all three the same way, taking the whole copy as
              // one link; `trimmed` has already dropped the outer ones.
              !text.contains(where: \.isWhitespace),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url.absoluteString
    }

    private static func stripWebScheme(_ value: String) -> (withSlashes: String, withoutSlashes: String) {
        let lower = value.lowercased()
        let withSlashes: String
        if lower.hasPrefix("http://") {
            withSlashes = "//" + String(value.dropFirst("http://".count))
        } else if lower.hasPrefix("https://") {
            withSlashes = "//" + String(value.dropFirst("https://".count))
        } else {
            withSlashes = value
        }
        return (withSlashes, String(withSlashes.drop { $0 == "/" }))
    }

    private static func trimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

extension NSPasteboard.PasteboardType {
    /// The nspasteboard.org mark naming the app that wrote the pasteboard,
    /// read beside the concealed mark below.
    static let source = NSPasteboard.PasteboardType("org.nspasteboard.source")
    /// Added by the system to a copy that arrived from another device over
    /// Universal Clipboard, which no app on this Mac made.
    static let remoteClipboard = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")
}

extension NSPasteboard {
    /// Signs a write YQUtilities makes for itself (copied OCR text, a Command
    /// Bar answer, a color), so the clipboard history does not credit it to
    /// whichever app happens to be in front. Called once the pasteboard is
    /// cleared, before or after the content: either way the mark joins the
    /// single item instead of adding one.
    func declareYQUtilitiesSource() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        setString(bundleID, forType: .source)
    }
}

enum ClipboardHistorySensitiveText {
    /// The mark an app puts on the pasteboard to say the content is a secret
    /// and must not be recorded anywhere. It is a shared convention rather
    /// than a system feature, and the apps that keep passwords write it when
    /// they hand one over, so honoring it is the only way to leave a password
    /// out that does not depend on guessing what the text looks like.
    static let concealedPasteboardType = "org.nspasteboard.ConcealedType"

    /// Whether the pasteboard is carrying that mark. `NSPasteboard.types`
    /// already gathers the types of every item on it, so one read covers a
    /// mark written on its own item as well as one written next to the text.
    static func isConcealed(_ types: [String]) -> Bool {
        types.contains(concealedPasteboardType)
    }

    /// The marks an app puts on content it is about to take back, or that it
    /// made up rather than the person copying it: a dictation app pasting
    /// what it heard, for one. Neither is a copy worth keeping.
    static let transientPasteboardTypes: Set<String> = [
        "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
    ]

    static func isTransient(_ types: [String]) -> Bool {
        types.contains(where: transientPasteboardTypes.contains)
    }

    // A mention of "token" in a command, error or source code is not a
    // credential. Require a named field with a nonempty value, including
    // environment variables, quoted JSON keys, Authorization headers and
    // explicit command-line options such as --password VALUE.
    // Horizontal whitespace keeps an empty assignment from consuming the
    // next line of terminal output. Compile once for repeated clipboard reads.
    private static let credentialName = #"(?:password|passwd|secret|token|api[_-]?key|private[_-]?key|authorization)"#
    // Key names often go on past the credential word, as in SECRET_KEY,
    // aws_secret_access_key, secretKey, SECRET_KEY_BASE, password_confirmation
    // or PASSWORD_2. Only these endings count, so max_tokens or token_count
    // stay ordinary text.
    private static let credentialEnding = #"(?:[_-]?(?:access[_-]?)?key(?:[_-]?base)?|[_-]?confirmation|[_-]?\d{1,3})?"#
    private static let credentialAssignment = try? NSRegularExpression(
        pattern: #"(?<![\w-])(?:[\w-]*\#(credentialName)\#(credentialEnding)["']?[ \t]*[:=][ \t]*|--[\w-]*\#(credentialName)\#(credentialEnding)[ \t]+)["']?[^\s"'`,;{}\[\]]"#,
        options: [.caseInsensitive]
    )

    static func looksSensitive(_ text: String) -> Bool {
        if credentialAssignment?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return true
        }
        guard !isWebURL(text), !isIdentifierCode(text) else { return false }
        var length = 0
        var letters = false, numbers = false, symbols = false
        for character in text {
            length += 1
            if length > 160 || character.isWhitespace { return false }
            letters = letters || character.isLetter
            numbers = numbers || character.isNumber
            symbols = symbols || (!character.isLetter && !character.isNumber)
        }
        return length >= 20 && letters && numbers && symbols
    }

    /// The one shape every system uses for a generated identifier: thirty-two
    /// hex digits in five dashed groups, optionally wrapped in braces. Kept
    /// strict on purpose, so nothing that merely resembles one gets a pass.
    private static func isIdentifierCode(_ text: String) -> Bool {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("{"), value.hasSuffix("}") {
            value = String(value.dropFirst().dropLast())
        }
        let groups = value.split(separator: "-", omittingEmptySubsequences: false)
        guard groups.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        return groups.allSatisfy { $0.allSatisfy(\.isHexDigit) }
    }

    private static func isWebURL(_ text: String) -> Bool {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            return false
        }
        return true
    }
}

enum ClipboardHistoryImageSupport {
    /// An image copied in Finder lands as a one-file entry, so it gets the
    /// same Edit action as an image copied from a browser.
    static func canEdit(_ entry: ClipboardHistoryEntry) -> Bool {
        entry.kind == .image || copiedImageFileURL(entry) != nil
    }

    static func copiedImageFileURL(_ entry: ClipboardHistoryEntry) -> URL? {
        guard entry.kind == .files, entry.filePaths.count == 1 else { return nil }
        let url = URL(fileURLWithPath: entry.filePaths[0], isDirectory: false)
        return ShelfInteractionSupport.editableImage(in: [url])
    }

    static func editorImage(for entry: ClipboardHistoryEntry, directory: URL) -> NSImage? {
        guard entry.kind == .image, let name = entry.imageFile,
              !name.isEmpty, (name as NSString).lastPathComponent == name
        else { return nil }
        return NSImage(contentsOf: directory.appendingPathComponent(name))
    }

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tiff", "tif", "gif", "webp", "bmp", "ico", "icns", "svg", "avif"
    ]

    static func isImageFileName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return imageExtensions.contains(ext)
    }

    static func isImageFilePath(_ path: String, fileManager: FileManager = .default) -> Bool {
        guard isImageFileName(path) else { return false }
        return fileManager.fileExists(atPath: path)
    }
}

/// The color a card's header takes from the app a copy came from: the
/// average of the icon's saturated, visible pixels, kept dark enough that
/// white text stays readable on it. Pure math over RGBA bytes, so the view
/// only has to draw the icon small.
enum ClipboardCardTint {
    struct RGB: Equatable {
        let red: Double
        let green: Double
        let blue: Double
    }

    /// `pixels` holds premultiplied RGBA bytes. Nil when the icon has no
    /// color to speak of (a monochrome glyph), so the caller falls back.
    static func headerColor(rgba pixels: [UInt8]) -> RGB? {
        let count = pixels.count / 4
        var sum = SIMD4<Double>.zero
        for pixel in 0..<count {
            let offset = pixel * 4
            let alpha = Double(pixels[offset + 3]) / 255
            guard alpha > 0.8 else { continue }
            let channels = SIMD3(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2]))
                / 255 / alpha
            let peak = channels.max()
            guard peak > 0.25 else { continue }
            let weight = (peak - channels.min()) / peak
            if weight > 0.3 { sum += SIMD4(channels, 1) * weight }
        }
        guard sum.w > Double(count) * 0.04 else { return nil }
        let average = sum / sum.w
        return readable(RGB(red: average.x, green: average.y, blue: average.z))
    }

    /// Keeps white header text legible: a light color is darkened until its
    /// luminance sits below the threshold, its hue unchanged.
    static func readable(_ color: RGB) -> RGB {
        // For white text, a linear luminance at most this high gives 4.5:1 contrast.
        let maximum = 1.05 / 4.5 - 0.05
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let red = linear(color.red), green = linear(color.green), blue = linear(color.blue)
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        guard luminance > maximum else { return color }
        let scale = maximum / luminance
        func encoded(_ channel: Double) -> Double {
            let value = channel * scale
            return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
        }
        return RGB(red: encoded(red), green: encoded(green), blue: encoded(blue))
    }
}
