// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Reworked tab recovery, Markdown grouping and UTF-16 editing.

import Foundation

/// How long each scratchpad keeps text that nobody edits. The check runs only
/// when the panel opens, against the stored edit dates, so the feature needs
/// no timer at all.
enum ScratchpadRetention: String, CaseIterable {
    case never
    case day
    case week
    case month

    /// Seconds the text may sit unedited before it clears; nil keeps forever.
    var maxIdleInterval: TimeInterval? {
        switch self {
        case .never: return nil
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        }
    }

    /// Corrupt or unknown stored values fall back to keeping the text.
    static func sanitized(_ rawValue: String?) -> ScratchpadRetention {
        guard let rawValue,
              let retention = ScratchpadRetention(rawValue: rawValue) else {
            return .never
        }
        return retention
    }
}

struct ScratchpadMarkdownBlock: Equatable {
    enum Kind: Equatable {
        case paragraph
        case heading(Int)
        case unorderedListItem(depth: Int)
        /// A `- [ ]` or `- [x]` item; `box` is the UTF-16 offset of its `[`
        /// in the text, so a click edits the very box it was drawn from.
        case taskListItem(depth: Int, checked: Bool, box: Int)
        case orderedListItem(ordinal: Int, depth: Int)
        case quote(depth: Int)
        case code
        case thematicBreak
    }

    let kind: Kind
    let containerID: Int?
    let text: AttributedString
    /// The quotes around a list item, which its reading keeps ahead of its
    /// marker; a quote's own paragraphs carry their depth in `kind`.
    var quoteDepth = 0
}

struct ScratchpadPad: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var text: String
    var modifiedAt: Date?

    // The store skips equal documents. Even with the same timestamp, a
    // different spelling of the same characters can move a task's NSRange.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.modifiedAt == rhs.modifiedAt
            && (lhs.text as NSString).isEqual(to: rhs.text)
    }
}

/// The whole scratchpad state travels as one small document. Stable ids keep
/// selection independent from names, while array order is the tab order.
struct ScratchpadDocument: Codable, Equatable {
    /// Keeps the tab strip and Settings backup deliberately small without
    /// imposing a limit on the text inside any pad.
    static let maximumPadCount = 12
    static let maximumNameLength = 40

    var pads: [ScratchpadPad]
    var selectedID: UUID

    static func initial(defaultName: String,
                        id: UUID = UUID(),
                        text: String = "",
                        modifiedAt: Date? = nil) -> ScratchpadDocument {
        let name = ScratchpadSupport.nextPadName(defaultName: defaultName, existingNames: [])
        let pad = ScratchpadPad(id: id,
                                name: name,
                                text: text,
                                modifiedAt: text.isEmpty ? nil : modifiedAt)
        return ScratchpadDocument(pads: [pad], selectedID: pad.id)
    }

