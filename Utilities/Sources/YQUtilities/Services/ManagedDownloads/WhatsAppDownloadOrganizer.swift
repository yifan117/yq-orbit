// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Track organisation results and reverse each group of undo actions.

import AppKit
import CryptoKit
import Darwin
import Foundation

/// Experimental organizer for confirmed WhatsApp downloads. It watches only
/// the top level of Downloads, waits until a file is stable, then moves it to
/// the configured folder. File bytes are read only to calculate a local SHA-256
/// digest used for exact duplicate detection.
final class WhatsAppDownloadOrganizer: ObservableObject {
    static let shared = WhatsAppDownloadOrganizer()

    enum Phase: Equatable {
        case idle, waiting, organizing, undoing
        case done(moved: Int, duplicates: Int, failed: Int)
        case failed

        var isDone: Bool {
            if case .done = self { return true }
            return false
        }
    }

    struct Record: Codable, Equatable {
        let digest: String
        let destinationPath: String
        let originalName: String
        let size: Int64
        let organizedAt: Date
    }

    private struct UndoTransaction: Codable {
        enum ActionKind: String, Codable { case move, trash }
        struct Action: Codable {
            let kind: ActionKind
            let currentPath: String
            let restorePath: String?
        }

        let id: UUID
        let actions: [Action]
        let recordsBefore: [Record]
        let recordsAfter: [Record]
        let createdAt: Date
    }

    private typealias SourceFile = WhatsAppDownloadSupport.Download

    private struct Settings {
        let destination: URL
        let delayMinutes: Int
        let categories: Set<WhatsAppDownloadCategory>
        let layout: WhatsAppOrganizerLayout
        let duplicateAction: WhatsAppDuplicateAction
    }

    private struct RunResult {
        let moved: Int
        let duplicates: Int
        let failed: Int
        let records: [Record]
        let undo: UndoTransaction?
        let nextEligible: Date?
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var nextCheck: Date?

    var isBusy: Bool { phase == .organizing || phase == .undoing }
    var canUndo: Bool {
        Self.validUndoTransactions().last != nil
    }

    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.whatsapp-organizer",
                                      qos: .utility)
    private var directorySource: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var operationToken = UUID()

    private init() {}

    static func destinationURL(defaults: UserDefaults = .standard,
                               downloadsURL: URL? = nil) -> URL? {
        let root = downloadsURL
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard let root else { return nil }
        let configured = defaults.string(forKey: DefaultsKey.whatsAppOrganizerDestinationPath) ?? ""
        let destination = configured.isEmpty
            ? root.appendingPathComponent("WhatsApp", isDirectory: true)
            : URL(fileURLWithPath: configured, isDirectory: true)
        let standardized = destination.standardizedFileURL
        guard standardized.path != root.standardizedFileURL.path else {
            return root.appendingPathComponent("WhatsApp", isDirectory: true)
        }
        return standardized
    }

    static func managedDestinationPaths() -> Set<String> {
        Set(loadRecords().map { URL(fileURLWithPath: $0.destinationPath).standardizedFileURL.path })
    }

    func syncWithPreferences() {
        stopMonitoring()
        guard AppFeature.cleaner.isAvailable,
              WhatsAppDownloadSupport.isEnabled,
              UserDefaults.standard.bool(forKey: DefaultsKey.whatsAppOrganizerEnabled),
              UserDefaults.standard.bool(forKey: DefaultsKey.whatsAppDownloadsAccessConfirmed),
              let root = downloadsURL else {
            phase = .idle
            return
        }
        startMonitoring(root: root)
        schedule(after: 2)
    }

    func stop() {
        operationToken = UUID()
        stopMonitoring()
        phase = .idle
    }

    @discardableResult
    func setDestination(_ url: URL?) -> Bool {
        guard let root = downloadsURL, let path = Self.destinationSetting(url, relativeTo: root)
        else { return false }
        UserDefaults.standard.set(path, forKey: DefaultsKey.whatsAppOrganizerDestinationPath)
        syncWithPreferences()
        return true
    }

