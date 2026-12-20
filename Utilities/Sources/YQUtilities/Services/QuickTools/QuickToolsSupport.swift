// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Unified grid navigation and reading order.

import AppKit
import UniformTypeIdentifiers

enum QuickToolsSupport {
    static func sampledColor(in image: CGImage, x: Int, y: Int) -> NSColor? {
        guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))
        else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: pixel)
        guard let color = bitmap.colorAt(x: 0, y: 0) else { return nil }
        // colorAt returns the pixel's components tagged as a generic color
        // space. Preserve the bitmap's profile before converting to sRGB.
        var components = [CGFloat](repeating: 0, count: color.numberOfComponents)
        color.getComponents(&components)
        guard components.count == bitmap.colorSpace.numberOfColorComponents + 1
        else { return nil }
        return NSColor(colorSpace: bitmap.colorSpace,
                       components: components,
                       count: components.count)
    }

    // MARK: - Quick launcher

    enum GridDirection {
        case up, down, left, right
    }

    /// Which way a grid fills: row by row with a fixed column count, or
    /// column by column with a fixed row count, as a rail in the island does.
    enum GridFlow: Equatable {
        case rows(columns: Int)
        case columns(rows: Int)
    }

    /// Keyboard navigation over a row-major grid: arrows move by one cell,
    /// clamped to the existing items (no wrapping, so the selection never
    /// jumps surprisingly from one edge to the other).
    static func gridIndex(after index: Int,
                          count: Int,
                          columns: Int,
                          direction: GridDirection) -> Int {
        gridIndex(after: index, count: count, flow: .rows(columns: columns), direction: direction)
    }

    static func gridIndex(after index: Int, count: Int, flow: GridFlow, direction: GridDirection) -> Int {
        guard count > 0 else { return 0 }
        // Split motion into steps within a strip and jumps to a parallel strip.
        let span: Int
        let within: Bool
        switch flow {
        case .rows(let columns):
            guard columns > 0 else { return 0 }
            span = columns
            within = direction == .left || direction == .right
        case .columns(let rows):
            span = max(1, rows)
            within = direction == .up || direction == .down
        }
        let position = min(count - 1, max(0, index))
        let forward = direction == .right || direction == .down
        let room = forward ? count - 1 - position : position
        let distance = within ? 1 : span
        guard room >= distance else { return position }
        let next = forward ? position + distance : position - distance
        return within && next / span != position / span ? position : next
    }

    /// The launcher's hidden-item set travels as a comma-joined string.
    static func hiddenIDs(from raw: String) -> Set<String> {
        Set(raw.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    static func serializeHiddenIDs(_ ids: Set<String>) -> String {
        ids.sorted().joined(separator: ",")
    }

    /// One recognized line of screen text with its normalized position
    /// (bottom-left origin, as Vision reports it).
    struct RecognizedLine {
        let text: String
        let x: Double
        let y: Double
    }

    /// Joins recognized lines in natural reading order: top to bottom, left
    /// to right within the same visual row. Empty lines are dropped.
    static func joinedRecognizedText(_ lines: [RecognizedLine],
                                     removingLineBreaks: Bool) -> String {
        let ordered = readingOrder(lines, content: \.text, x: \.x, y: \.y)
        guard removingLineBreaks else { return ordered.joined(separator: "\n") }

        var result = ""
        var previousWasTight = false
        for raw in ordered {
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let scalars = word.unicodeScalars
            if !result.isEmpty && !(previousWasTight && scalars.first.map(isTightScriptScalar) == true) {
                result.append(" ")
            }
            result += word
            previousWasTight = scalars.last.map(isTightScriptScalar) == true
        }
        return result
    }

    private static func readingOrder<Item>(_ items: [Item], content: (Item) -> String,
                                           x: (Item) -> Double, y: (Item) -> Double) -> [String] {
        // Compute the Vision baseline once per observation. Keep sub-row
        // comparisons pairwise so close observations still sort by X.
        let observations = items.compactMap { item -> (row: Double, x: Double, text: String)? in
            let value = content(item)
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ((1 - y(item)) * 50, x(item), value)
        }
        return observations.sorted { a, b in
            abs(a.row - b.row) >= 0.5 ? a.row < b.row : a.x < b.x
        }.map { $0.text }
    }

    // CJK punctuation, kana, Han. Hangul syllables and halfwidth Hangul jamo
    // stay out on purpose because Korean keeps its word spaces.
    private static func isTightScriptScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x312F,
             0x3190...0x9FFF,
             0xF900...0xFAFF,
             0xFF01...0xFF9F,
             0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    // MARK: - QR codes

    /// One decoded 2D code with its normalized position (bottom-left origin,
    /// as Vision reports it) so several codes join in reading order.
    struct DecodedBarcode {
        let payload: String
        let x: Double
        let y: Double
    }

    /// Joins decoded codes in natural reading order (top to bottom, left to
    /// right), dropping empty payloads. Several codes are newline separated.
    static func joinedBarcodePayloads(_ codes: [DecodedBarcode]) -> String {
        readingOrder(codes, content: \.payload, x: \.x, y: \.y).joined(separator: "\n")
    }

    // MARK: - Paste as plain text

    /// Whether a menu item is an app's own matching-style paste, judged by its
    /// key equivalent instead of its localized title. The universal
    /// convention is ⌥⇧⌘V; in the AX menu attributes that is command
    /// character "V" with the shift (1) and option (2) bits set and nothing
    /// else (0 alone means a plain ⌘ equivalent). ⇧⌘V and ⌃ variants are
    /// deliberately out: in several apps those are different edit commands,
    /// and pressing one would touch the document (issue #349).
    static func isMatchStyleEquivalent(commandCharacter: String?,
                                       modifierMask: UInt32?,
                                       isEnabled: Bool) -> Bool {
        let shiftAndOption: UInt32 = 1 | 2
        return commandCharacter?.uppercased() == "V"
            && modifierMask == shiftAndOption
            && isEnabled
    }

    /// The text a picture or clip copied on its own carries beside it: nothing,
    /// or one link or media file name, as a browser or a chat copies an image.
    /// Anything else, a cell's "example.com" or "2.4GHz" included, is text
    /// that came with a picture of itself and still pastes plain.
    static func isMediaTextFallback(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard !trimmed.contains(where: { $0.isWhitespace }) else { return false }
        let lowercased = trimmed.lowercased()
        if lowercased.hasPrefix("data:") || lowercased.hasPrefix("blob:")
            || (trimmed.contains("://") && URL(string: trimmed)?.scheme != nil) { return true }
        let name = trimmed as NSString
        guard !name.deletingPathExtension.isEmpty, !name.pathExtension.isEmpty,
              let type = UTType(filenameExtension: name.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .pdf)
    }

    /// The payload as a web link for the optional open action. Limited to
    /// http and https on purpose: a scanned code must never be able to launch
    /// an arbitrary URL scheme (mailto, tel, custom app schemes and so on).
    static func openableURL(from payload: String) -> URL? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }
}

