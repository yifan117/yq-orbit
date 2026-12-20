// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import LinkPresentation

enum URLCleanerLinkMetadata {
    static let pasteboardType = NSPasteboard.PasteboardType("com.apple.linkpresentation.metadata")

    enum Rewrite {
        case preserved(Data)
        case discard
        case incompatible
    }

    /// Safari can put a rich preview beside a copied link. Keep its title and
    /// pictures, but clean both navigation addresses so a rich paste cannot
    /// restore tracking. The archive layout belongs to LinkPresentation.
    static func rewrite(_ data: Data?, matching text: String, rules: URLCleaning.Rules) -> Rewrite {
        guard let preview = decode(data) else { return .discard }
        let expected = address(text.trimmingCharacters(in: .whitespacesAndNewlines))
        // Stage both edits before changing the archive. Redirects can use
        // different rules and only one of the two addresses needs to match.
        let fields: [ReferenceWritableKeyPath<LPLinkMetadata, URL?>] = [\.originalURL, \.url]
        let sources = fields.map { preview[keyPath: $0]?.absoluteString }
        guard sources.contains(where: { $0.map(address) == expected }) else { return .incompatible }
        var destinations = [URL?]()
        for source in sources {
            guard let source else {
                destinations.append(nil)
                continue
            }
            guard let cleaned = URLCleaning.clean(source, rules: rules),
                  let target = URL(string: cleaned.url) else { return .incompatible }
            destinations.append(target)
        }
        for (field, target) in zip(fields, destinations) { preview[keyPath: field] = target }
        guard let archive = try? NSKeyedArchiver.archivedData(withRootObject: preview, requiringSecureCoding: true)
        else { return .discard }
        return .preserved(archive)
    }

    private static func decode(_ bytes: Data?) -> LPLinkMetadata? {
        guard let bytes, bytes.count <= 2 * 1024 * 1024,
              let reader = try? NSKeyedUnarchiver(forReadingFrom: bytes) else { return nil }
        reader.requiresSecureCoding = true
        reader.decodingFailurePolicy = .setErrorAndReturn
        let preview = reader.decodeObject(of: LPLinkMetadata.self, forKey: NSKeyedArchiveRootObjectKey)
        reader.finishDecoding()
        return reader.error == nil ? preview : nil
    }

    /// Compare link destinations without ignoring case in paths or queries.
    /// Browsers encode Unicode and add a slash for an empty path.
    static func address(_ string: String) -> String {
        guard let url = URL(string: string),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return string }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        if components.path.isEmpty { components.path = "/" }
        return components.string ?? string
    }
}
