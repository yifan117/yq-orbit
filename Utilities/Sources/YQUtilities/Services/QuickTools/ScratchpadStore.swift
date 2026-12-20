// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separated document selection from migration cleanup.

import Foundation

/// A failed read must never authorize a later autosave or migration cleanup.
struct ScratchpadStore {
    let directoryURL: URL?
    let defaults: UserDefaults
    private(set) var lastSavedDocument: ScratchpadDocument?
    private var canSave = false

    init(directoryURL: URL?, defaults: UserDefaults) {
        self.directoryURL = directoryURL
        self.defaults = defaults
    }

    mutating func load(defaultName: String,
                       retention: ScratchpadRetention,
                       now: Date) throws -> ScratchpadDocument {
        canSave = false
        lastSavedDocument = nil
        guard let directoryURL else { throw CocoaError(.fileReadUnknown) }
        let storedData = try Self.readIfPresent(at: directoryURL.appendingPathComponent("Scratchpad.json"))
        let preference = defaults.object(forKey: DefaultsKey.scratchpadDocument)
        let source = try Self.readDocument(in: directoryURL, storedData: storedData,
                                           preference: preference, defaultName: defaultName)
        if source.fromDisk { lastSavedDocument = source.document }

        var result = source.document.sanitized(defaultName: defaultName)
        result.applyRetention(retention, now: now)
        canSave = true
        guard save(result) else { return result }
        if preference != nil { defaults.removeObject(forKey: DefaultsKey.scratchpadDocument) }
        if let file = source.legacyFile { try? FileManager.default.removeItem(at: file) }
        return result
    }

    private struct Source {
        let document: ScratchpadDocument
        var fromDisk = false
        var legacyFile: URL?
    }

    private static func readDocument(in root: URL, storedData: Data?,
                                     preference: Any?, defaultName: String) throws -> Source {
        // Never fall through to an older copy after a decoding failure.
        let decoder = JSONDecoder()
        if let json = storedData {
            return Source(document: try decoder.decode(ScratchpadDocument.self, from: json), fromDisk: true)
        }
        if let preference {
            guard let json = preference as? Data else { throw CocoaError(.fileReadCorruptFile) }
            return Source(document: try decoder.decode(ScratchpadDocument.self, from: json))
        }
        let file = root.appendingPathComponent("Scratchpad.txt")
        guard let bytes = try readIfPresent(at: file) else {
            return Source(document: .initial(defaultName: defaultName))
        }
        guard let text = String(data: bytes, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let modified = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        return Source(document: .initial(defaultName: defaultName, text: text, modifiedAt: modified),
                      legacyFile: file)
    }

    @discardableResult
    mutating func save(_ document: ScratchpadDocument) -> Bool {
        guard canSave else { return false }
        guard lastSavedDocument != document else { return true }
        guard let directoryURL, let data = document.encoded(),
              Self.writeVerified(data, in: directoryURL) else { return false }
        lastSavedDocument = document
        return true
    }

    // Migration may discard the legacy copy only after reading back the new one.
    private static func writeVerified(_ data: Data, in directory: URL) -> Bool {
        let file = directory.appendingPathComponent("Scratchpad.json")
        guard PrivateFileStore.createDirectory(at: directory),
              PrivateFileStore.write(data, to: file) else { return false }
        return (try? Data(contentsOf: file)) == data
    }

    private static func readIfPresent(at url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}
