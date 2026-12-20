// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Use shared file inspection and revalidate cleanup selections.

import AppKit
import Foundation

/// Scans only the top level of Downloads, surfaces files that macOS itself
/// attributes to WhatsApp, and moves reviewed/eligible items to the Trash.
/// It never reads file contents or reaches into WhatsApp's container.
final class WhatsAppDownloadManager: ObservableObject {
    static let shared = WhatsAppDownloadManager()

    enum Phase: Equatable {
        case idle, scanning, results, cleaning
        case done(moved: Int, bytes: Int64, failed: Int)
        case failed
    }

    enum AccessStatus: Equatable {
        case unknown, available, denied
    }

    struct Candidate: Identifiable, Equatable {
        let id: String
        let url: URL
        let size: Int64
        let downloadedAt: Date
        let modifiedAt: Date
        let category: WhatsAppDownloadCategory
        let managedRoot: URL
        let allowsDescendants: Bool
        /// Filed away by the organizer: manual review still lists it, the
        /// automation never touches it.
        let organized: Bool
        let eligibleForRules: Bool
        let eligibleForAutomaticCleanup: Bool
        var excluded: Bool
        var include: Bool

        var name: String { url.lastPathComponent }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var accessStatus: AccessStatus = .unknown
    @Published var candidates: [Candidate] = []
    private(set) var reviewVisible = false

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.whatsapp-downloads",
                                      qos: .userInitiated)
    private var operationToken = UUID()

    private init() {}

    var selectedCount: Int { candidates.filter(\.include).count }
    var selectedBytes: Int64 { candidates.filter(\.include).reduce(0) { $0 + $1.size } }
    var eligibleCount: Int { candidates.filter { $0.eligibleForRules && !$0.excluded }.count }
    var automaticEligibleCount: Int {
        candidates.filter { $0.eligibleForAutomaticCleanup && !$0.excluded }.count
    }

    var totalBytes: Int64 { candidates.reduce(0) { $0 + $1.size } }

    var downloadsURL: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    func reset() {
        operationToken = UUID()
        candidates = []
        phase = .idle
    }

    func setReviewVisible(_ visible: Bool) {
        reviewVisible = visible
    }

    func scan() {
        guard phase != .scanning, phase != .cleaning else { return }
        guard let root = downloadsURL else {
            accessStatus = .denied
            phase = .failed
            return
        }

        let token = UUID()
        operationToken = token
        candidates = []
        phase = .scanning

        let settings = Self.settingsSnapshot()
        let excluded = Set(UserDefaults.standard.stringArray(
            forKey: DefaultsKey.whatsAppDownloadsExclusions) ?? [])

        queue.async { [weak self] in
            let result = Result { try Self.review(root: root, settings: settings, excluded: excluded) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationToken == token else { return }
                switch result {
                case let .success(found):
                    UserDefaults.standard.set(true,
                                              forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed)
                    self.accessStatus = .available
                    self.candidates = found
                    self.phase = .results
                case .failure:
                    UserDefaults.standard.set(false,
                                              forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed)
                    self.accessStatus = .denied
                    self.candidates = []
                    self.phase = .failed
                }
            }
        }
    }

    private static func review(root: URL, settings: SettingsSnapshot, excluded: Set<String>) throws -> [Candidate] {
        let direct = try WhatsAppDownloadSupport.contents(of: root)
        // Filed downloads remain reviewable. Only the top level participates in automation.
        let filed = WhatsAppDownloadOrganizer.managedDestinationPaths()
            .map { URL(fileURLWithPath: $0).standardizedFileURL }
            .filter { !WhatsAppDownloadSupport.isDirectChild($0, of: root) }
        let now = Date()
        var rows = direct.compactMap {
            candidate(at: $0, root: root, settings: settings, excluded: excluded, now: now)
        }
        rows += filed.compactMap {
            candidate(at: $0, root: $0.deletingLastPathComponent(), organized: true,
                      settings: settings, excluded: excluded, now: now)
        }
        return rows.sorted { first, second in
            if first.downloadedAt == second.downloadedAt {
                return first.name.localizedCaseInsensitiveCompare(second.name) == .orderedAscending
            }
            return first.downloadedAt > second.downloadedAt
        }
    }

    func setInclude(_ include: Bool, for id: String) {
        guard let index = candidates.firstIndex(where: { $0.id == id }),
              !candidates[index].excluded else { return }
        candidates[index].include = include
    }

    func selectRules() { select(\.eligibleForRules) }

    func selectAutomaticRules() { select(\.eligibleForAutomaticCleanup) }

    private func select(_ eligibility: KeyPath<Candidate, Bool>) {
        for index in candidates.indices {
            let item = candidates[index]
            candidates[index].include = !item.excluded && item[keyPath: eligibility]
        }
    }

    func exclude(_ id: String) { setExcluded(true, id: id) }
    func removeExclusion(_ id: String) { setExcluded(false, id: id) }

    private func setExcluded(_ excluded: Bool, id: String) {
        guard let index = candidates.firstIndex(where: { $0.id == id }) else { return }
        let key = DefaultsKey.whatsAppDownloadsExclusions
        let defaults = UserDefaults.standard
        var saved = Set(defaults.stringArray(forKey: key) ?? [])
        if excluded { saved.insert(id) } else { saved.remove(id) }
        defaults.set(saved.sorted(), forKey: key)
        candidates[index].excluded = excluded
        candidates[index].include = !excluded && candidates[index].eligibleForRules
    }

