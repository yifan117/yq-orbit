// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Validate Finder requests and partition built-in and custom menu entries.

import Foundation
import CoreFoundation

enum FinderNewFileKind: String, CaseIterable, Codable {
    case text = "txt", markdown = "md", json
    case word = "docx", excel = "xlsx", powerpoint = "pptx"
    case pages, numbers, keynote = "key"

    static let defaultKinds: [Self] = [.text, .markdown, .word, .excel, .powerpoint]
    static let defaultSelection = defaultKinds.map(\.rawValue).joined(separator: ",")

    static func selection(_ raw: String?) -> [Self] {
        let enabled = Set((raw ?? defaultSelection).split(separator: ",").map(String.init))
        return allCases.filter { enabled.contains($0.rawValue) }
    }

    var usesTemplate: Bool { self != .text && self != .markdown && self != .json }

    var symbol: String {
        switch self {
        case .text, .markdown: return "doc.text"
        case .json: return "curlybraces"
        case .word, .pages: return "doc.richtext"
        case .excel, .numbers: return "tablecells"
        case .powerpoint, .keynote: return "rectangle.on.rectangle"
        }
    }

    func name(_ strings: FinderNewFileStrings) -> String {
        let name: String
        switch self {
        case .text: name = strings.text
        case .markdown: name = "Markdown"
        case .json: name = "JSON"
        case .word: name = "Word"
        case .excel: name = "Excel"
        case .powerpoint: name = "PowerPoint"
        case .pages: name = "Pages"
        case .numbers: name = "Numbers"
        case .keynote: name = "Keynote"
        }
        return name
    }

    func title(_ strings: FinderNewFileStrings) -> String {
        "\(name(strings)) (.\(rawValue))"
    }

    /// Stable identifiers are independent of the order of allCases.
    var itemID: UUID {
        let number: Int
        switch self {
        case .text: number = 1
        case .markdown: number = 2
        case .json: number = 3
        case .word: number = 4
        case .excel: number = 5
        case .powerpoint: number = 6
        case .pages: number = 7
        case .numbers: number = 8
        case .keynote: number = 9
        }
        return UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", number))!
    }
}

/// User-editable definitions live only in the host's preferences. The menu
/// snapshot contains a separate, minimal projection with no template data.
struct FinderNewFileItem: Codable, Identifiable, Equatable {
    struct Template: Codable, Equatable {
        let id: UUID
        let name: String
    }

    var id = UUID()
    var title = ""
    var filename = "Untitled"
    var suffix = ""
    var template: Template?
    var builtIn: FinderNewFileKind?
    // Optional for decoding custom entries from the previous settings format.
    var enabled: Bool?
    var useBuiltInContent: Bool?

    var isEnabled: Bool { enabled ?? true }
    var canDelete: Bool { builtIn == nil }
    var hasBuiltInContent: Bool { template == nil && builtIn != nil && (useBuiltInContent ?? true) }
    var symbol: String { FinderNewFileKind(rawValue: suffix.lowercased())?.symbol ?? "doc" }

    func displayName(_ strings: FinderNewFileStrings) -> String {
        title.isEmpty ? (builtIn?.name(strings) ?? "") : title
    }

    func menuTitle(_ strings: FinderNewFileStrings) -> String {
        displayName(strings) + (suffix.isEmpty ? "" : " (.\(suffix))")
    }

    static let maximum = 32
    static let maximumTemplateBytes = 64 * 1024 * 1024

    var normalized: Self? {
        let whitespace = CharacterSet.whitespacesAndNewlines
        let label = title.trimmingCharacters(in: whitespace)
        guard builtIn != nil || !label.isEmpty, label.utf8.count <= 120,
              !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        if let template, !(1...1024).contains(template.name.utf8.count) { return nil }

        let base = filename.trimmingCharacters(in: whitespace)
        let trimmed = suffix.trimmingCharacters(in: whitespace)
        let ext = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        guard !base.isEmpty, !ext.hasPrefix(".") else { return nil }
        for component in [base, ext] {
            guard !component.hasSuffix("."), !component.contains("/"), !component.contains(":"),
                  !component.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        }
        let result = Self(id: builtIn?.itemID ?? id, title: label, filename: base, suffix: ext,
                          template: template, builtIn: builtIn, enabled: enabled,
                          useBuiltInContent: useBuiltInContent)
        return result.outputName.utf8.count <= 220 ? result : nil
    }

