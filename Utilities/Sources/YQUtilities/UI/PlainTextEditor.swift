// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026: refactored panel behaviour.

import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// An AppKit text view configured as a pure plain-text surface: no smart
/// quotes or dashes, no substitutions, no rich paste, with undo. SwiftUI's
/// editor cannot switch all of that off, and its TextEditor(text:selection:)
/// would cover the caret tracking below but needs macOS 15, a version past
/// this app's floor.
struct PlainTextEditor: NSViewRepresentable {
    /// Both shared with callers that overlay their own text on the editor,
    /// so a placeholder can be positioned from the same numbers as the
    /// first line rather than from literals that drift apart.
    /// `lineFragmentPadding` sits inside the inset and is set on the text
    /// container below rather than assumed, so this stays the source of
    /// the number instead of a copy of AppKit's default.
    static let defaultFontSize: CGFloat = 13
    static let lineFragmentPadding: CGFloat = 5

    /// The point size this editor draws at. Callers that overlay their own
    /// text pass the same number rather than the default, or the placeholder
    /// stops sitting on the first line as soon as the size is changed.
    var fontSize: CGFloat = PlainTextEditor.defaultFontSize

    /// Whether the keyboard is in a find bar's search field rather than in
    /// the text it searches, so Esc can put the search away before the pad.
    static func findBarHasKeyboard(in window: NSWindow?) -> Bool {
        guard let field = window?.firstResponder as? NSTextView, field.isFieldEditor,
              let control = field.delegate as? NSView else { return false }
        return sequence(first: control, next: \.superview).contains { view in
            guard let bar = (view as? NSScrollView)?.findBarView else { return false }
            return control.isDescendant(of: bar)
        }
    }

    @Binding var text: String
    /// Character offsets rather than String.Index: an index computed
    /// against one version of the text is undefined behavior to read back
    /// against another, and this binding outlives the edit that produced
    /// it. Offsets can simply be clamped by whoever reads them.
    var selectedRange: Binding<Range<Int>?>?
    /// Appearance is applied when the view is made, not on update, so
    /// these are configuration rather than state: a caller that derives
    /// one from something that changes will not see it re-applied.
    var textColor: NSColor?
    var textContainerInset: NSSize?
    /// Turns on AppKit's own find bar: the real Command-F, with its counter,
    /// its highlighting and Command-G, none of which is worth rewriting.
    var usesFindBar = false
    /// Typing the `]` of `- [` makes it `- [ ]`, the empty checkbox of a
    /// Markdown task list, so the box never needs its space typed.
    var completesTaskBoxes = false
    /// Shift-Return carries a list on: the next line opens with the same bullet,
    /// box or number. Off, it adds a line as Return does.
    var continuesLists = false
    /// Command-Return, which the caller takes for its own: the pad turns it into
    /// the formatted reading.
    var onCommandReturn: (() -> Void)?
    /// False while the editor sits under something else, as the pad's
    /// formatted reading covers it: it is then hidden, so its text cursor
    /// does not show over what is on top.
    var isActive = true
    /// Handed the text view once, for callers that need to reach it later.
    var onCreate: ((NSTextView) -> Void)?

