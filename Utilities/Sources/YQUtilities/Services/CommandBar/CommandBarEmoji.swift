// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for the Mac launcher refactor.
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation
import SwiftUI

/// The emoji the command bar can type at the cursor, and the words that find
/// them. Pure Foundation, so the set and its names are pinned by the tests.
enum CommandBarEmoji {
    /// One emoji as the bar offers it: the character, and the words that find
    /// it. Names come from Unicode itself, so there is no list of names to
    /// maintain and nothing to fall out of date.
    struct Emoji {
        let character: String
        let identity: String
        let name: String
        let keywords: String
    }

    /// The five skin tones variants Unicode offers, and the yellow default.
    /// Raw values are the stored preference, so they never change.
    enum SkinTone: String, CaseIterable, Identifiable {
        case none = ""
        case light
        case mediumLight
        case medium
        case mediumDark
        case dark

        var id: String { rawValue }

        /// The modifier that carries this tone, or nothing for the default.
        var modifier: Unicode.Scalar? {
            switch self {
            case .none: return nil
            case .light: return Unicode.Scalar(0x1F3FB)
            case .mediumLight: return Unicode.Scalar(0x1F3FC)
            case .medium: return Unicode.Scalar(0x1F3FD)
            case .mediumDark: return Unicode.Scalar(0x1F3FE)
            case .dark: return Unicode.Scalar(0x1F3FF)
            }
        }

        /// The same raised hand in each tone. A picker of these shows what the
        /// choice changes.
        var swatch: String { CommandBarEmoji.applying(self, to: "✋") }
    }

    /// The emoji people reach for most, in the order they are usually wanted.
    /// They lead browsing and break equally good search ties; the Unicode set
    /// below supplies the long tail without displacing these familiar rows.
    private static let popularEmojiCharacters = [
        "😀", "😃", "😄", "😁", "😆", "😅", "🤣", "😂", "🙂", "🙃", "😉", "😊",
        "😍", "🥰", "😘", "😗", "😜", "🤪", "🤔", "🤗", "🤩", "🥳", "😎", "🤓",
        "😐", "😑", "😶", "🙄", "😏", "😥", "😮", "😴", "😌", "😔", "😪", "🤤",
        "😭", "😢", "😤", "😠", "😡", "🤬", "🤯", "😳", "🥺", "😱", "😨", "😰", "💀", "☠️",
        "🙏", "👍", "👎", "👌", "🤌", "✌️", "🤞", "🤟", "🤘", "👏", "🙌", "👐",
        "💪", "🫶", "👋", "🤝", "✍️", "💅", "👀", "🧠", "🫀", "🦾", "🦿", "👣",
        "❤️", "🧡", "💛", "💚", "💙", "💜", "🖤", "🤍", "💔", "❣️", "💕", "💞",
        "🔥", "✨", "⭐️", "🌟", "💫", "⚡️", "☀️", "🌤", "☁️", "🌧", "⛈", "❄️",
        "🎉", "🎊", "🎁", "🎂", "🍰", "🍕", "🍔", "🍟", "🌮", "🍣", "🍎", "🍌",
        "☕️", "🍺", "🍻", "🥂", "🍷", "🧉", "🥤", "🍫", "🍪", "🍩", "🥐", "🧀",
        "🚀", "✈️", "🚗", "🚕", "🚲", "🛴", "🏠", "🏢", "🌍", "🌎", "🌏", "🗺",
        "💻", "🖥", "⌨️", "🖱", "📱", "⌚️", "🎧", "📷", "🔋", "💾", "🖨", "📡",
        "📁", "📂", "📄", "📌", "📎", "🔖", "🔍", "🔒", "🔓", "🔑", "🛠", "⚙️",
        "✅", "❌", "⚠️", "❓", "❗️", "💡", "🔔", "🔕", "♻️", "🆗", "🆕", "🔝",
        "🐶", "🐱", "🐭", "🐰", "🦊", "🐻", "🐼", "🐨", "🦁", "🐮", "🐷", "🐸",
        "🌱", "🌲", "🌳", "🌴", "🌵", "🌷", "🌸", "🌹", "🌺", "🌻", "🍀", "🍁",
        "⏰", "⏳", "📅", "📈", "📉", "📊", "💰", "💳", "🏆", "🥇", "🎯", "🧩",
    ]

