// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation

/// Which of the names macOS keeps for an app are worth searching by. Pure, so
/// the rule is pinned by tests instead of being rediscovered on one Mac.
enum SpotlightNamesSupport {
    /// The aliases worth indexing, out of everything Spotlight lists.
    ///
    /// Spotlight mixes junk in with the real ones, and indexing it would make
    /// short queries match the whole catalog: every bundle lists its own file
    /// name, several system apps ship untranslated `ALTERNATE_NAME_1`
    /// placeholders, and some simply repeat the name already under the icon.
    static func usableAlternateNames(_ raw: [String],
                                     displayName: String,
                                     fileName: String) -> [String] {
        let originals = [displayName, fileName, (fileName as NSString).deletingPathExtension]
        var indexed = Set(originals.map(folded))
        return raw.compactMap { value in
            let alias = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if alias.isEmpty || isPlaceholder(alias) || alias.lowercased().hasSuffix(".app") {
                return nil
            }
            return indexed.insert(folded(alias)).inserted ? alias : nil
        }
    }

    /// An alias Apple left untranslated: the key itself, shipped as the value.
    private static func isPlaceholder(_ value: String) -> Bool {
        let upper = value.uppercased()
        return upper.hasPrefix("ALTERNATE_NAME") || upper.hasPrefix("CFBUNDLE")
    }

    private static func folded(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: nil)
    }
}
