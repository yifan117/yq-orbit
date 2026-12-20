// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Track dictionary scopes and reject duplicate properties by capability.

import Foundation

/// Only the installed dictionary's playback vocabulary is accepted. Event codes
/// are data supplied by that dictionary, never inferred from an application's name.
struct NotchMusicAutomationCapabilities: Equatable {
    struct Event: Equatable { let eventClass: UInt32; let eventID: UInt32 }
    struct Position: Equatable { let code: UInt32; let integer: Bool }
    var commands: [String: Event] = [:]
    var position: Position?
    /// The player's own shuffle switch, a writable Boolean of the application.
    var shuffle: UInt32?
    /// Some players' read-only answer to whether the songs playing can be
    /// shuffled at all. Players that do not declare it always can.
    var shuffleAllowed: UInt32?

    var canToggle: Bool { commands["playpause"] != nil || (commands["play"] != nil && commands["pause"] != nil) }

    /// Starts playback rather than toggling it, unless the dictionary only
    /// declares the toggle.
    var playCommand: Event? { commands["play"] ?? commands["playpause"] }

    func event(for command: NotchPlaybackCommand, isPlaying: Bool) -> Event? {
        switch command {
        case .toggle: return commands["playpause"] ?? commands[isPlaying ? "pause" : "play"]
        case .next: return commands["next track"]
        case .previous: return commands["previous track"]
        default: return nil
        }
    }

    static func load(bundleURL: URL) -> Self? {
        guard bundleURL.isFileURL, let bundle = Bundle(url: bundleURL),
              let dictionary = scriptingDictionary(in: bundle),
              let file = try? FileHandle(forReadingFrom: dictionary) else { return nil }
        defer { try? file.close() }
        // The extra byte lets parse reject oversized files even when their prefix is valid XML.
        guard let bytes = try? file.read(upToCount: maximumBytes + 1) else { return nil }
        return parse(bytes)
    }

    private static func scriptingDictionary(in bundle: Bundle) -> URL? {
        guard let name = bundle.object(forInfoDictionaryKey: "OSAScriptingDefinition") as? String,
              (1...255).contains(name.utf8.count), !name.contains("/"), !name.contains("\\"),
              let resources = bundle.resourceURL else { return nil }
        let suffix = ".sdef"
        let stem = name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
        guard let url = bundle.url(forResource: stem, withExtension: "sdef") else { return nil }
        var relationship = FileManager.URLRelationship.other
        do {
            try FileManager.default.getRelationship(&relationship, ofDirectoryAt: resources.resolvingSymlinksInPath(),
                                                    toItemAt: url.resolvingSymlinksInPath())
            return relationship == .contains ? url : nil
        } catch {
            return nil
        }
    }

    static let maximumBytes = 256 * 1024

    static func parse(_ data: Data) -> Self? {
        guard data.count <= maximumBytes else { return nil }
        let reader = MusicDictionaryReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), reader.isDictionary,
              !reader.result.commands.isEmpty || reader.result.position != nil else { return nil }
        return reader.result
    }
}

private final class MusicDictionaryReader: NSObject, XMLParserDelegate {
    var result = NotchMusicAutomationCapabilities()
    var isDictionary = false
    private enum Scope { case root, suite, application, other }
    private enum Property: Hashable {
        case position, shuffle, allowed
        init?(_ name: String?) {
            switch name {
            case "player position": self = .position
            case "shuffling", "shuffle enabled": self = .shuffle
            case "shuffling enabled": self = .allowed
            default: return nil
            }
        }
    }

    private var stack: [Scope] = []
    private var remaining = 4096
    private var properties = Set<Property>()
    private var seenCommands = Set<String>()
    private var pending: (name: String, event: NotchMusicAutomationCapabilities.Event)?
    private let names: Set<String> = ["playpause", "play", "pause", "next track", "previous track"]

    private func code(_ value: String?) -> UInt32? {
        guard let value, value.utf8.count == 4,
              value.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        return value.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard remaining > 0, stack.count < 24, attributes.count <= 32 else { parser.abortParsing(); return }
        remaining -= 1
        var scope = Scope.other
        switch (stack.last, element) {
        case (nil, "dictionary"):
            isDictionary = true
            scope = .root
        case (.root, "suite"): scope = .suite
        case (.suite, "class") where attributes["name"] == "application",
             (.suite, "class-extension") where attributes["extends"] == "application":
            scope = .application
        case (.application, "property"): property(attributes)
        case (.suite, "command"): beginCommand(attributes)
        case (_, "parameter"), (_, "direct-parameter"):
            if attributes["optional"] != "yes" { pending = nil }
        default: break
        }
        stack.append(scope)
    }

    private func beginCommand(_ attributes: [String: String]) {
        guard let name = attributes["name"], names.contains(name) else { return }
        result.commands[name] = nil
        guard seenCommands.insert(name).inserted, let raw = attributes["code"], raw.utf8.count == 8,
              let group = code(String(raw.prefix(4))), let action = code(String(raw.suffix(4))) else { return }
        pending = (name, .init(eventClass: group, eventID: action))
    }

    private func property(_ attributes: [String: String]) {
        guard let kind = Property(attributes["name"]) else { return }
        let identifier = properties.insert(kind).inserted ? code(attributes["code"]) : nil
        let type = attributes["type"]
        let access = attributes["access"] ?? "rw"
        switch kind {
        case .position:
            result.position = nil
            if let identifier, access == "w" || access == "rw", type == "real" || type == "integer" {
                result.position = .init(code: identifier, integer: type == "integer")
            }
        case .shuffle:
            result.shuffle = access == "rw" && type == "boolean" ? identifier : nil
        case .allowed:
            result.shuffleAllowed = type == "boolean" ? identifier : nil
        }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        if element == "command", let pending {
            result.commands[pending.name] = pending.event
            self.pending = nil
        }
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { parser.abortParsing() }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { parser.abortParsing() }
}