    func reveal(_ id: String) {
        guard let candidate = candidates.first(where: { $0.id == id }) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([candidate.url])
    }

    func cleanSelected(automatic: Bool) {
        let chosen = candidates.filter(\.include)
        guard !chosen.isEmpty, downloadsURL != nil else { return }
        phase = .cleaning
        let token = UUID()
        operationToken = token
        let settings = Self.settingsSnapshot()

        queue.async { [weak self] in
            let result = Self.clean(chosen, settings: settings, automatic: automatic)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationToken == token else { return }
                self.candidates.removeAll { result.ids.contains($0.id) }
                self.recordCleanup(moved: result.ids.count, bytes: result.bytes,
                                   failed: result.failed, automatic: automatic)
                self.phase = .done(moved: result.ids.count, bytes: result.bytes, failed: result.failed)
            }
        }
    }

    private static func clean(_ items: [Candidate], settings: SettingsSnapshot, automatic: Bool)
        -> (ids: Set<String>, bytes: Int64, failed: Int) {
        var result = (ids: Set<String>(), bytes: Int64(0), failed: 0)
        for item in items {
            guard let verified = candidate(at: item.url, root: item.managedRoot,
                                           allowsDescendants: item.allowsDescendants, organized: item.organized,
                                           settings: settings, excluded: [], now: Date()),
                  verified.id == item.id else {
                result.failed += 1
                continue
            }
            guard !automatic || verified.eligibleForAutomaticCleanup else { continue }
            do {
                try FileManager.default.trashItem(at: verified.url, resultingItemURL: nil)
                result.ids.insert(verified.id)
                result.bytes += verified.size
            } catch { result.failed += 1 }
        }
        return result
    }
    /// Records a successful scheduled pass that had nothing eligible. This is
    /// still useful proof that the automation is alive.
    func completeAutomaticWithoutCleaning() {
        recordCleanup(moved: 0, bytes: 0, failed: 0, automatic: true)
        phase = .done(moved: 0, bytes: 0, failed: 0)
    }

    private func recordCleanup(moved: Int, bytes: Int64, failed: Int, automatic: Bool) {
        let defaults = UserDefaults.standard
        defaults.set(Date().timeIntervalSince1970, forKey: DefaultsKey.whatsAppDownloadsLastCleanup)
        defaults.set(moved, forKey: DefaultsKey.whatsAppDownloadsLastCleanupCount)
        defaults.set(bytes, forKey: DefaultsKey.whatsAppDownloadsLastCleanupBytes)
        defaults.set(failed, forKey: DefaultsKey.whatsAppDownloadsLastCleanupFailed)
        defaults.set(automatic, forKey: DefaultsKey.whatsAppDownloadsLastCleanupAutomatic)
    }

    private struct SettingsSnapshot {
        let retentionDays: Int
        let categories: Set<WhatsAppDownloadCategory>
        let includeExisting: Bool
        let automaticStartDate: Date?
    }

    private static func settingsSnapshot() -> SettingsSnapshot {
        let defaults = UserDefaults.standard
        let start = defaults.double(forKey: DefaultsKey.whatsAppDownloadsAutomaticStartDate)
        return SettingsSnapshot(
            retentionDays: WhatsAppDownloadSupport.sanitizedRetentionDays(
                defaults.integer(forKey: DefaultsKey.whatsAppDownloadsRetentionDays)),
            categories: WhatsAppDownloadSupport.decodedCategories(
                defaults.string(forKey: DefaultsKey.whatsAppDownloadsCategories)),
            includeExisting: defaults.bool(forKey: DefaultsKey.whatsAppDownloadsIncludeExisting),
            automaticStartDate: start > 0 ? Date(timeIntervalSince1970: start) : nil)
    }


    private static func candidate(at url: URL,
                                  root: URL,
                                  allowsDescendants: Bool = false,
                                  organized: Bool = false,
                                  settings: SettingsSnapshot,
                                  excluded: Set<String>,
                                  now: Date) -> Candidate? {
        let standardizedRoot = root.standardizedFileURL
        guard let file = WhatsAppDownloadSupport.download(at: url, in: standardizedRoot,
                                                          recursive: allowsDescendants) else { return nil }
        let (category, downloadedAt, modifiedAt) = (file.category, file.downloadedAt, file.modifiedAt)
        let rules = WhatsAppDownloadSupport.isEligibleForRules(
            category: category, downloadedAt: downloadedAt, modifiedAt: modifiedAt,
            now: now, retentionDays: settings.retentionDays,
            enabledCategories: settings.categories)
        let automatic = !organized && WhatsAppDownloadSupport.isEligibleForAutomaticCleanup(
            category: category, downloadedAt: downloadedAt, modifiedAt: modifiedAt,
            now: now, retentionDays: settings.retentionDays,
            enabledCategories: settings.categories,
            includeExisting: settings.includeExisting,
            automaticStartDate: settings.automaticStartDate)
        let isExcluded = excluded.contains(file.fingerprint)
        return Candidate(id: file.fingerprint, url: file.url, size: file.size,
                         downloadedAt: downloadedAt, modifiedAt: modifiedAt,
                         category: category, managedRoot: standardizedRoot,
                         allowsDescendants: allowsDescendants, organized: organized,
                         eligibleForRules: rules,
                         eligibleForAutomaticCleanup: automatic,
                         excluded: isExcluded, include: rules && !isExcluded)
    }

}