    static func decoded(_ data: Data?, defaultName: String) -> ScratchpadDocument? {
        guard let data,
              let decoded = try? JSONDecoder().decode(ScratchpadDocument.self, from: data)
        else { return nil }
        return decoded.sanitized(defaultName: defaultName)
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    func sanitized(defaultName: String) -> ScratchpadDocument {
        var result = ScratchpadDocument(pads: [], selectedID: selectedID)
        var accepted = Set<UUID>()
        for var pad in pads.prefix(Self.maximumPadCount) {
            guard accepted.insert(pad.id).inserted else { continue }
            pad.name = ScratchpadSupport.sanitizedPadName(pad.name)
            if pad.name.isEmpty {
                pad.name = ScratchpadSupport.nextPadName(defaultName: defaultName,
                                                         existingNames: result.pads.map(\.name))
            }
            if pad.text.isEmpty { pad.modifiedAt = nil }
            result.pads.append(pad)
        }
        guard let first = result.pads.first else { return .initial(defaultName: defaultName) }
        if !accepted.contains(selectedID) { result.selectedID = first.id }
        return result
    }

    func addingPad(defaultName: String, id: UUID = UUID()) -> ScratchpadDocument? {
        guard pads.count < Self.maximumPadCount else { return nil }
        let name = ScratchpadSupport.nextPadName(defaultName: defaultName, existingNames: pads.map(\.name))
        let empty = ScratchpadPad(id: id, name: name, text: "", modifiedAt: nil)
        return Self(pads: pads + [empty], selectedID: id)
    }

    func selecting(_ id: UUID) -> ScratchpadDocument? {
        pads.contains { $0.id == id } ? Self(pads: pads, selectedID: id) : nil
    }

    private func editingPad(_ id: UUID, change: (inout Self, Int) -> Void) -> Self? {
        guard let position = pads.firstIndex(where: { $0.id == id }) else { return nil }
        var updated = self
        change(&updated, position)
        return updated
    }

    func renaming(_ id: UUID, to proposedName: String) -> ScratchpadDocument? {
        let title = ScratchpadSupport.sanitizedPadName(proposedName)
        guard !title.isEmpty else { return nil }
        return editingPad(id) { $0.pads[$1].name = title }
    }

    func removing(_ id: UUID) -> ScratchpadDocument? {
        guard pads.count > 1 else { return nil }
        return editingPad(id) { document, position in
            if id == selectedID {
                let neighbour = position + 1 == pads.count ? position - 1 : position + 1
                document.selectedID = pads[neighbour].id
            }
            document.pads.remove(at: position)
        }
    }

    mutating func updateSelectedText(_ text: String, modifiedAt: Date) {
        guard let index = pads.firstIndex(where: { $0.id == selectedID }),
              !(pads[index].text as NSString).isEqual(to: text) else { return }
        pads[index].text = text
        pads[index].modifiedAt = text.isEmpty ? nil : modifiedAt
    }

    mutating func applyRetention(_ retention: ScratchpadRetention, now: Date) {
        for index in pads.indices where ScratchpadSupport.shouldClear(
            lastEdited: pads[index].modifiedAt, now: now, retention: retention
        ) {
            pads[index].text = ""
            pads[index].modifiedAt = nil
        }
    }
}

/// What the keyboard means while the pad has focus. Tabs mirror the browser:
/// Command-T opens one and Command-W closes one, or hides the pad when only the
/// last tab remains. Command-F is the system's own find, which the text view
/// already knows how to run, and Command-G and Shift-Command-G step through
/// its matches, since no menu in the app carries them. One table, so both
/// pads answer the same keys. `commandOnly` is Command without Control or
/// Option; Shift is its own flag because only G takes it.
enum ScratchpadFocusedShortcut {
    enum Action: Equatable {
        case createPad
        case closeSelectedPad
        case hidePad
        case find
        case findNext
        case findPrevious
    }

    static func action(charactersIgnoringModifiers: String?,
                       commandOnly: Bool,
                       shift: Bool = false,
                       canCreatePad: Bool,
                       canClosePad: Bool) -> Action? {
        guard commandOnly, let key = charactersIgnoringModifiers?.lowercased() else { return nil }
        if shift { return key == "g" ? .findPrevious : nil }
        switch key {
        case "t" where canCreatePad: return .createPad
        case "w": return canClosePad ? .closeSelectedPad : .hidePad
        case "f": return .find
        case "g": return .findNext
        default: return nil
        }
    }
}

enum ScratchpadSupport {
    /// The fill sits over the existing material: zero preserves the familiar
    /// frosted pad, while one fully covers what is behind the window.
    static let backgroundOpacityRange: ClosedRange<Double> = 0...1

    /// The size the whole pad draws at, for anyone who finds the editor's own
    /// 13 small to live in. It is a preference rather than a mark: plain text cannot carry a
    /// point size, so one selection cannot differ from another, and the heading
    /// levels are the format's own way of making words bigger. They step up
    /// from whatever this is set to. Untouched, the pad keeps the 13 it drew
    /// at before there was a choice.
    static let defaultTextSize: Double = 13
    static let textSizeRange: ClosedRange<Double> = 10...22

