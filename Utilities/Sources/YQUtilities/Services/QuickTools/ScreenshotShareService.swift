// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Reconcile active records once per refresh and classify upload responses.

import AppKit
import Foundation

enum ScreenshotShareError: Error {
    case invalidImage
    case invalidEndpoint
    case unavailable
    case rejected
    case invalidResponse
    case localStorage
}

@MainActor
final class ScreenshotShareService: ObservableObject {
    static let shared = ScreenshotShareService()

    @Published private(set) var records: [ScreenshotShareRecord] = []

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
        configuration.timeoutIntervalForRequest = 75
        configuration.timeoutIntervalForResource = 90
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
        ScreenshotSharingSupport.endpoint(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            developerOverride: UserDefaults.standard.string(
                forKey: DefaultsKey.screenshotSharingDeveloperEndpoint))
    }

    func refresh(now: Date = Date()) {
        let persisted = try? loadRecords()
        let active = normalizedRecords((persisted ?? []) + records, now: now)
        // Until a write succeeds, a removed link may still be on disk.
        if let persisted, persisted == active || (try? saveRecords(active)) != nil {
            removedRecordIDs.removeAll()
        }
        records = active
        scheduleExpiryRefresh(now: now)
    }

    func createLink(pngData: Data,
                    duration: ScreenshotShareDuration) async throws -> ScreenshotShareRecord {
        guard !AppInfo.managedByOrbit else { throw ScreenshotShareError.unavailable }
        guard AppFeature.screenshot.isAvailable,
              UserDefaults.standard.bool(forKey: DefaultsKey.screenshotSharingEnabled) else {
            throw ScreenshotShareError.unavailable
        }
        guard !pngData.isEmpty,
              pngData.count <= ScreenshotSharingSupport.maximumUploadBytes,
              pngData.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        else { throw ScreenshotShareError.invalidImage }
        let serviceEndpoint = endpoint
        guard let url = ScreenshotSharingSupport.uploadURL(endpoint: serviceEndpoint,
                                                           duration: duration)
        else { throw ScreenshotShareError.invalidEndpoint }

        // Do not create a link unless its private deletion token has a place
        // to live. A successful upload must never disappear from the app just
        // because local persistence was already unavailable.
        do {
            try saveRecords(normalizedRecords(try loadRecords() + records))
        } catch {
            throw ScreenshotShareError.localStorage
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")

        let response: (Data, URLResponse)
        do {
            response = try await session.upload(for: request, from: pngData)
        } catch {
            throw ScreenshotShareError.unavailable
        }
        switch (response.1 as? HTTPURLResponse)?.statusCode {
        case 201: break
        case 429, 503, 507: throw ScreenshotShareError.unavailable
        case nil: throw ScreenshotShareError.invalidResponse
        default: throw ScreenshotShareError.rejected
        }
        let body = response.0
        guard body.count <= 65_536,
              let decoded = try? decoder.decode(ScreenshotShareResponse.self, from: body),
              let record = ScreenshotSharingSupport.record(response: decoded, endpoint: serviceEndpoint)
        else { throw ScreenshotShareError.invalidResponse }

        removedRecordIDs.remove(record.id)
        let updated = normalizedRecords(records + [record])
        do {
            try saveRecords(updated)
        } catch {
            // The preflight succeeded, so this is a narrow race. Revoke the
            // new link when possible instead of leaving its deletion token
            // only in memory. If revocation also fails, keep the record visible
            // so it can still be copied or deleted from Settings this session.
            if (try? await deleteRemote(record)) != nil {
                removedRecordIDs.insert(record.id)
                throw ScreenshotShareError.localStorage
            }
        }
        records = updated
        scheduleExpiryRefresh()
        return record
    }

    func delete(_ record: ScreenshotShareRecord) async throws {
        if record.expiresAt > Date() {
            try await deleteRemote(record)
        }
        // The remote call can suspend. Reconcile against current state only
        // after the link has expired or revocation has succeeded.
        removeLocalLink(id: record.id)
    }

    private func removeLocalLink(id: String) {
        removedRecordIDs.insert(id)
        let stored = try? loadRecords()
        let remaining = normalizedRecords((stored ?? []) + records)
        records = remaining
        scheduleExpiryRefresh()

        // Never overwrite an unreadable index. A failed cleanup keeps this
        // ID hidden until refresh can reconcile the store.
        guard stored != nil else { return }
        do {
            try saveRecords(remaining)
            removedRecordIDs.remove(id)
        } catch {
            return
        }
    }

    @discardableResult
    func copy(_ url: URL) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareYQUtilitiesSource()
        return pasteboard.setString(url.absoluteString, forType: .string)
    }

    private func deleteRemote(_ record: ScreenshotShareRecord) async throws {
        let request = deletionRequest(for: record)
        let result = try? await session.data(for: request)
        // A missing link is already gone. All other failures must allow retry.
        switch (result?.1 as? HTTPURLResponse)?.statusCode {
        case 204, 404: return
        default: throw ScreenshotShareError.unavailable
        }
    }

    private func deletionRequest(for record: ScreenshotShareRecord) -> URLRequest {
        let collection = record.endpoint.appendingPathComponent("v1", isDirectory: true)
            .appendingPathComponent("screenshots", isDirectory: true)
        var request = URLRequest(url: collection.appendingPathComponent(record.id, isDirectory: false))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(record.deleteToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private var storageDirectory: URL? {
        PrivateFileStore.containerURL?
            .appendingPathComponent("TemporaryScreenshotLinks", isDirectory: true)
    }

    private func loadRecords() throws -> [ScreenshotShareRecord] {
        guard let directory = storageDirectory else { throw ScreenshotShareError.localStorage }
        let path = directory.appendingPathComponent("records.json").path
        let files = FileManager.default
        guard files.fileExists(atPath: path) else { return [] }

        // A damaged index must fail the upload preflight, even when just
        // one entry is unreadable. Replacing it would lose deletion tokens.
        guard let bytes = files.contents(atPath: path),
              let stored = try? decoder.decode([ScreenshotShareRecord].self, from: bytes)
        else { throw ScreenshotShareError.localStorage }
        return stored
    }

    private func saveRecords(_ records: [ScreenshotShareRecord]) throws {
        guard let directory = storageDirectory, PrivateFileStore.createDirectory(at: directory)
        else { throw ScreenshotShareError.localStorage }

        let index = directory.appendingPathComponent("records.json")
        let data: Data
        do {
            data = try encoder.encode(records)
        } catch {
            throw ScreenshotShareError.localStorage
        }
        guard PrivateFileStore.write(data, to: index) else { throw ScreenshotShareError.localStorage }
    }

    private func normalizedRecords(_ candidates: [ScreenshotShareRecord],
                                   now: Date = Date()) -> [ScreenshotShareRecord] {
        ScreenshotSharingSupport.activeRecords(candidates, removed: removedRecordIDs, now: now)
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
