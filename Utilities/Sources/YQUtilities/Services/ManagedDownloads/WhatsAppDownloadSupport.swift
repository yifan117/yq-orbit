// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20: Share download metadata and file identity checks across both services.

import Foundation
import UniformTypeIdentifiers

/// User-facing buckets for confirmed WhatsApp downloads. The raw values are
/// persisted, so cases may be appended but never renamed.
enum WhatsAppDownloadCategory: String, CaseIterable, Identifiable {
    case image, video, audio, document, archive, other

    var id: String { rawValue }
}

enum WhatsAppOrganizerLayout: String, CaseIterable, Identifiable {
    case flat, category, month

    var id: String { rawValue }
}

enum WhatsAppDuplicateAction: String, CaseIterable, Identifiable {
    case trashNew, keepBoth, replaceExisting

    var id: String { rawValue }
}

/// Read-only file inspection and shared rules for WhatsApp downloads.
enum WhatsAppDownloadSupport {
    // Both review and organisation need the same evidence before acting on a file.
    struct Download {
        let url: URL
        let fingerprint: String
        let size: Int64
        let downloadedAt: Date
        let modifiedAt: Date
        let category: WhatsAppDownloadCategory
    }

    static let metadataKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey,
        .isPackageKey, .isHiddenKey, .fileSizeKey, .contentTypeKey, .quarantinePropertiesKey,
        .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey
    ]

    static func fingerprint(for url: URL) -> String? {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              let volume = info[.systemNumber] as? NSNumber,
              let file = info[.systemFileNumber] as? NSNumber else { return nil }
        return String(volume.uint64Value) + ":" + String(file.uint64Value)
    }

    static func download(at url: URL, in root: URL, recursive: Bool = false) -> Download? {
        let file = url.standardizedFileURL
        let inside = recursive ? isDescendant(file, of: root) : isDirectChild(file, of: root)
        guard inside, !isIncompleteFile(extension: file.pathExtension),
              let info = try? file.resourceValues(forKeys: metadataKeys), info.isRegularFile == true
        else { return nil }
        let rejected = [info.isDirectory, info.isPackage, info.isSymbolicLink, info.isAliasFile, info.isHidden]
        guard !rejected.contains(true), let origin = info.quarantineProperties,
              isWhatsAppAgent(origin["LSQuarantineAgentName"] as? String) else { return nil }
        let timestamp = origin["LSQuarantineTimeStamp"] as? Date
        guard let received = timestamp ?? info.addedToDirectoryDate ?? info.creationDate,
              let identity = fingerprint(for: file) else { return nil }
        return Download(url: file, fingerprint: identity, size: Int64(info.fileSize ?? 0),
                        downloadedAt: received, modifiedAt: info.contentModificationDate ?? received,
                        category: category(contentTypeIdentifier: info.contentType?.identifier,
                                           extension: file.pathExtension))
    }

    static func contents(of root: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(metadataKeys),
            options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
    }

    static let allowedRetentionDays = [1, 2, 7, 14, 30]
    static let allowedOrganizerDelayMinutes = [1, 5, 15, 60]
    static let organizerUndoLifetime: TimeInterval = 7 * 86_400
    static let defaultCategories: Set<WhatsAppDownloadCategory> = [.image, .video, .audio]

    private static let incompleteExtensions: Set<String> = [
        "download", "part", "partial", "crdownload", "tmp",
    ]

    private static let archiveExtensions: Set<String> = [
        "7z", "bz", "bz2", "cab", "dmg", "gz", "iso", "rar", "tar", "tgz", "xz", "zip",
    ]

    private static let documentExtensions: Set<String> = [
        "csv", "doc", "docm", "docx", "epub", "key", "md", "numbers", "odp", "ods", "odt",
        "pages", "pdf", "ppt", "pptm", "pptx", "rtf", "tex", "txt", "xls", "xlsm", "xlsx",
    ]

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.whatsAppDownloadsEnabled)
    }

    static func sanitizedRetentionDays(_ value: Int) -> Int {
        allowedRetentionDays.contains(value) ? value : 7
    }

    static func sanitizedOrganizerDelayMinutes(_ value: Int) -> Int {
        allowedOrganizerDelayMinutes.contains(value) ? value : 5
    }

    static func encodedCategories(_ categories: Set<WhatsAppDownloadCategory>) -> String {
        WhatsAppDownloadCategory.allCases
            .filter(categories.contains)
            .map(\.rawValue)
            .joined(separator: ",")
    }

    static func decodedCategories(_ raw: String?) -> Set<WhatsAppDownloadCategory> {
        guard let raw else { return defaultCategories }
        let decoded = Set(raw.split(separator: ",").compactMap {
            WhatsAppDownloadCategory(rawValue: String($0))
        })
        return decoded
    }

    static func isWhatsAppAgent(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("WhatsApp") == .orderedSame
    }

    static func isIncompleteFile(extension rawExtension: String) -> Bool {
        incompleteExtensions.contains(rawExtension.lowercased())
    }

    static func isDirectChild(_ candidate: URL, of root: URL) -> Bool {
        candidate.standardizedFileURL.deletingLastPathComponent().path
            == root.standardizedFileURL.path
    }

    static func isDescendant(_ candidate: URL, of root: URL) -> Bool {
        let candidateParts = candidate.standardizedFileURL.pathComponents
        let rootParts = root.standardizedFileURL.pathComponents
        return candidateParts.count > rootParts.count
            && candidateParts.prefix(rootParts.count).elementsEqual(rootParts)
    }

    static func isStableForOrganization(downloadedAt: Date,
                                        modifiedAt: Date,
                                        now: Date,
                                        delayMinutes: Int) -> Bool {
        let delay = TimeInterval(sanitizedOrganizerDelayMinutes(delayMinutes) * 60)
        return now.timeIntervalSince(max(downloadedAt, modifiedAt)) >= delay
    }

    static func organizerUndoIsValid(createdAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return age >= 0 && age < organizerUndoLifetime
    }

    /// Whether an organizer move stays on one volume, which is the only case
    /// where the move is a rename and the destination needs no re-hash.
    /// `volumeIdentifier` is opaque and only `isEqual` is defined on it, so
    /// that is what decides here. An unknown identity answers "not the same
    /// volume": guessing wrong that way only costs a verified copy, while the
    /// opposite guess would let a real cross-volume copy through unchecked.
    /// The inverse fallback in `CutPasteProgressSupport.isCrossVolume` is
    /// deliberate - there an unknown identity only hides a progress bar.
    static func isSameVolume(source: NSObject?, destination: NSObject?) -> Bool {
        guard let source, let destination else { return false }
        return source.isEqual(destination)
    }

    static func organizerCategoryFolder(_ category: WhatsAppDownloadCategory) -> String {
        switch category {
        case .image: return "Images"
        case .video: return "Videos"
        case .audio: return "Audio"
        case .document: return "Documents"
        case .archive: return "Archives"
        case .other: return "Other"
        }
    }

    static func organizerRelativeComponents(layout: WhatsAppOrganizerLayout,
                                            category: WhatsAppDownloadCategory,
                                            date: Date,
                                            calendar: Calendar = .current) -> [String] {
        switch layout {
        case .flat:
            return []
        case .category:
            return [organizerCategoryFolder(category)]
        case .month:
            let components = calendar.dateComponents([.year, .month], from: date)
            guard let year = components.year, let month = components.month else { return [] }
            return [String(format: "%04d", year), String(format: "%02d", month)]
        }
    }

    static func category(contentTypeIdentifier: String?,
                         extension rawExtension: String) -> WhatsAppDownloadCategory {
        let suffix = rawExtension.lowercased()
        if let known = suffixes[suffix] { return known }
        guard let identifier = contentTypeIdentifier, let type = UTType(identifier) else { return .other }
        return typeRules.first { type.conforms(to: $0.parent) }?.category ?? .other
    }

    private static let suffixes: [String: WhatsAppDownloadCategory] = {
        var lookup = Dictionary(uniqueKeysWithValues: documentExtensions.map {
            ($0, WhatsAppDownloadCategory.document)
        })
        for suffix in archiveExtensions { lookup[suffix] = .archive }
        return lookup
    }()

    private static let typeRules: [(parent: UTType, category: WhatsAppDownloadCategory)] = [
        (.image, .image), (.movie, .video), (.video, .video), (.audio, .audio),
        (.archive, .archive), (.pdf, .document), (.text, .document),
    ]

    /// A file is old enough only when both its download/addition date and its
    /// latest edit are beyond the retention window. Editing a document in
    /// place therefore postpones cleanup instead of losing recent work.
    static func isOldEnough(downloadedAt: Date,
                            modifiedAt: Date,
                            now: Date,
                            retentionDays: Int,
                            calendar: Calendar = .current) -> Bool {
        let days = sanitizedRetentionDays(retentionDays)
        guard let cutoff = calendar.date(byAdding: .day, value: -days, to: now) else { return false }
        return downloadedAt <= cutoff && modifiedAt <= cutoff
    }

    static func isEligibleForRules(category: WhatsAppDownloadCategory,
                                   downloadedAt: Date,
                                   modifiedAt: Date,
                                   now: Date,
                                   retentionDays: Int,
                                   enabledCategories: Set<WhatsAppDownloadCategory>) -> Bool {
        guard enabledCategories.contains(category) else { return false }
        return isOldEnough(downloadedAt: downloadedAt, modifiedAt: modifiedAt,
                           now: now, retentionDays: retentionDays)
    }

    static func isEligibleForAutomaticCleanup(category: WhatsAppDownloadCategory,
                                              downloadedAt: Date,
                                              modifiedAt: Date,
                                              now: Date,
                                              retentionDays: Int,
                                              enabledCategories: Set<WhatsAppDownloadCategory>,
                                              includeExisting: Bool,
                                              automaticStartDate: Date?) -> Bool {
        // Check the opt-in boundary against arrival, even when a later edit
        // pushed the retention deadline past the start of automation.
        if !includeExisting {
            guard let start = automaticStartDate, downloadedAt >= start else { return false }
        }
        return isEligibleForRules(category: category, downloadedAt: downloadedAt,
                                  modifiedAt: modifiedAt, now: now, retentionDays: retentionDays,
                                  enabledCategories: enabledCategories)
    }

    static func nextAutomaticCheck(after date: Date,
                                   calendar: Calendar = .current) -> Date? {
        var components = DateComponents()
        components.hour = 9
        components.minute = 0
        return calendar.nextDate(after: date, matching: components,
                                 matchingPolicy: .nextTime)
    }

    static func missedAutomaticCheck(now: Date,
                                     lastRun: Date?,
                                     calendar: Calendar = .current) -> Bool {
        guard let lastRun,
              let today = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now),
              now >= today else { return false }
        return lastRun < today
    }
}