    static func sanitizedTextSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultTextSize }
        return min(max(value.rounded(), textSizeRange.lowerBound), textSizeRange.upperBound)
    }

    static func sanitizedBackgroundOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return backgroundOpacityRange.upperBound }
        return min(max(value, backgroundOpacityRange.lowerBound), backgroundOpacityRange.upperBound)
    }

    static func dismissesOnOutsideClick(isPinned: Bool, exportModalActive: Bool) -> Bool {
        !isPinned && !exportModalActive
    }

    /// Rendering is on demand and never changes the stored plain text. Native
    /// presentation intents keep headings, lists and quotes semantic without a
    /// second Markdown parser or any work while the preview is closed.
    static func markdownPreview(_ text: String) -> [ScratchpadMarkdownBlock] {
        guard !text.isEmpty else { return [] }
        // Source positions say where each task's box sits in the text. They
        // leave the blocks once read, so the reading never carries them.
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible,
            appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: text, options: options),
              !parsed.runs.isEmpty else {
            return [.init(kind: .paragraph, containerID: nil, text: AttributedString(text))]
        }

        // Runs in the same block can have different inline styles. Slice the
        // original once per block so every run keeps its source location.
        let starts = lineStarts(in: text)
        var blocks = [ScratchpadMarkdownBlock]()
        let runs = parsed.runs
        var cursor = runs.startIndex
        while cursor != runs.endIndex {
            let first = runs[cursor]
            let components = first.presentationIntent?.components ?? []
            let identity = components.first?.identity ?? 0
            repeat {
                runs.formIndex(after: &cursor)
            } while cursor != runs.endIndex && (runs[cursor].presentationIntent?.components.first?.identity ?? 0) == identity

            let end = cursor == runs.endIndex ? parsed.endIndex : runs[cursor].range.lowerBound
            var span = AttributedString(parsed[first.range.lowerBound..<end])
            let style = markdownBlockPresentation(components)
            if style.kind == .code {
                while span.characters.last?.isNewline == true { span.characters.removeLast() }
            }
            let block = ScratchpadMarkdownBlock(kind: style.kind, containerID: style.containerID,
                                                text: span, quoteDepth: style.quoteDepth)
            blocks.append(withTask(block, in: text, lineStarts: starts))
        }
        return blocks
    }

    /// The checkbox opening a list item's text: `[ ]`, `[x]` or `[X]`, and
    /// the bare `[]` that is easy to type, followed by a space or the end.
    private static func taskMarker(in text: String) -> (checked: Bool, length: Int)? {
        for token in ["[]", "[ ]", "[x]", "[X]"] where text.hasPrefix(token) {
            let separator = text.dropFirst(token.count).first
            guard separator == nil || separator == " " || separator == "\t" else { return nil }
            return (token.lowercased() == "[x]", token.count)
        }
        return nil
    }

    /// Turns a list item that opens with a checkbox into a task that knows
    /// where its box is in `source`: the parser's own position of the item's
    /// first run, so the reading and a click can never disagree about which
    /// line a box belongs to. Source positions leave the block here.
    private static func withTask(_ block: ScratchpadMarkdownBlock, in source: String,
                                 lineStarts: [String.Index]) -> ScratchpadMarkdownBlock {
        var display = block.text
        display.markdownSourcePosition = nil
        func rendered(_ kind: ScratchpadMarkdownBlock.Kind) -> ScratchpadMarkdownBlock {
            .init(kind: kind, containerID: block.containerID, text: display, quoteDepth: block.quoteDepth)
        }
        guard case .unorderedListItem(let depth) = block.kind,
              let marker = taskMarker(in: String(display.characters.prefix(4))),
              let offset = sourceBox(for: block.text, in: source, starts: lineStarts),
              let original = taskBox(at: offset, in: source),
              original.checked == marker.checked, original.length == marker.length else {
            return rendered(block.kind)
        }

        let characters = display.characters
        let separator = characters.index(characters.startIndex, offsetBy: marker.length)
        var end = separator
        if separator != characters.endIndex, [" ", "\t"].contains(characters[separator]) {
            end = characters.index(after: separator)
        }
        display.removeSubrange(characters.startIndex..<end)
        return rendered(.taskListItem(depth: depth, checked: original.checked, box: offset))
    }

    private static func sourceBox(for item: AttributedString, in source: String, starts: [String.Index]) -> Int? {
        // Code, emphasis and links can display literal boxes without being tasks.
        guard let run = item.runs.first, run.inlinePresentationIntent == nil, run.link == nil,
              let position = run.markdownSourcePosition else { return nil }
        // Foundation reports one-based UTF-8 columns. Resolve them against
        // the source before making the UTF-16 range used by AppKit.
        let row = position.startLine - 1
        let column = position.startColumn - 1
        guard starts.indices.contains(row), column >= 0,
              let start = source.utf8.index(starts[row], offsetBy: column, limitedBy: source.endIndex) else {
            return nil
        }
        // Lazy continuation lines and NULs can shift the reported location.
        // Check the literal part before the first escape, entity or NUL.
        let rendered = String(item[run.range].characters)
        let raw = source[start...].prefix(rendered.count)
        let literal = raw.prefix { $0 != "\\" && $0 != "&" && $0 != "\u{0}" }
        return rendered.hasPrefix(literal) ? NSRange(start..<start, in: source).location : nil
    }

    /// Where each line of `text` starts, ending lines at \n, \r\n and a lone
    /// \r, as the Markdown parser does.
    private static func lineStarts(in text: String) -> [String.Index] {
        // Swift treats a CRLF pair as a single Character.
        var offsets = [text.startIndex]
        for i in text.indices {
            switch text[i] {
            case "\r", "\n", "\r\n": offsets.append(text.index(after: i))
            default: break
            }
        }
        return offsets
    }

    /// The box whose `[` sits at UTF-16 offset `box` of `text`: `[ ]`, `[x]`,
    /// `[X]` or the bare `[]`, or nil when no box starts there.
    private static func taskBox(at box: Int, in text: String) -> (checked: Bool, length: Int)? {
        let units = text as NSString
        guard box >= 0, units.length - box >= 2, units.character(at: box) == 91 else { return nil }
        let middle = units.character(at: box + 1)
        if middle == 93 { return (false, 2) }
        guard units.length - box >= 3, units.character(at: box + 2) == 93 else { return nil }
        switch middle {
        case 32: return (false, 3)
        case 88, 120: return (true, 3)
        default: return nil
        }
    }

    static let taskScheme = "yqutilities-task"

    /// The edit that checks or unchecks the box whose `[` sits at UTF-16
    /// offset `box`, or nil when the text holds no box there any more.
    static func taskToggleEdit(box: Int, in text: String) -> (range: NSRange, replacement: String)? {
        guard let current = taskBox(at: box, in: text) else { return nil }
        if current.length == 2 { return (NSRange(location: box + 1, length: 0), "x") }
        return (NSRange(location: box + 1, length: 1), current.checked ? " " : "x")
    }

    private static let listMarker = try? NSRegularExpression(
        pattern: #"^([ \t]*(?:>[ \t]*)*)([-*+]|\d+[.)])([ \t]+)(\[[ xX]?\](?:[ \t]+|$))?"#)

    /// What Shift-Return does with the caret at `caret`: in a list item it
    /// opens the next one, with the same marker, a fresh unchecked box for a
    /// task and the next number for a numbered item; on an empty item it ends
    /// the list instead; anywhere else it is a plain line break. `range` is
    /// what is replaced and `caret` the offset after the edit.
    static func lineBreakEdit(in text: String, selection: NSRange) -> (range: NSRange, replacement: String, caret: Int) {
        let plain = (range: selection, replacement: "\n", caret: selection.location + 1)
        let whole = text as NSString
        guard selection.length == 0, selection.location <= whole.length, let listMarker else { return plain }
        let line = whole.lineRange(for: selection)
        var end = NSMaxRange(line)
        while end > line.location, [10, 13].contains(whole.character(at: end - 1)) { end -= 1 }
        let content = NSRange(location: line.location, length: end - line.location)
        let value = whole.substring(with: content)
        guard let match = listMarker.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)),
              selection.location - line.location >= match.range.length else { return plain }

        let source = value as NSString
        if selection.location == end,
           source.substring(from: match.range.length).trimmingCharacters(in: .whitespaces).isEmpty {
            return (content, "", line.location)
        }

        // Reuse the matched leader exactly, replacing only the counter and task.
        let bullet = match.range(at: 2)
        var leader = source.substring(to: NSMaxRange(match.range(at: 3)))
        let counter = source.substring(with: bullet).dropLast()
        if let number = Int(counter), number < Int.max {
            let digits = NSRange(location: bullet.location, length: bullet.length - 1)
            leader = (leader as NSString).replacingCharacters(in: digits, with: String(number + 1))
        }
        if match.range(at: 4).location != NSNotFound { leader += "[ ] " }
        return (selection, "\n" + leader, selection.location + 1 + leader.utf16.count)
    }

    /// Whether `before`, the text of a line up to the caret, ends with the
    /// `[` of a list item's checkbox, so that a `]` typed next closes an
    /// empty box: `- [`, `  * [`, `> - [`.
    static func completesEmptyTaskBox(before: String) -> Bool {
        guard before.hasSuffix("["), let marker = taskLine else { return false }
        let box = before + " ]"
        return marker.firstMatch(in: box, range: NSRange(box.startIndex..., in: box)) != nil
    }

    private static let taskLine = try? NSRegularExpression(pattern: #"^[\s>]*[-*+][ \t]+\[( |x|X)?\]([ \t]|$)"#)

    private static func markdownBlockPresentation(
        _ components: [PresentationIntent.IntentType]
    ) -> (kind: ScratchpadMarkdownBlock.Kind, containerID: Int?, quoteDepth: Int) {
        // Walk from the outer container towards the text. Each inner
        // list supersedes the previous list style and freezes its quote depth.
        var outer: Int?
        var quotes = 0
        var lists = 0
        var enclosingQuotes = 0
        var numbered = false
        var ordinal: Int?
        var special: ScratchpadMarkdownBlock.Kind?
        for component in components.reversed() {
            switch component.kind {
            case .header(let level): special = .heading(level)
            case .codeBlock: special = .code
            case .thematicBreak: special = .thematicBreak
            case .blockQuote:
                quotes += 1
                outer = outer ?? component.identity
            case .listItem(let number):
                ordinal = ordinal ?? number
            case .orderedList, .unorderedList:
                lists += 1
                outer = outer ?? component.identity
                enclosingQuotes = quotes
                ordinal = nil
                if case .orderedList = component.kind { numbered = true } else { numbered = false }
            default: continue
            }
        }
        if let special { return (special, nil, 0) }
        guard lists > 0 else {
            return (quotes == 0 ? .paragraph : .quote(depth: quotes), outer, 0)
        }
        let style: ScratchpadMarkdownBlock.Kind = numbered
            ? .orderedListItem(ordinal: ordinal ?? 1, depth: lists)
            : .unorderedListItem(depth: lists)
        return (style, outer, enclosingQuotes)
    }

    static func sanitizedPadName(_ name: String) -> String {
        let words = name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return String(words.joined(separator: " ").prefix(ScratchpadDocument.maximumNameLength))
    }

    static func nextPadName(defaultName: String, existingNames: [String]) -> String {
        let base = sanitizedPadName(defaultName)
        let safeBase = base.isEmpty ? "Scratchpad" : base
        var reserved = Set(existingNames)
        if reserved.contains(safeBase) { reserved.insert(safeBase + " 1") }
        let available = (1...ScratchpadDocument.maximumPadCount).first { !reserved.contains("\(safeBase) \($0)") }
        return "\(safeBase) \(available ?? (existingNames.count + 1))"
    }

    static func requiresCloseConfirmation(_ pad: ScratchpadPad) -> Bool {
        !pad.text.isEmpty
    }

    /// Whether the saved text expired: it only clears when a retention period
    /// is chosen and the last edit is older than that period. No saved text
    /// (or a clock that moved backwards) never clears.
    static func shouldClear(lastEdited: Date?, now: Date, retention: ScratchpadRetention) -> Bool {
        guard let limit = retention.maxIdleInterval, let lastEdited else { return false }
        let idle = now.timeIntervalSince(lastEdited)
        return idle > limit
    }

    /// Suggested name for the exported file, like "Scratchpad 2026-07-17.txt".
    static func exportFileName(title: String, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let safeTitle = sanitizedPadName(title)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return "\(safeTitle) \(formatter.string(from: date)).txt"
    }
}

