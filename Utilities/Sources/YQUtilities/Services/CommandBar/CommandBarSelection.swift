// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import ApplicationServices

/// What the person had selected in the app in front when the bar opened.
///
/// This is what turns the bar from a place you go to into something that acts
/// on what you are already doing: select a link and the bar offers to clean
/// it, select a paragraph and it offers to change its case, count it or keep
/// it. Nothing is read while the bar is closed, and the text never leaves the
/// Mac or reaches disk.
enum CommandBarSelectionReader {
    /// A selection longer than this is a document, not a phrase; offering to
    /// retype it would be slower than doing it by hand.
    static let maximumLength = 20_000

    /// The selected text of whatever is in front, read through Accessibility:
    /// trimmed, and exactly as the app holds it. Blocking, so callers run it
    /// off the main thread. Empty when nothing is selected, when the app does
    /// not tell Accessibility what is selected, or when the front app is us
    /// (the field's own text is not a selection). `typesOver` is false for a
    /// web page read through a text marker range: typed letters reach the
    /// page, not the selection.
    static func readSelection() -> (text: String, exact: String, typesOver: Bool) {
        guard AXIsProcessTrusted(),
              let application = NSWorkspace.shared.frontmostApplication,
              application.bundleIdentifier != Bundle.main.bundleIdentifier,
              let value = SelectedTextReader.read(processID: application.processIdentifier)
        else { return ("", "", false) }
        return selection(value.text, fromMarkers: value.fromTextMarkers)
    }

    private static func selection(_ exact: String, fromMarkers: Bool) -> (String, String, Bool) {
        let text = exact.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only walk enough graphemes to decide if the selection fits.
        if text.index(text.startIndex, offsetBy: maximumLength + 1, limitedBy: text.endIndex) != nil {
            return ("", "", false)
        }
        return (text, exact, !fromMarkers)
    }
}