    /// Human search terms that Unicode's formal names do not carry. Keep this
    /// deliberately compact: names cover literal searches, aliases cover the
    /// common intent words people actually type into an emoji picker.
    private static let aliases: [String: String] = [
        "😂": "haha lol roflmao laugh laughing tears funny",
        "🤣": "haha lol rofl roflmao laugh laughing funny",
        "😊": "happy smile blush",
        "🥰": "love affection hearts",
        "😘": "kiss love",
        "😎": "cool sunglasses",
        "🤔": "think thinking hmm",
        "🙄": "eyeroll whatever",
        "😭": "cry crying sad sob",
        "🥺": "please pleading puppy eyes",
        "😡": "angry mad rage",
        "🤬": "swear cursing angry",
        "🤷": "idk shrug whatever",
        "💀": "dead death dying skeleton halloween",
        "☠️": "dead death danger poison pirate",
        "🙏": "appreciate please thanks thank thx you pray prayer high five",
        "👍": "yes good approve like okay",
        "👎": "no bad disapprove dislike",
        "👌": "okay perfect good",
        "👏": "clap applause congrats congratulations",
        "🙌": "hooray celebrate praise",
        "🫶": "love heart hands",
        "👀": "look looking eyes see",
        "❤️": "love heart red",
        "💔": "heartbreak broken heart sad",
        "🔥": "fire hot lit trending",
        "✨": "sparkle sparkles magic clean",
        "🎉": "party celebrate celebration congrats congratulations",
        "✅": "check done yes complete success",
        "❌": "cross no wrong error fail",
        "⚠️": "warning caution alert",
        "💡": "idea lightbulb tip",
        "🚀": "launch ship rocket fast",
    ]

    /// Popular emoji first, followed by every single-scalar emoji in Unicode
    /// sorted by name. Resolved once, so searching the larger set does not
    /// repeat Unicode-name work on each keystroke.
    static let emoji: [Emoji] = {
        var identities = Set<String>()
        var catalogue: [Emoji] = []
        func include(_ source: String, curated: Bool) {
            let glyph = emojiPresentation(of: source)
            let base = canonicalCharacter(glyph)
            guard identities.insert(base).inserted, let name = unicodeName(of: base) else { return }
            let id = curated ? source : glyph
            catalogue.append(Emoji(character: glyph, identity: id, name: name, keywords: aliases[id] ?? ""))
        }
        for source in popularEmojiCharacters { include(source, curated: true) }
        let boundary = catalogue.endIndex
        // Stream the scalar range so only actual catalogue entries survive the scan.
        for code in UInt32(0)...0x1FAFF {
            switch code {
            case 0x23, 0x2A, 0x30...0x39, 0x1F1E6...0x1F1FF, 0x1F9B0...0x1F9B3:
                continue // Keycap bases, flag letters and hair components
            default: break
            }
            guard let scalar = Unicode.Scalar(code), scalar.properties.isEmoji,
                  !scalar.properties.isEmojiModifier else { continue }
            include(String(scalar), curated: false)
        }
        catalogue[boundary...].sort { $0.name < $1.name }
        return catalogue
    }()

    private static func emojiPresentation(of character: String) -> String {
        let scalars = character.unicodeScalars
        guard scalars.count == 1,
              let scalar = scalars.first,
              scalar.properties.isEmoji,
              !scalar.properties.isEmojiPresentation else { return character }
        return character + "\u{FE0F}"
    }

    /// Single-scalar bases can carry a tone, except the legacy family emoji:
    /// it has Emoji_Modifier_Base but no RGI skin-tone sequences. Multi-scalar
    /// sequences need placement rules of their own and are left unchanged.
    static func acceptsSkinTone(_ character: String) -> Bool {
        let base = canonicalCharacter(character).unicodeScalars
        guard base.count == 1, let scalar = base.first else { return false }
        return scalar.value != 0x1F46A && scalar.properties.isEmojiModifierBase
    }

    /// The emoji wearing a tone. The variation selector goes with it, because
    /// a modifier already means emoji presentation and the pickers on the Mac
    /// produce the sequence without it.
    static func applying(_ tone: SkinTone, to character: String) -> String {
        guard let modifier = tone.modifier, acceptsSkinTone(character) else { return character }
        return canonicalCharacter(character) + String(modifier)
    }

    /// Variation selectors change presentation, not identity. Folding them
    /// keeps a popular text-style sequence from returning once more as the
    /// equivalent bare Unicode scalar in the long tail.
    private static func canonicalCharacter(_ character: String) -> String {
        String(character.unicodeScalars.filter { $0.value != 0xFE0F && $0.value != 0xFE0E })
    }

    /// "❤️" becomes "heavy black heart". Foundation exposes the Unicode name
    /// table, so the words that find an emoji cost nothing to ship.
    private static func unicodeName(of character: String) -> String? {
        // Skin tone and variation selectors carry names of their own that
        // would only add noise.
        let stripped = canonicalCharacter(character)
        guard let raw = stripped.applyingTransform(StringTransform("Any-Name"), reverse: false)
        else { return nil }
        // The transform yields "\N{HEAVY BLACK HEART}" per scalar.
        var words: [String] = []
        for field in raw.components(separatedBy: "\\N{").dropFirst() {
            let name = field.prefix { $0 != "}" }
            if !name.isEmpty && !name.hasPrefix("ZERO WIDTH") { words.append(String(name)) }
        }
        return words.isEmpty ? nil : words.joined(separator: " ").lowercased()
    }
}