    // The empty preference selects the default folder. A rejected choice
    // leaves both the saved preference and the current watcher untouched.
    private static func destinationSetting(_ url: URL?, relativeTo root: URL) -> String? {
        guard let url else { return "" }
        let path = url.standardizedFileURL.path
        guard path != root.standardizedFileURL.path else { return nil }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder) else { return nil }
        return folder.boolValue ? path : nil
    }

    func runNow() {
        run(manual: true)
    }

    func undoLastRun(transactionID: UUID? = nil) {
        guard !isBusy else { return }
        let history = Self.validUndoTransactions()
        let requested: UndoTransaction?
        switch transactionID {
        case nil: requested = history.last
        case let id?: requested = history.first { $0.id == id }
        }
        guard let requested, Self.recordsAllowUndo(requested, current: Self.loadRecords()) else { return }
        let id = UUID()
        operationToken = id
        phase = .undoing
        queue.async { [weak self] in
            let success = Self.performUndo(requested) == 0
            DispatchQueue.main.async { [weak self] in
                guard let self, id == self.operationToken else { return }
                self.finishUndo(requested, history: history, success: success)
            }
        }
    }

    private func finishUndo(_ transaction: UndoTransaction, history: [UndoTransaction], success: Bool) {
        defer {
            WhatsAppDownloadManager.shared.scan()
            schedule(after: 2)
        }
        guard success else {
            phase = .failed
            return
        }
        let restored = Self.recordsAfterUndo(transaction, current: Self.loadRecords())
        Self.saveRecords(restored)
        Self.saveUndoTransactions(history.filter { $0.id != transaction.id })
        phase = .done(moved: 0, duplicates: 0, failed: 0)
    }

    private var downloadsURL: URL? {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }

    private func startMonitoring(root: URL) {
        let descriptor = open(root.path, O_EVTONLY)
        guard descriptor >= 0 else {
            schedule(after: 300)
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main)
        source.setEventHandler { [weak self] in self?.schedule(after: 2) }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        directorySource = source
    }

    private func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        nextCheck = nil
        directorySource?.cancel()
        directorySource = nil
    }

    private func schedule(after delay: TimeInterval) {
        guard WhatsAppDownloadSupport.isEnabled,
              UserDefaults.standard.bool(forKey: DefaultsKey.whatsAppOrganizerEnabled) else { return }
        let date = Date().addingTimeInterval(max(1, delay))
        if let nextCheck, nextCheck <= date { return }
        timer?.invalidate()
        let timer = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            self?.run(manual: false)
        }
        timer.tolerance = min(10, max(1, delay / 10))
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        nextCheck = date
        // A fresh .done stays visible as the green just-finished feedback;
        // everything else folds into the quiet waiting state.
        if !isBusy, !phase.isDone { phase = .waiting }
    }

    private func schedule(at date: Date?) {
        guard let date else {
            nextCheck = nil
            phase = .waiting
            return
        }
        schedule(after: max(1, date.timeIntervalSinceNow))
    }

    private func run(manual: Bool) {
        timer?.invalidate()
        timer = nil
        nextCheck = nil
        // A pass already executing keeps its phase untouched: writing .idle
        // here would unmask the busy guard and let a second pass race the
        // first, orphaning the first pass's records and undo transaction.
        guard !isBusy else {
            schedule(after: 60)
            return
        }
        guard AppFeature.cleaner.isAvailable,
              WhatsAppDownloadSupport.isEnabled,
              UserDefaults.standard.bool(forKey: DefaultsKey.whatsAppOrganizerEnabled),
              let root = downloadsURL,
              let settings = settings(root: root) else {
            phase = .idle
            return
        }
        let manager = WhatsAppDownloadManager.shared
        let managerBusy = manager.phase == .scanning || manager.phase == .cleaning
        guard !managerBusy, manual || !manager.reviewVisible else {
            schedule(after: 300)
            return
        }

        let token = UUID()
        operationToken = token
        phase = .organizing
        queue.async { [weak self] in
            let result = Self.organize(root: root, settings: settings)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.operationToken == token else { return }
                self.complete(result, manager: manager)
            }
        }
    }

    private func complete(_ result: RunResult, manager: WhatsAppDownloadManager) {
        Self.saveRecords(result.records)
        if let undo = result.undo {
            let history = Self.validUndoTransactions() + [undo]
            Self.saveUndoTransactions(Array(history.suffix(20)))
        }
        let defaults = UserDefaults.standard
        defaults.set(Date().timeIntervalSince1970, forKey: DefaultsKey.whatsAppOrganizerLastRun)
        defaults.set(result.moved, forKey: DefaultsKey.whatsAppOrganizerLastMoved)
        defaults.set(result.duplicates, forKey: DefaultsKey.whatsAppOrganizerLastDuplicates)
        defaults.set(result.failed, forKey: DefaultsKey.whatsAppOrganizerLastFailed)
        phase = .done(moved: result.moved, duplicates: result.duplicates, failed: result.failed)
        if result.moved + result.duplicates > 0, defaults.bool(forKey: DefaultsKey.whatsAppDownloadsNotify) {
            let text = WhatsAppOrganizerStrings.localized(L10n.shared.language)
            let body = String(format: text.notificationFormat, result.moved, result.duplicates, result.failed)
            if let id = result.undo?.id {
                Notifier.postWhatsAppOrganization(title: text.notificationTitle, body: body,
                                                  undoTitle: text.undo, transactionID: id)
            } else {
                Notifier.post(title: text.notificationTitle, body: body)
            }
        }
        if manager.reviewVisible { manager.scan() }
        schedule(at: result.nextEligible)
    }

    private func settings(root: URL) -> Settings? {
        guard let destination = Self.destinationURL(downloadsURL: root) else { return nil }
        let defaults = UserDefaults.standard
        return Settings(
            destination: destination,
            delayMinutes: WhatsAppDownloadSupport.sanitizedOrganizerDelayMinutes(
                defaults.integer(forKey: DefaultsKey.whatsAppOrganizerDelayMinutes)),
            categories: WhatsAppDownloadSupport.decodedCategories(
                defaults.string(forKey: DefaultsKey.whatsAppOrganizerCategories)),
            layout: WhatsAppOrganizerLayout(
                rawValue: defaults.string(forKey: DefaultsKey.whatsAppOrganizerLayout) ?? "") ?? .flat,
            duplicateAction: WhatsAppDuplicateAction(
                rawValue: defaults.string(
                    forKey: DefaultsKey.whatsAppOrganizerDuplicateAction) ?? "") ?? .trashNew)
    }

    private struct Batch {
        let started: Date
        let settings: Settings
        var records: [Record]
        var moved = 0
        var duplicates = 0
        var failed = 0
        var nextEligible: Date?
        // Reverse the file order for undo, preserving the steps within each move.
        var reversals = [[UndoTransaction.Action]]()

        mutating func consider(_ file: SourceFile) {
            guard settings.categories.contains(file.category) else { return }
            let latest = max(file.downloadedAt, file.modifiedAt)
            guard WhatsAppDownloadSupport.isStableForOrganization(
                downloadedAt: file.downloadedAt, modifiedAt: file.modifiedAt,
                now: started, delayMinutes: settings.delayMinutes) else {
                let retry = latest.addingTimeInterval(TimeInterval(60 * settings.delayMinutes + 1))
                nextEligible = min(retry, nextEligible ?? retry)
                return
            }
            do {
                guard WhatsAppDownloadSupport.fingerprint(for: file.url) == file.fingerprint else {
                    throw CocoaError(.fileReadUnknown)
                }
                let digest = try sha256(of: file.url)
                let match = try firstValidRecordIndex(digest: digest, records: &records)
                guard sourceStillMatches(file) else { throw CocoaError(.fileReadUnknown) }
                try place(file, digest: digest, match: match)
            } catch { failed += 1 }
        }

        mutating func place(_ file: SourceFile, digest: String, match: Int?) throws {
            let name = file.url.lastPathComponent
            let destination: URL
            let actions: [UndoTransaction.Action]
            if match != nil, settings.duplicateAction == .trashNew {
                if let discarded = try trash(file.url) {
                    reversals.append([.init(kind: .move, currentPath: discarded.path, restorePath: file.url.path)])
                }
                duplicates += 1
                return
            } else if let match, settings.duplicateAction == .replaceExisting {
                destination = URL(fileURLWithPath: records[match].destinationPath)
                actions = try replaceVerified(source: file.url, existing: destination, digest: digest)
            } else {
                let folder = WhatsAppDownloadSupport.organizerRelativeComponents(
                    layout: settings.layout, category: file.category, date: file.downloadedAt
                ).reduce(settings.destination) { $0.appendingPathComponent($1, isDirectory: true) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                destination = uniqueDestination(in: folder, preferredName: name)
                actions = try moveVerified(source: file.url, destination: destination, digest: digest)
            }
            let record = Record(digest: digest, destinationPath: destination.path,
                                originalName: name, size: file.size, organizedAt: started)
            if let match, settings.duplicateAction == .replaceExisting {
                records[match] = record
                duplicates += 1
            } else {
                records.append(record)
            }
            reversals.append(actions)
            moved += 1
        }

        func finish(before: [Record]) -> RunResult {
            let retained = Array(records.sorted { $0.organizedAt < $1.organizedAt }.suffix(5_000))
            let steps = reversals.reversed().flatMap { $0 }
            let transaction = steps.isEmpty ? nil : UndoTransaction(
                id: UUID(), actions: steps, recordsBefore: before, recordsAfter: retained, createdAt: started)
            return RunResult(moved: moved, duplicates: duplicates, failed: failed, records: retained,
                             undo: transaction, nextEligible: nextEligible)
        }
    }

    private static func organize(root: URL, settings: Settings) -> RunResult {
        let files = FileManager.default
        do {
            try files.createDirectory(at: settings.destination, withIntermediateDirectories: true)
            let start = Date()
            let inputs = try WhatsAppDownloadSupport.contents(of: root).compactMap {
                WhatsAppDownloadSupport.download(at: $0, in: root)
            }
            let existing = loadRecords()
            var batch = Batch(started: start, settings: settings,
                              records: existing.filter { files.fileExists(atPath: $0.destinationPath) })
            for input in inputs { batch.consider(input) }
            return batch.finish(before: existing)
        } catch {
            return RunResult(moved: 0, duplicates: 0, failed: 1,
                             records: loadRecords(), undo: nil, nextEligible: nil)
        }
    }

    private static func firstValidRecordIndex(digest: String,
                                              records: inout [Record]) throws -> Int? {
        var invalid = IndexSet()
        var valid: Int?
        for (index, record) in records.enumerated() where record.digest == digest {
            let url = URL(fileURLWithPath: record.destinationPath)
            if FileManager.default.fileExists(atPath: url.path), (try? sha256(of: url)) == digest {
                valid = index - invalid.count
                break
            }
            invalid.insert(index)
        }
        if !invalid.isEmpty {
            records = records.enumerated().compactMap { invalid.contains($0.offset) ? nil : $0.element }
        }
        return valid
    }

    private static func uniqueDestination(in folder: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let preferred = folder.appendingPathComponent(preferredName)
        guard fm.fileExists(atPath: preferred.path) else { return preferred }
        let source = URL(fileURLWithPath: preferredName)
        let ext = source.pathExtension
        let stem = source.deletingPathExtension().lastPathComponent
        var counter = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            counter += 1
        }
    }

    private static func moveVerified(source: URL,
                                     destination: URL,
                                     digest: String) throws -> [UndoTransaction.Action] {
        let fm = FileManager.default
        let sourceVolume = (try? source.resourceValues(forKeys: [.volumeIdentifierKey]))?
            .volumeIdentifier as? NSObject
        let destinationVolume = (try? destination.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject

        if WhatsAppDownloadSupport.isSameVolume(source: sourceVolume,
                                                destination: destinationVolume) {
            // Same volume: this is a rename, so no byte ever moves and the
            // digest cannot change. Re-hashing here read a second full copy of
            // every file - on a multi-gigabyte video, longer than the move.
            // The cross-volume branch below copies and must still verify.
            try fm.moveItem(at: source, to: destination)
            return [.init(kind: .move, currentPath: destination.path,
                          restorePath: source.path)]
        }

        let temporary = destination.deletingLastPathComponent().appendingPathComponent(
            ".yqutilities-\(UUID().uuidString).partial")
        do {
            try fm.copyItem(at: source, to: temporary)
            guard try sha256(of: temporary) == digest else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try fm.moveItem(at: temporary, to: destination)
            guard let trashedSource = try trash(source) else {
                _ = try? trash(destination)
                throw CocoaError(.fileWriteUnknown)
            }
            return [
                .init(kind: .trash, currentPath: destination.path, restorePath: nil),
                .init(kind: .move, currentPath: trashedSource.path, restorePath: source.path),
            ]
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
    }

    private static func replaceVerified(source: URL,
                                        existing: URL,
                                        digest: String) throws -> [UndoTransaction.Action] {
        let fm = FileManager.default
        let staging = existing.deletingLastPathComponent().appendingPathComponent(
            ".yqutilities-replaced-\(UUID().uuidString).partial")
        try fm.moveItem(at: existing, to: staging)
        do {
            let newActions = try moveVerified(source: source,
                                              destination: existing,
                                              digest: digest)
            guard let trashedExisting = try trash(staging) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return newActions + [
                .init(kind: .move, currentPath: trashedExisting.path,
                      restorePath: existing.path),
            ]
        } catch {
            if !fm.fileExists(atPath: existing.path) {
                try? fm.moveItem(at: staging, to: existing)
            } else {
                _ = try? trash(staging)
            }
            throw error
        }
    }

    private static func trash(_ url: URL) throws -> URL? {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
        return resultingURL as URL?
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func sourceStillMatches(_ source: SourceFile) -> Bool {
        guard WhatsAppDownloadSupport.fingerprint(for: source.url) == source.fingerprint,
              let attributes = try? FileManager.default.attributesOfItem(
                atPath: source.url.path),
              let size = (attributes[.size] as? NSNumber)?.int64Value,
              let modified = attributes[.modificationDate] as? Date else { return false }
        return size == source.size
            && abs(modified.timeIntervalSince(source.modifiedAt)) < 0.001
    }

    private static func loadRecords() -> [Record] {
        guard let data = UserDefaults.standard.data(forKey: DefaultsKey.whatsAppOrganizerRecords),
              !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }

    private static func saveRecords(_ records: [Record]) {
        let data = (try? JSONEncoder().encode(records)) ?? Data()
        UserDefaults.standard.set(data, forKey: DefaultsKey.whatsAppOrganizerRecords)
    }

    private static func loadUndoTransactions() -> [UndoTransaction] {
        guard let data = UserDefaults.standard.data(
            forKey: DefaultsKey.whatsAppOrganizerUndoTransaction),
              !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([UndoTransaction].self, from: data)) ?? []
    }

    private static func validUndoTransactions(now: Date = Date()) -> [UndoTransaction] {
        loadUndoTransactions()
            .filter { WhatsAppDownloadSupport.organizerUndoIsValid(
                createdAt: $0.createdAt, now: now) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    private static func saveUndoTransactions(_ transactions: [UndoTransaction]) {
        let data = (try? JSONEncoder().encode(transactions)) ?? Data()
        UserDefaults.standard.set(data,
                                  forKey: DefaultsKey.whatsAppOrganizerUndoTransaction)
    }

    private static func recordMap(_ records: [Record]) -> [String: Record] {
        Dictionary(records.map { ($0.destinationPath, $0) },
                   uniquingKeysWith: { _, latest in latest })
    }

    private static func affectedRecordPaths(_ transaction: UndoTransaction) -> Set<String> {
        let before = recordMap(transaction.recordsBefore)
        let after = recordMap(transaction.recordsAfter)
        return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    }

    private static func recordsAllowUndo(_ transaction: UndoTransaction,
                                         current: [Record]) -> Bool {
        let expected = recordMap(transaction.recordsAfter)
        let current = recordMap(current)
        return affectedRecordPaths(transaction).allSatisfy { current[$0] == expected[$0] }
    }

    private static func recordsAfterUndo(_ transaction: UndoTransaction,
                                         current: [Record]) -> [Record] {
        let before = recordMap(transaction.recordsBefore)
        var result = recordMap(current)
        for path in affectedRecordPaths(transaction) {
            result[path] = before[path]
        }
        return result.values.sorted { $0.organizedAt < $1.organizedAt }
    }

    private static func performUndo(_ transaction: UndoTransaction) -> Int {
        transaction.actions.reduce(into: 0) { failures, step in
            do { try reverse(step) } catch { failures += 1 }
        }
    }

    private static func reverse(_ step: UndoTransaction.Action) throws {
        let files = FileManager.default
        let source = URL(fileURLWithPath: step.currentPath)
        guard files.fileExists(atPath: source.path) else { throw CocoaError(.fileNoSuchFile) }
        switch step.kind {
        case .trash:
            _ = try trash(source)
        case .move:
            guard let path = step.restorePath else { throw CocoaError(.fileWriteUnknown) }
            let target = URL(fileURLWithPath: path)
            guard !files.fileExists(atPath: target.path) else { throw CocoaError(.fileWriteFileExists) }
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.moveItem(at: source, to: target)
        }
    }
}
