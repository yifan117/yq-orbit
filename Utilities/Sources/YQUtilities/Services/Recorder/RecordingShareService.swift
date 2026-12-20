// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Use shared file checks and reconcile the local link list before scheduling expiry.
// Modified by YQ Software Solutions on 2026-12-20: Separate construction of deletion requests from response handling.

import AppKit
import Foundation

enum RecordingShareError: Error {
    case invalidArtifact
    case invalidEndpoint
    case unavailable
    case rejected
    case invalidResponse
    case localStorage
}

@MainActor
final class RecordingShareService: ObservableObject {
    static let shared = RecordingShareService()

    @Published private(set) var records: [RecordingShareRecord] = []

    private let session: URLSession
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var expiryRefresh: DispatchWorkItem?
    private var removedRecordIDs = Set<String>()

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 300
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        // An expiry that came due during sleep never triggers its timer: the
        // deadline below is armed on a clock that stops with the Mac, so a link
        // that ran out overnight stays listed as live for as long as the Mac
        // slept. Waking up recomputes and catches the miss.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        refresh()
    }

    var endpoint: URL {
        RecordingSharingSupport.endpoint(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            developerOverride: UserDefaults.standard.string(
                forKey: DefaultsKey.screenshotSharingDeveloperEndpoint))
    }

    func refresh(now: Date = Date()) {
        let stored = try? loadRecords()
        let active = normalizedRecords((stored ?? []) + records, now: now)
        // Keep deletion markers until the on-disk list reflects the change.
        if let stored, active == stored || (try? saveRecords(active)) != nil {
            removedRecordIDs.removeAll()
        }
        records = active
        scheduleExpiryRefresh(now: now)
    }

    func createLink(artifact: RecorderExporter.ShareArtifact,
                    duration: RecordingShareDuration) async throws -> RecordingShareRecord {
        guard !AppInfo.managedByOrbit else { throw RecordingShareError.unavailable }
        defer { artifact.discard() }
        guard UserDefaults.standard.bool(forKey: DefaultsKey.recorderSharingEnabled) else {
            throw RecordingShareError.unavailable
        }
        let file = artifact.fileURL
        guard let bytes = RecordingSharingSupport.uploadSize(of: file)
        else { throw RecordingShareError.invalidArtifact }

        let serviceEndpoint = endpoint
        guard let url = RecordingSharingSupport.uploadURL(endpoint: serviceEndpoint,
                                                          duration: duration)
        else { throw RecordingShareError.invalidEndpoint }

        do {
            try saveRecords(normalizedRecords(try loadRecords() + records))
        } catch {
            throw RecordingShareError.localStorage
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(String(bytes), forHTTPHeaderField: "Content-Length")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, fromFile: file)
        } catch {
            throw RecordingShareError.unavailable
        }
        guard let http = response as? HTTPURLResponse else {
            throw RecordingShareError.invalidResponse
        }
        guard http.statusCode == 201 else {
            throw http.statusCode == 429 || http.statusCode == 503 || http.statusCode == 507
                ? RecordingShareError.unavailable
                : RecordingShareError.rejected
        }
        guard data.count <= 64 * 1_024,
              let decoded = try? decoder.decode(RecordingShareResponse.self, from: data),
              let record = RecordingSharingSupport.record(response: decoded,
                                                           endpoint: serviceEndpoint)
        else { throw RecordingShareError.invalidResponse }

        removedRecordIDs.remove(record.id)
        let updated = normalizedRecords(records + [record])
        do {
            try saveRecords(updated)
        } catch {
            if (try? await deleteRemote(record)) != nil {
                removedRecordIDs.insert(record.id)
                throw RecordingShareError.localStorage
            }
        }
        records = updated
        scheduleExpiryRefresh()
        return record
    }

    func delete(_ record: RecordingShareRecord) async throws {
        if record.expiresAt > Date() {
            try await deleteRemote(record)
        }
        removeLocalLink(id: record.id)
    }

    private func removeLocalLink(id: String) {
        removedRecordIDs.insert(id)
        let stored = try? loadRecords()
        let remaining = normalizedRecords((stored ?? []) + records)
        records = remaining
        scheduleExpiryRefresh()

        // Never overwrite an unreadable index. Keep suppressing the deleted
        // link until a successful write or a subsequent refresh reconciles it.
        guard stored != nil, (try? saveRecords(remaining)) != nil else { return }
        removedRecordIDs.remove(id)
    }

    @discardableResult
    func copy(_ url: URL) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareYQUtilitiesSource()
        return pasteboard.setString(url.absoluteString, forType: .string)
    }

    private func deleteRemote(_ record: RecordingShareRecord) async throws {
        let request = deletionRequest(for: record)
        // An already absent recording satisfies the same postcondition as a deletion.
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { throw RecordingShareError.unavailable }
        switch http.statusCode {
        case 204, 404: return
        default: throw RecordingShareError.unavailable
        }
    }

    private func deletionRequest(for record: RecordingShareRecord) -> URLRequest {
        let collection = record.endpoint.appendingPathComponent("v1", isDirectory: true)
            .appendingPathComponent("recordings", isDirectory: true)
        var request = URLRequest(url: collection.appendingPathComponent(record.id, isDirectory: false))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(record.deleteToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private var storageDirectory: URL? {
        PrivateFileStore.containerURL?
            .appendingPathComponent("TemporaryRecordingLinks", isDirectory: true)
    }

    private func loadRecords() throws -> [RecordingShareRecord] {
        guard let directory = storageDirectory else { throw RecordingShareError.localStorage }
        let index = directory.appendingPathComponent("records.json")
        let contents: Data
        do {
            contents = try Data(contentsOf: index)
        } catch {
            // First use has no index. Never treat a present but unreadable
            // index as empty and overwrite the saved deletion tokens.
            if FileManager.default.fileExists(atPath: index.path) {
                throw RecordingShareError.localStorage
            }
            return []
        }
        guard let records = try? decoder.decode([RecordingShareRecord].self, from: contents)
        else { throw RecordingShareError.localStorage }
        return records
    }

    private func saveRecords(_ records: [RecordingShareRecord]) throws {
        let index = try prepareRecordIndex()
        guard let contents = try? encoder.encode(records),
              PrivateFileStore.write(contents, to: index) else {
            throw RecordingShareError.localStorage
        }
    }

    private func prepareRecordIndex() throws -> URL {
        guard let directory = storageDirectory, PrivateFileStore.createDirectory(at: directory) else {
            throw RecordingShareError.localStorage
        }
        return directory.appendingPathComponent("records.json")
    }

    private func normalizedRecords(_ candidates: [RecordingShareRecord],
                                   now: Date = Date()) -> [RecordingShareRecord] {
        RecordingSharingSupport.activeRecords(candidates, excluding: removedRecordIDs, at: now)
    }

    private func scheduleExpiryRefresh(now: Date = Date()) {
        expiryRefresh?.cancel()
        expiryRefresh = nil
        guard let expiration = records.first?.expiresAt else { return }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        expiryRefresh = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + max(0.1, expiration.timeIntervalSince(now) + 0.1),
            execute: item)
    }
}