    var outputName: String { filename + (suffix.isEmpty ? "" : "." + suffix) }

    func menuItem(_ strings: FinderNewFileStrings) -> FinderNewFileMenuItem {
        FinderNewFileMenuItem(id: id, title: menuTitle(strings), symbol: symbol)
    }

    private static func decoded(_ raw: String) -> [Self]? {
        guard raw.utf8.count <= 256 * 1024,
              let items = try? JSONDecoder().decode([Self].self, from: Data(raw.utf8)) else { return nil }
        return items.compactMap(\.normalized)
    }

    static func defaults(_ selection: String?) -> [Self] {
        let selected = Set(FinderNewFileKind.selection(selection))
        return FinderNewFileKind.allCases.map {
            Self(id: $0.itemID, suffix: $0.rawValue, builtIn: $0, enabled: selected.contains($0),
                 useBuiltInContent: true)
        }
    }

    /// A single ordered list is authoritative. The previous selection and
    /// custom-list preferences are read only for migration.
    static func items(_ raw: String, legacySelection: String? = nil,
                      legacyCustom: String = "[]") -> [Self] {
        let stock = defaults(legacySelection)
        let reserved = Set(stock.map(\.id))
        var missing = reserved
        var custom = Set<UUID>()
        let candidates = decoded(raw) ?? (stock + (decoded(legacyCustom) ?? []).filter(\.canDelete))
        let accepted = candidates.filter { item in
            if item.builtIn != nil { return missing.remove(item.id) != nil }
            return custom.count < maximum && !reserved.contains(item.id) && custom.insert(item.id).inserted
        }
        return accepted + stock.filter { missing.contains($0.id) }
    }

    /// Match the panel editor's directional move: dropping onto a row
    /// below the source inserts after that row, and vice versa.
    static func reordered(_ items: [Self], moving source: UUID, to target: UUID) -> [Self] {
        guard source != target,
              let from = items.firstIndex(where: { $0.id == source }),
              let to = items.firstIndex(where: { $0.id == target }) else { return items }
        var updated = items
        let moved = updated.remove(at: from)
        updated.insert(moved, at: to)
        return updated
    }

    static func encode(_ items: [Self]) -> String {
        guard let data = try? JSONEncoder().encode(items) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}

struct FinderNewFileMenuItem: Codable, Equatable {
    let id: UUID
    let title: String
    let symbol: String
}

struct FinderNewFileSnapshot: Codable {
    let enabled: Bool
    let language: String
    let entries: [FinderNewFileMenuItem]
}

/// A short-lived request identifies an item and either supplies Finder's
/// directory or explicitly asks the host to present a folder chooser.
/// The older built-in kind field is accepted only for wire compatibility.
/// The host separately authenticates the system-provided Apple event sender.
struct FinderNewFileRequest: Codable, Equatable {
    let id: UUID
    let kind: FinderNewFileKind?
    let customID: UUID?
    let directory: URL?
    private let chooseDirectory: Bool?
    let createdAt: Date

    init(kind: FinderNewFileKind, directory: URL, id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.customID = nil
        self.directory = directory
        self.chooseDirectory = nil
        self.createdAt = createdAt
    }

    init(customID: UUID, directory: URL, id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.kind = nil
        self.customID = customID
        self.directory = directory
        self.chooseDirectory = nil
        self.createdAt = createdAt
    }

    init(choosingDirectoryFor customID: UUID, id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.kind = nil
        self.customID = customID
        self.directory = nil
        self.chooseDirectory = true
        self.createdAt = createdAt
    }

    static let maximumAge: TimeInterval = 60
    static let maximumPayloadBytes = 16_384

    static func isLocalDirectoryURL(_ url: URL) -> Bool {
        guard url.isFileURL, url.query == nil, url.fragment == nil, url.user == nil,
              url.password == nil, url.port == nil else { return false }
        switch url.host {
        case nil, "", "localhost":
            let path = url.path
            return path.hasPrefix("/") && path.utf8.count <= 8_192 && !path.contains("\0")
        default: return false
        }
    }

    func isValid(now: Date = Date()) -> Bool {
        guard (-2...Self.maximumAge).contains(now.timeIntervalSince(createdAt)) else { return false }
        switch (kind, customID, directory, chooseDirectory) {
        case (.some, nil, let url?, nil), (nil, .some, let url?, nil): return Self.isLocalDirectoryURL(url)
        case (nil, .some, nil, true): return true
        default: return false
        }
    }