/// A mark the formatting toolbar can apply. Each one is written as the
/// Markdown a user would have typed by hand, so the pad stays plain text and
/// the preview parser needs nothing new to understand it.
enum ScratchpadMark: String, CaseIterable {
    case bold, italic, strikethrough, heading, bullet
    case numbered, quote, code, link

    /// Inline marks wrap the selection.
    var wrap: String? {
        switch self {
        case .bold: return "**"
        case .italic: return "*"
        case .strikethrough: return "~~"
        case .code: return "`"
        case .heading, .bullet, .numbered, .quote, .link: return nil
        }
    }

    /// Line marks prefix every line the selection touches, and clicking steps
    /// along this list before coming back off. A bullet is only on or off, but
    /// a heading has levels, and the preview draws each at its own size, so the
    /// button walks down them rather than stranding everyone on the largest.
    var lineCycle: [String] {
        switch self {
        case .heading: return ["# ", "## ", "### "]
        case .bullet: return ["- "]
        case .numbered: return ["1. "]
        case .quote: return ["> "]
        case .bold, .italic, .strikethrough, .code, .link: return []
        }
    }

    /// Ordered items are numbered as they are written, so the prefix a line
    /// ends up with is not the prefix the line after it gets.
    var isNumbered: Bool { self == .numbered }