/// One tile of the emoji grid, as big as the person wants their emoji.
/// Raw values are the stored preference, so they never change.
enum CommandBarEmojiTileSize: String, CaseIterable, Identifiable {
    case small
    case medium
    case large

    var id: String { rawValue }

    /// The glyph size inside a tile. The medium step matches the feel of the
    /// launchers people know.
    var glyphSize: CGFloat {
        switch self {
        case .small: return 20
        case .medium: return 28
        case .large: return 38
        }
    }

    /// The tile's own width, glyph plus caption plus breathing room. The grid
    /// derives its cell size from this, so a chip never splits mid-render.
    var tileSize: CGFloat {
        switch self {
        case .small: return 70
        case .medium: return 92
        case .large: return 122
        }
    }

    /// How a stored preference reads back. Anything unknown is the default,
    /// because a tile size is a look and a wrong spelling must not blank it.
    static func resolved(raw: String?) -> CommandBarEmojiTileSize {
        CommandBarEmojiTileSize(rawValue: raw ?? "") ?? .medium
    }

    /// Columns the viewport can hold after the grid's side insets. The width
    /// is the scroll view's offered width, including any legacy scroller inset.
    static func columns(availableWidth: CGFloat,
                        tileSize: CommandBarEmojiTileSize,
                        horizontalPadding: CGFloat = 32,
                        spacing: CGFloat = 6) -> Int {
        let contentWidth = max(0, availableWidth - horizontalPadding)
        return max(1, Int((contentWidth + spacing) / (tileSize.tileSize + spacing)))
    }

    /// Ideal grid height, including inter-row spacing and its vertical inset.
    /// The view caps this at the list ceiling and lets the rest scroll.
    static func contentHeight(itemCount: Int,
                              columns: Int,
                              tileHeight: CGFloat,
                              rowSpacing: CGFloat = 8,
                              verticalPadding: CGFloat = 16,
                              headerHeight: CGFloat = 0) -> CGFloat {
        guard itemCount > 0, columns > 0 else { return 0 }
        let gaps = (itemCount - 1) / columns
        let tiles = CGFloat(gaps + 1) * tileHeight
        return tiles + CGFloat(gaps) * rowSpacing + verticalPadding + headerHeight
    }

    /// Where one grid step lands, pure so the tests can pin it. Rows sit in
    /// reading order; `columns` is what the view reports. A walk off the top
    /// or the bottom stops at the edge, and a vertical move into a last row
    /// that ends early holds the column instead of sliding to its end.
    static func gridTarget(from at: Int, dx: Int, dy: Int, columns: Int, count: Int) -> Int {
        guard columns > 0, count > 0 else { return at }
        let (row, column) = at.quotientAndRemainder(dividingBy: columns)
        let target = at + dx + dy * columns
        switch (dx, dy) {
        case (0, let step) where step != 0:
            let destination = row + step
            if destination < 0 { return 0 }
            if destination > (count - 1) / columns { return count - 1 }
            // A short final row has no cell below some columns.
            return target < count ? target : at
        case (let step, 0) where step != 0:
            return (0..<columns).contains(column + step) && target < count ? target : at
        default:
            return min(count - 1, max(0, target))
        }
    }
}

/// A vertical press, decided once so the arrow keys and ⌃N / ⌃P cannot drift
/// apart.
enum CommandBarVerticalStep: Equatable {
    case actions(Int)
    case grid(Int)
    case list(Int)
}

/// A modified horizontal arrow belongs to the field when it has text. With an
/// empty field it still walks the grid, including while the grid's hotkey
/// modifiers are being released.
enum CommandBarEmojiGridNavigation {
    static func consumesHorizontalArrow(gridIsNavigable: Bool,
                                       modifiersPresent: Bool,
                                       queryIsEmpty: Bool) -> Bool {
        gridIsNavigable && (!modifiersPresent || queryIsEmpty)
    }

    /// What one vertical press means where the bar is now. The arrow keys and
    /// their ⌃N / ⌃P twins ask this one question, so a pair the footer presents
    /// together cannot move by different amounts. In the grid a step is a whole
    /// row, as its columns are laid out; in the list it is the next row; the
    /// actions list keeps paging its own way.
    static func verticalStep(direction: Int, gridIsNavigable: Bool,
                             modeIsActions: Bool) -> CommandBarVerticalStep {
        if modeIsActions { return .actions(direction) }
        if gridIsNavigable { return .grid(direction) }
        return .list(direction)
    }
}

/// The key a tile offers: ⌘1…⌘9 while Command is held, or the combination the
/// person gave this emoji. The list has always taught both; the grid keeps the
/// lesson on the tile instead of dropping it with the row.
enum CommandBarEmojiTileHint {
    static func text(index: Int, commandIsHeld: Bool, shortcut: String?) -> String? {
        if commandIsHeld, (0..<9).contains(index) { return "⌘\(index + 1)" }
        return shortcut
    }
}