    init(text: Binding<String>,
         fontSize: CGFloat = PlainTextEditor.defaultFontSize,
         selectedRange: Binding<Range<Int>?>? = nil,
         textColor: NSColor? = nil,
         textContainerInset: NSSize? = nil,
         usesFindBar: Bool = false,
         completesTaskBoxes: Bool = false,
         continuesLists: Bool = false,
         onCommandReturn: (() -> Void)? = nil,
         isActive: Bool = true,
         onCreate: ((NSTextView) -> Void)? = nil) {
        self._text = text
        self.fontSize = fontSize
        self.selectedRange = selectedRange
        self.textColor = textColor
        self.textContainerInset = textContainerInset
        self.usesFindBar = usesFindBar
        self.completesTaskBoxes = completesTaskBoxes
        self.continuesLists = continuesLists
        self.onCommandReturn = onCommandReturn
        self.isActive = isActive
        self.onCreate = onCreate
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.drawsBackground = false
        textView.insertionPointColor = NSColor(UtilityStyle.accent)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(UtilityStyle.peach).withAlphaComponent(0.28)]
        textView.font = .systemFont(ofSize: fontSize)
        textView.textContainer?.lineFragmentPadding = Self.lineFragmentPadding
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        if usesFindBar {
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
        }
        if let textColor {
            textView.textColor = textColor
        }
        if let textContainerInset {
            textView.textContainerInset = textContainerInset
        }
        textView.string = text
        // Delegate last: assigning .string posts a selection notification
        // synchronously, and makeNSView runs inside SwiftUI's update pass,
        // where writing state is undefined behavior.
        textView.delegate = context.coordinator
        context.coordinator.completesTaskBoxes = completesTaskBoxes
        context.coordinator.continuesLists = continuesLists
        context.coordinator.onCommandReturn = onCommandReturn
        context.coordinator.installLineMoveMonitor(for: textView)
        onCreate?(textView)
        return scroll
    }

    /// A tabbed editor reuses the same text view across documents. The owner
    /// selects the new ID before publishing its text, even for identical notes.
    static func trackDocument(in view: NSTextView, text: Published<String>.Publisher,
                              id: @escaping () -> UUID?) {
        guard let coordinator = view.delegate as? Coordinator else { return }
        // The window's undo manager can also hold edits to other fields.
        let undo = UndoManager()
        coordinator.documentUndo = undo
        var current = id()
        let observation = text.sink { [weak coordinator, weak view] next in
            let selected = id()
            guard let coordinator, let view else { return }
            func discardHistory() {
                view.breakUndoCoalescing()
                undo.removeAllActions()
            }
            guard selected != current else {
                // A hidden peer can receive external text without a redraw.
                if !coordinator.isPublishingEdit, undo.canUndo || undo.canRedo,
                   !(view.string as NSString).isEqual(to: next) {
                    discardHistory()
                }
                return
            }
            // Multiple tab changes can arrive before the next SwiftUI pass.
            // Only the first departure has a rendered viewport to save.
            if coordinator.departure == nil && !view.hasMarkedText() {
                coordinator.departure = (current, view.selectedRange(), view.visibleRect.origin)
            }
            current = selected
            coordinator.applyExternalChange {
                if view.hasMarkedText() { view.unmarkText() }
                discardHistory()
                if !view.isHiddenOrHasHiddenAncestor { view.scroll(.zero) }
                view.string = next
                guard let saved = coordinator.departure, saved.id == selected,
                      Range(saved.selection, in: next) != nil else { return }
                view.setSelectedRange(saved.selection)
                view.layoutSubtreeIfNeeded()
                view.scroll(saved.origin)
            }
        }
        // AppKit can replay a text edit without notifying the delegate,
        // particularly while the preview has the keyboard.
        let center = NotificationCenter.default
        let replay = center.publisher(for: .NSUndoManagerDidUndoChange, object: undo)
            .merge(with: center.publisher(for: .NSUndoManagerDidRedoChange, object: undo))
            .sink { [weak coordinator, weak view] _ in
                guard let view, current == id() else { return }
                coordinator?.publishEdit(in: view)
            }
        coordinator.cancelObservation = {
            observation.cancel()
            replay.cancel()
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.cancelObservation?()
        coordinator.removeLineMoveMonitor()
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        context.coordinator.departure = nil
        context.coordinator.continuesLists = continuesLists
        context.coordinator.onCommandReturn = onCommandReturn
        // Hidden, not disabled: it keeps its text and undo history, and can
        // still be cleared through, but a hidden view has no cursor rects.
        if nsView.isHidden == isActive { nsView.isHidden = !isActive }
        // Size is a preference and can change under a view that is already up,
        // so it is applied before the text guard below rather than after it.
        if textView.font?.pointSize != fontSize {
            textView.font = .systemFont(ofSize: fontSize)
        }
        guard !textView.hasMarkedText(), !context.coordinator.matches(textView.string, text) else { return }
        // Setting .string posts a selection notification, and answering it
        // here would write state from inside a view update.
        context.coordinator.applyExternalChange { textView.string = text }
        // Programmatic replaces (load, retention, restore) invalidate undo
        // entries recorded against the old storage; replaying one would
        // resurrect cleared text or throw a range exception.
        textView.undoManager?.removeAllActions()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, selectedRange: selectedRange)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let text: Binding<String>
        private let selectedRange: Binding<Range<Int>?>?
        var isApplyingExternalText = false
        fileprivate var isPublishingEdit = false
        var completesTaskBoxes = false
        var continuesLists = false
        var onCommandReturn: (() -> Void)?
        private weak var textView: NSTextView?
        private var lineMoveMonitor: Any?
        fileprivate var documentUndo: UndoManager?
        fileprivate var cancelObservation: (() -> Void)?
        fileprivate var departure: (id: UUID?, selection: NSRange, origin: NSPoint)?

        func undoManager(for view: NSTextView) -> UndoManager? { documentUndo }

        fileprivate func applyExternalChange(_ change: () -> Void) {
            let previous = isApplyingExternalText
            isApplyingExternalText = true
            defer { isApplyingExternalText = previous }
            change()
        }

        // A tracked note shares UTF-16 offsets with its Markdown preview.
        // Swift considers "é" and "e\u{301}" equal even though their ranges differ.
        fileprivate func matches(_ lhs: String, _ rhs: String) -> Bool {
            guard documentUndo != nil else { return lhs == rhs }
            return (lhs as NSString).isEqual(to: rhs)
        }

        init(text: Binding<String>, selectedRange: Binding<Range<Int>?>?) {
            self.text = text
            self.selectedRange = selectedRange
        }

        /// Option-Up/Down moves the current line (or every line a selection
        /// touches) past its neighbor, as in most code editors. AppKit has
        /// no default key binding for it, so it is caught here rather than
        /// through a selector NSTextView would otherwise never resolve.
        func installLineMoveMonitor(for textView: NSTextView) {
            self.textView = textView
            lineMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let editor = self.textView, event.window === editor.window,
                      editor.window?.firstResponder === editor, !editor.hasMarkedText() else { return event }
                let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
                switch Int(event.keyCode) {
                case kVK_Return, kVK_ANSI_KeypadEnter:
                    if flags == .shift && self.continuesLists {
                        self.continueList(in: editor)
                    } else if flags == .command, let submit = self.onCommandReturn {
                        submit()
                    } else {
                        return event
                    }
                    return nil
                case kVK_UpArrow, kVK_DownArrow:
                    guard flags == .option else { return event }
                    let up = Int(event.keyCode) == kVK_UpArrow
                    return self.moveLine(up ? .up : .down, in: editor) ? nil : event
                default: return event
                }
            }
        }

        /// Shift-Return: the next list item, or a plain line.
        private func continueList(in textView: NSTextView) {
            let edit = ScratchpadSupport.lineBreakEdit(in: textView.string, selection: textView.selectedRange())
            textView.breakUndoCoalescing()
            textView.insertText(edit.replacement, replacementRange: edit.range)
            textView.setSelectedRange(NSRange(location: edit.caret, length: 0))
            textView.scrollRangeToVisible(textView.selectedRange())
        }

        func removeLineMoveMonitor() {
            if let lineMoveMonitor {
                NSEvent.removeMonitor(lineMoveMonitor)
                self.lineMoveMonitor = nil
            }
        }

        private func moveLine(_ direction: PlainTextLineMover.Direction, in textView: NSTextView) -> Bool {
            let before = textView.selectedRange()
            guard let result = PlainTextLineMover.moving(direction, in: textView.string, selection: before)
            else { return false }
            // Extend the selected block to include the neighbour that was
            // rotated across it, retaining the original line separators.
            let input = textView.string as NSString
            let block = input.lineRange(for: before)
            let neighbour = direction == .up ? block.location - 1 : block.upperBound
            let adjacent = input.lineRange(for: NSRange(location: neighbour, length: 0))
            let span = NSUnionRange(block, adjacent)
            let replacement = (result.text as NSString).substring(with: span)
            if !matches(replacement, input.substring(with: span)) {
                guard textView.isEditable else { return false }
                textView.breakUndoCoalescing()
                // Register on either side of the TextKit transaction so
                // undo and redo each restore their own selection last.
                Self.keepSelection(before, whenUndoing: true, in: textView)
                guard textView.shouldChangeText(in: span, replacementString: replacement) else { return false }
                textView.textStorage?.replaceCharacters(in: span, with: replacement)
                textView.didChangeText()
                Self.keepSelection(result.selection, whenUndoing: false, in: textView)
            }
            textView.setSelectedRange(result.selection)
            textView.scrollRangeToVisible(result.selection)
            return true
        }

        /// Selects `selection` when the step is undone (or redone), and
        /// registers itself again each time so the pair survives any number
        /// of round trips.
        private static func keepSelection(_ selection: NSRange, whenUndoing: Bool, in textView: NSTextView) {
            textView.undoManager?.registerUndo(withTarget: textView) { textView in
                if textView.undoManager?.isUndoing == whenUndoing { textView.setSelectedRange(selection) }
                keepSelection(selection, whenUndoing: whenUndoing, in: textView)
            }
        }

        /// Typing `]` right after `- [` puts the box's space in with it. Only
        /// typing does: deleting the space leaves `[]` as it was left.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange,
                      replacementString: String?) -> Bool {
            guard completesTaskBoxes, replacementString == "]", range.length == 0,
                  !textView.hasMarkedText() else { return true }

            // AppKit reports UTF-16 offsets. Ask only for the line start so
            // a long suffix after the caret need not be traversed.
            let buffer = textView.string as NSString
            let caret = range.location
            guard (0...buffer.length).contains(caret) else { return true }
            var start = 0
            buffer.getLineStart(&start, end: nil, contentsEnd: nil, for: range)
            let prefix = buffer.substring(with: NSRange(location: start, length: caret - start))
            if ScratchpadSupport.completesEmptyTaskBox(before: prefix) {
                textView.insertText(" ]", replacementRange: range)
                return false
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            publishEdit(in: textView)
        }

        fileprivate func publishEdit(in textView: NSTextView) {
            guard !isApplyingExternalText else { return }
            let current = textView.string
            if !matches(current, text.wrappedValue) {
                isPublishingEdit = true
                text.wrappedValue = current
                isPublishingEdit = false
            }
            publishSelection(of: textView, in: current)
        }

        /// Publishes the caret only. Never writes the text binding: a caret
        /// move would then republish whatever the view currently holds,
        /// which for a caller that reloads its text out-of-band means
        /// writing stale content back over the fresh content.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingExternalText,
                  selectedRange != nil,
                  let textView = notification.object as? NSTextView else { return }
            publishSelection(of: textView, in: textView.string)
        }

        private func publishSelection(of textView: NSTextView, in current: String) {
            guard let selectedRange else { return }
            // A selection that will not convert leaves the last known caret
            // alone, since nil here would read as "caret at the end".
            guard let converted = Range(textView.selectedRange(), in: current) else { return }
            selectedRange.wrappedValue =
                current.distance(from: current.startIndex, to: converted.lowerBound)
                    ..< current.distance(from: current.startIndex, to: converted.upperBound)
        }
    }
}