    /// A letter drawn in place of the symbol, where one says the thing better.
    var glyph: String? { self == .heading ? "H" : nil }

    var symbol: String {
        switch self {
        case .bold: return "bold"
        case .italic: return "italic"
        case .strikethrough: return "strikethrough"
        // Never reached while `glyph` answers for headings, and kept honest in
        // case it stops: every symbol for this reads as font size, which is a
        // different thing, and not one plain Markdown can say.
        case .heading: return "textformat.size"
        case .bullet: return "list.bullet"
        case .numbered: return "list.number"
        case .quote: return "text.quote"
        case .code: return "chevron.left.slash.chevron.right"
        case .link: return "link"
        }
    }
}

/// One replacement, ready for the text view: what to swap out, what to put
/// there, and where the selection belongs afterwards.
struct ScratchpadMarkEdit: Equatable {
    /// Both ranges are in UTF-16 units, the same units NSTextView selections
    /// use, so nothing has to be converted on the way in or out.
    let range: NSRange
    let replacement: String
    let selection: NSRange
}

extension ScratchpadSupport {
    /// Every mark toggles: applying one to text that already carries it takes
    /// it back off, so a second click on the same button undoes the first.
    static func edit(applying mark: ScratchpadMark,
                     to text: String,
                     selection: NSRange) -> ScratchpadMarkEdit {
        let source = text as NSString
        let start = max(0, min(source.length, selection.location))
        let range = NSRange(location: start, length: max(0, min(source.length - start, selection.length)))
        if mark == .link { return linkEdit(in: source, selection: range) }
        guard let token = mark.wrap else { return linePrefixEdit(mark: mark, in: source, selection: range) }

        // Inspect individual UTF-16 units, including partial surrogate
        // selections that a character-based search cannot round-trip.
        func ink(_ offset: Int) -> Bool {
            guard let scalar = UnicodeScalar(source.character(at: offset)) else { return true }
            return !CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        let offsets = start..<NSMaxRange(range)
        var words = range
        if let first = offsets.first(where: ink), let last = offsets.last(where: ink) {
            words = NSRange(location: first, length: last - first + 1)
        }
        return inlineEdit(wrap: token, in: source, selection: words)
    }

    /// What a link needs next is the address, so it goes in as a placeholder
    /// that arrives selected: the first keystroke after the click replaces it.
    /// Asking for the address up front would need a dialog the pad has no room
    /// for, and would stop anyone pasting a link they have not copied yet.
    static let linkPlaceholder = "url"

    private static func linkEdit(in ns: NSString, selection: NSRange) -> ScratchpadMarkEdit {
        guard let existing = enclosingLink(in: ns, selection: selection) else {
            let prefix = "[" + ns.substring(with: selection) + "]("
            let address = NSRange(location: selection.location + prefix.utf16.count, length: linkPlaceholder.utf16.count)
            return .init(range: selection, replacement: prefix + linkPlaceholder + ")", selection: address)
        }
        guard !existing.isImage else {
            return .init(range: selection, replacement: ns.substring(with: selection), selection: selection)
        }
        let label = ns.substring(with: existing.label)
        let words = NSRange(location: existing.whole.location, length: label.utf16.count)
        return .init(range: existing.whole, replacement: label, selection: words)
    }

    /// The link the selection sits in, with the range of its words. A caret has
    /// to be strictly inside one: resting it against either edge is where
    /// someone is about to write a new link, not undo the one behind them.
    private static func enclosingLink(in ns: NSString,
                                      selection: NSRange) -> (whole: NSRange, label: NSRange, isImage: Bool)? {
        // Pair the two delimiter families independently, including nested
        // pairs in malformed input. The earliest enclosing label wins.
        var square = [Int]()
        var round = [Int]()
        var pairs = [Int: Int]()
        var images = Set<Int>()
        var escaped = false
        for index in 0..<ns.length {
            if escaped {
                escaped = false
                continue
            }
            switch ns.character(at: index) {
            case 92: escaped = true
            case 33: images.insert(index + 1)
            case 91: square.append(index)
            case 40: round.append(index)
            case 93:
                if let open = square.popLast() { pairs[open] = index }
            case 41:
                if let open = round.popLast() { pairs[open] = index }
            default: continue
            }
        }
        let margin = selection.length == 0 ? 1 : 0
        let limit = selection.location - margin
        guard limit >= 0 else { return nil }
        for open in 0...limit where ns.character(at: open) == 91 {
            guard let close = pairs[open], close + 1 < ns.length,
                  ns.character(at: close + 1) == 40, let end = pairs[close + 1],
                  NSMaxRange(selection) + margin <= end + 1 else { continue }
            let label = NSRange(location: open + 1, length: close - open - 1)
            return (NSRange(location: open, length: end - open + 1), label, images.contains(open))
        }
        return nil
    }

    private static func inlineEdit(wrap: String,
                                   in ns: NSString,
                                   selection: NSRange) -> ScratchpadMarkEdit {
        let selected = ns.substring(with: selection)
        let width = wrap.utf16.count
        let italic = wrap == "*"
        func unmark(_ whole: NSRange, _ inner: String, single: Bool) -> ScratchpadMarkEdit {
            if !italic || (single && inner.contains("*") && !inner.contains("**")) {
                return existingInlineEdit(wrap: wrap, inner: inner, whole: whole, selection: selection)
            }
            if inner.contains("***") {
                return .init(range: whole, replacement: ns.substring(with: whole), selection: selection)
            }
            return .init(range: whole, replacement: inner,
                         selection: NSRange(location: whole.location, length: inner.utf16.count))
        }

        // Italic only owns a star on each side when both runs are odd.
        if selected.hasPrefix(wrap), selected.hasSuffix(wrap) {
            let left = italic ? selected.prefix { $0 == "*" }.count : width
            let right = italic ? selected.reversed().prefix { $0 == "*" }.count : width
            if selected.count >= left + right, !italic || (left % 2 == 1 && right % 2 == 1) {
                let body = String(selected.dropFirst(width).dropLast(width))
                return unmark(selection, body, single: left == 1 && right == 1)
            }
        }

        let start = selection.location
        let end = NSMaxRange(selection)
        if start >= width, end + width <= ns.length,
           ns.substring(with: NSRange(location: start - width, length: width)) == wrap,
           ns.substring(with: NSRange(location: end, length: width)) == wrap {
            let left = italic ? (0..<start).reversed().prefix { ns.character(at: $0) == 42 }.count : width
            let right = italic ? (end..<ns.length).prefix { ns.character(at: $0) == 42 }.count : width
            if !italic || (left % 2 == 1 && right % 2 == 1) {
                let whole = NSRange(location: start - width, length: selection.length + 2 * width)
                return unmark(whole, selected, single: left == 1 && right == 1)
            }
        }
        return .init(range: selection, replacement: wrap + selected + wrap,
                     selection: NSRange(location: start + width, length: selection.length))
    }

    /// Adjacent marked spans are not one wrapper. Joining their content under
    /// one pair gives the whole selection the mark; the next click removes it.
    /// Leave ambiguous or escaped delimiters alone rather than break the text.
    private static func existingInlineEdit(wrap: String, inner: String,
                                           whole: NSRange, selection: NSRange) -> ScratchpadMarkEdit {
        func replacing(_ text: String, wrapper: String) -> ScratchpadMarkEdit {
            let words = NSRange(location: whole.location + wrapper.utf16.count, length: text.utf16.count)
            return .init(range: whole, replacement: wrapper + text + wrapper, selection: words)
        }
        let segments = inner.components(separatedBy: wrap)
        guard segments.count > 1 else { return replacing(inner, wrapper: "") }
        let conflicting = wrap == "`"
            ? inner.hasPrefix(wrap) || inner.hasSuffix(wrap)
            : inner.contains("`") || inner.contains("](")
        if segments.count.isMultiple(of: 2) || conflicting || inner.contains("\\" + wrap) {
            return .init(range: whole, replacement: wrap + inner + wrap, selection: selection)
        }
        return replacing(segments.joined(), wrapper: wrap)
    }

    private struct MarkLine {
        let indent: String
        let content: String

        init(_ original: String) {
            let whitespace = original.prefix { $0 == " " || $0 == "\t" }
            indent = String(whitespace)
            content = String(original[whitespace.endIndex...])
        }

        func step(for mark: ScratchpadMark) -> Int? {
            if mark.isNumbered { return numberedPrefix(of: content) == nil ? nil : 0 }
            return mark.lineCycle.firstIndex { content.hasPrefix($0) }
        }
    }

    private static func linePrefixEdit(mark: ScratchpadMark,
                                       in ns: NSString,
                                       selection: NSRange) -> ScratchpadMarkEdit {
        let affected = ns.lineRange(for: selection)
        let original = ns.substring(with: affected)
        let terminated = original.hasSuffix("\n")
        let body = terminated ? String(original.dropLast()) : original
        let lines = body.components(separatedBy: "\n").map(MarkLine.init)

        // Advance only when every written line shares the same step.
        let written = lines.filter { !$0.content.isEmpty }
        var step = 0
        if let current = written.first?.step(for: mark),
           written.dropFirst().allSatisfy({ $0.step(for: mark) == current }) {
            step = current + 1
        }
        let cycle = mark.lineCycle
        let prefix = cycle.indices.contains(step) ? cycle[step] : ""
        var number = 1
        var output = ""
        var firstChange = 0
        for (i, line) in lines.enumerated() {
            if i > 0 { output += "\n" }
            output += line.indent
            if lines.count == 1 || !line.content.isEmpty {
                if mark.isNumbered && !prefix.isEmpty {
                    output += "\(number). "
                    number += 1
                } else {
                    output += prefix
                }
                output += strippingLineMark(from: line.content)
            }
            if i == 0 {
                firstChange = output.utf16.count - line.indent.utf16.count - line.content.utf16.count
            }
        }
        if terminated { output += "\n" }
        let lower = max(affected.location, selection.location + firstChange)
        let upper = NSMaxRange(selection) + output.utf16.count - original.utf16.count
        return .init(range: affected, replacement: output,
                     selection: NSRange(location: lower, length: max(0, upper - lower)))
    }

    /// A line already carrying a line mark has it replaced rather than
    /// stacked, whichever mark it was: a heading cannot grow into "# ## text",
    /// and asking a bullet for a heading gives a heading, not "# - text".
    private static func strippingLineMark(from line: String) -> String {
        let hashes = line.prefix(while: { $0 == "#" })
        if !hashes.isEmpty, hashes.count <= 6, line.dropFirst(hashes.count).hasPrefix(" ") {
            return String(line.dropFirst(hashes.count + 1))
        }
        if let first = line.first, "-*+>".contains(first), line.dropFirst().hasPrefix(" ") {
            return String(line.dropFirst(2))
        }
        if let numbered = numberedPrefix(of: line) {
            return String(line.dropFirst(numbered.count))
        }
        return line
    }

    /// "12. " and the like, however many digits the list has run to.
    private static func numberedPrefix(of line: String) -> String? {
        let digits = line.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return String(line.prefix(digits.count + 2))
    }
}