    static var scheme: String {
        #if YQUTILITIES_DEVELOPMENT
        return "yqutilities-dev-new-file"
        #else
        return "yqutilities-new-file"
        #endif
    }

    var url: URL? {
        guard isValid(), let data = try? JSONEncoder().encode(self),
              data.count <= Self.maximumPayloadBytes else { return nil }
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "create"
        parts.queryItems = [URLQueryItem(name: "request", value: data.base64EncodedString())]
        guard let url = parts.url, url.absoluteString.utf8.count <= 32_768 else { return nil }
        return url
    }

    static func decode(_ url: URL, now: Date = Date()) -> Self? {
        guard url.absoluteString.utf8.count <= 32_768,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == scheme, parts.host == "create", parts.path.isEmpty,
              parts.fragment == nil, parts.user == nil, parts.password == nil, parts.port == nil,
              let fields = parts.queryItems, fields.count == 1, let field = fields.first,
              field.name == "request", let encoded = field.value else { return nil }
        return decodePayload(encoded, now: now)
    }

    private static func decodePayload(_ encoded: String, now: Date) -> Self? {
        guard let bytes = Data(base64Encoded: encoded), bytes.count <= maximumPayloadBytes,
              let value = try? JSONDecoder().decode(Self.self, from: bytes) else { return nil }
        return value.isValid(now: now) ? value : nil
    }

}

/// Presentation preferences only. This domain is readable by the sandboxed
/// extension but never grants the authority to write a file.
/// Interpret the documented PlugInKit election markers for our exact identifier.
enum FinderNewFileExtensionElection {
    static func ensureIgnored(identifier: String,
                              run: ([String]) -> (status: Int32, output: String)) -> Bool {
        for attempt in 0...1 {
            let state = run(["-m", "-Av", "-i", identifier])
            guard state.status == 0 else { return false }
            if isIgnored(state.output, identifier: identifier) { return true }
            if attempt == 0, run(["-e", "ignore", "-i", identifier]).status != 0 { return false }
        }
        return false
    }

    static func isIgnored(_ output: String, identifier: String) -> Bool {
        var emptyListing = true
        var ignored = false
        let prefix = identifier + "("
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty && line != "(0 plug-ins)" && line != "(no matches)" { emptyListing = false }
            guard line.hasPrefix(prefix) || line.dropFirst().trimmingCharacters(in: .whitespaces).hasPrefix(prefix)
            else { continue }
            if line.hasPrefix("-") { ignored = true }
            else if !line.hasPrefix("=") { return false }
        }
        return ignored || emptyListing
    }
}

enum FinderNewFileExchange {
    private static var menuDomain: CFString {
        #if YQUTILITIES_DEVELOPMENT
        return "com.yqsoftware.utilities.dev.finder-new-file-menu" as CFString
        #else
        return "com.yqsoftware.utilities.finder-new-file-menu" as CFString
        #endif
    }

    private static let snapshotKey = "snapshot" as CFString

    static func publish(_ snapshot: FinderNewFileSnapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        CFPreferencesSetValue(snapshotKey, data as CFData, menuDomain,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(menuDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Remove only this variant's shared presentation data on full uninstall.
    static func removeSnapshot() {
        CFPreferencesSetValue(snapshotKey, nil, menuDomain,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        if !CFPreferencesSynchronize(menuDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) {
            NSLog("YQUtilities Finder menu preferences could not be removed")
        }
    }

    static func snapshot() -> FinderNewFileSnapshot? {
        CFPreferencesSynchronize(menuDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let data = CFPreferencesCopyValue(snapshotKey, menuDomain,
                                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data,
              data.count <= 32_768 else { return nil }
        return try? JSONDecoder().decode(FinderNewFileSnapshot.self, from: data)
    }
}

/// Bounded in-memory replay protection, used on the main thread after sender
/// authentication. Never evict a still-valid ID to make room for a new request.
struct FinderNewFileReplayGuard {
    private var seen: [UUID: Date] = [:]

    mutating func accept(_ request: FinderNewFileRequest, now: Date = Date()) -> Bool {
        guard request.isValid(now: now) else { return false }
        seen = seen.filter { $0.value >= now }
        guard seen[request.id] == nil, seen.count < 1_024 else { return false }
        seen[request.id] = request.createdAt.addingTimeInterval(FinderNewFileRequest.maximumAge)
        return true
    }
}
