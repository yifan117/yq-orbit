// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Index envelopes with a bounded scanner and parse decimal fields in place.

import Darwin
import Foundation

/// Indexes just one JSON object's fields. Strings and nested payloads are
/// skipped in place; only explicitly requested small fields are decoded.
/// A nested tool result can never supply an envelope's type or agentId.
struct AgentLogObject {
    private let data: Data
    private let fields: [String: Range<Int>]

    init?(_ data: Data, range: Range<Int>? = nil, firstArrayElement: Bool = false) {
        let range = range ?? 0..<data.count
        guard range.lowerBound >= 0, range.upperBound <= data.count else { return nil }
        let fields = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [String: Range<Int>]? in
            var scan = Scanner(bytes: raw.bindMemory(to: UInt8.self), index: range.lowerBound, end: range.upperBound)
            if firstArrayElement && !scan.take(UInt8(ascii: "[")) { return nil }
            guard scan.take(UInt8(ascii: "{")) else { return nil }
            var index: [String: Range<Int>] = [:]
            if scan.next != UInt8(ascii: "}") {
                repeat {
                    guard scan.next == UInt8(ascii: "\"") else { return nil }
                    let start = scan.index
                    guard scan.skipString(), scan.index - start <= 256,
                          let name = Self.string(data, range: start..<scan.index),
                          index[name] == nil, scan.take(UInt8(ascii: ":")), scan.next != nil else { return nil }
                    let offset = scan.index
                    guard scan.skipField() else { return nil }
                    index[name] = offset..<scan.index
                } while scan.take(UInt8(ascii: ","))
            }
            guard scan.take(UInt8(ascii: "}")) else { return nil }
            let trailer = scan.next
            if firstArrayElement {
                return trailer == UInt8(ascii: ",") || trailer == UInt8(ascii: "]") ? index : nil
            }
            return trailer == nil ? index : nil
        }
        guard let fields else { return nil }
        self.data = data
        self.fields = fields
    }

    /// Exists only inside withUnsafeBytes. Offsets stay relative to the original line.
    private struct Scanner {
        let bytes: UnsafeBufferPointer<UInt8>
        var index: Int
        let end: Int

        var next: UInt8? {
            mutating get {
                while index < end {
                    switch bytes[index] {
                    case 9, 10, 13, 32: index += 1
                    default: return bytes[index]
                    }
                }
                return nil
            }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard next == byte else { return false }
            index += 1
            return true
        }

        mutating func skipString() -> Bool {
            guard index < end, bytes[index] == UInt8(ascii: "\""), let base = bytes.baseAddress else { return false }
            index += 1
            while index < end {
                guard let hit = memchr(base + index, Int32(UInt8(ascii: "\"")), end - index) else { return false }
                let quote = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                var cursor = quote
                var escaped = false
                while cursor > index && bytes[cursor - 1] == UInt8(ascii: "\\") {
                    cursor -= 1
                    escaped.toggle()
                }
                index = quote + 1
                if !escaped { return true }
            }
            return false
        }

        mutating func skipField() -> Bool {
            switch bytes[index] {
            case UInt8(ascii: "\""): return skipString()
            case UInt8(ascii: "["), UInt8(ascii: "{"): return skipContainer(remaining: 128)
            default:
                let start = index
                while index < end {
                    switch bytes[index] {
                    case 9, 10, 13, 32, UInt8(ascii: ","), UInt8(ascii: "}"): return index > start
                    default: index += 1
                    }
                }
                return false
            }
        }

        // Validate balanced delimiters without constructing the contents of a tool result.
        mutating func skipContainer(remaining: Int) -> Bool {
            guard remaining > 0 else { return false }
            let closing = bytes[index] == UInt8(ascii: "[") ? UInt8(ascii: "]") : UInt8(ascii: "}")
            index += 1
            while index < end {
                switch bytes[index] {
                case UInt8(ascii: "\""):
                    if !skipString() { return false }
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    if !skipContainer(remaining: remaining - 1) { return false }
                case UInt8(ascii: "]"), UInt8(ascii: "}"):
                    index += 1
                    return bytes[index - 1] == closing
                default: index += 1
                }
            }
            return false
        }
    }

    func value(_ key: String) -> Any? {
        guard let range = fields[key] else { return nil }
        if data[range.lowerBound] == UInt8(ascii: "\"") { return Self.string(data, range: range) }
        return try? JSONSerialization.jsonObject(with: data.subdata(in: range), options: .fragmentsAllowed)
    }

    func string(_ key: String) -> String? {
        fields[key].flatMap { Self.string(data, range: $0) }
    }

    /// Do not decode an oversized or nested value as response metadata.
    func string(_ key: String, maxBytes: Int) -> String? {
        guard let range = fields[key], range.count <= maxBytes + 2 else { return nil }
        return Self.string(data, range: range)
    }

    func unsignedInteger(_ key: String) -> Int? {
        guard let range = fields[key], range.count <= 15 else { return nil }
        var result = 0
        for byte in data[range] {
            guard (48...57).contains(byte) else { return nil }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }

    private static func string(_ data: Data, range: Range<Int>) -> String? {
        guard range.count >= 2, data[range.lowerBound] == 0x22, data[range.upperBound - 1] == 0x22 else { return nil }
        let contents = (range.lowerBound + 1)..<(range.upperBound - 1)
        if !data[contents].contains(0x5C) { return String(decoding: data[contents], as: UTF8.self) }
        return (try? JSONSerialization.jsonObject(with: data.subdata(in: range), options: .fragmentsAllowed)) as? String
    }

    func object(_ key: String) -> AgentLogObject? {
        fields[key].flatMap { AgentLogObject(data, range: $0) }
    }

    func firstObject(inArray key: String) -> AgentLogObject? {
        fields[key].flatMap { AgentLogObject(data, range: $0, firstArrayElement: true) }
    }

    /// The first bytes of a string in its on-disk JSON encoding. This lets a
    /// reader inspect a short metadata tag without decoding the message body.
    func stringPrefix(_ key: String, maxBytes: Int) -> Data? {
        guard let range = fields[key], range.count >= 2, data[range.lowerBound] == 0x22, maxBytes >= 0 else { return nil }
        let start = range.lowerBound + 1
        return data[start..<(start + min(maxBytes, range.count - 2))]
    }

    func hasItems(_ key: String) -> Bool {
        guard let range = fields[key], data[range.lowerBound] == 0x5B else { return false }
        return data[(range.lowerBound + 1)..<range.upperBound]
            .first(where: { ![9, 10, 13, 32].contains($0) }) != 0x5D
    }
}