/// How big the copy card may get. Short values stay small. Longer values
/// grow only until this cap, and anything past it scrolls inside the card.
enum CopiedCardLayout {
    static let maxCardWidth: CGFloat = 360
    static let maxDetailHeight: CGFloat = 84
    static let horizontalPadding: CGFloat = 28
    static let verticalPadding: CGFloat = 20
    static let titleRowHeight: CGFloat = 18
    static let spacing: CGFloat = 6
    static let openRowHeight: CGFloat = 26

    struct Measurement: Equatable {
        let cardSize: CGSize
        let contentWidth: CGFloat
        let detailHeight: CGFloat
        let scrolls: Bool
    }

    static func measure(title: String,
                        detail: String,
                        showsOpen: Bool,
                        screenWidth: CGFloat) -> Measurement {
        let cap = min(maxCardWidth, max(180, screenWidth - 48))
        let contentCap = cap - horizontalPadding
        let titleWidth = min(contentCap, measuredWidth(title, semibold: true) + 28)
        let detailWidth = min(contentCap, measuredWidth(detail, semibold: false))
        let contentWidth = min(contentCap, max(titleWidth, detailWidth, 120))
        let naturalDetailHeight = measuredHeight(detail, width: contentWidth)
        let detailHeight = min(max(naturalDetailHeight, 16), maxDetailHeight)
        let width = min(cap, contentWidth + horizontalPadding)
        var height = verticalPadding + titleRowHeight + spacing + detailHeight
        if showsOpen { height += openRowHeight }
        return Measurement(cardSize: CGSize(width: width, height: height),
                           contentWidth: contentWidth,
                           detailHeight: detailHeight,
                           scrolls: naturalDetailHeight > maxDetailHeight + 1)
    }

    private static func measuredWidth(_ text: String, semibold: Bool) -> CGFloat {
        ceil(textRect(text, semibold: semibold,
                      width: .greatestFiniteMagnitude).width)
    }

    private static func measuredHeight(_ text: String, width: CGFloat) -> CGFloat {
        ceil(textRect(text, semibold: false, width: width).height)
    }

    private static func textRect(_ text: String, semibold: Bool, width: CGFloat) -> CGRect {
        let font = NSFont.systemFont(ofSize: 12, weight: semibold ? .semibold : .regular)
        return (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font])
    }
}
