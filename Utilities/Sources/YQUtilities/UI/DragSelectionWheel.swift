// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit

/// Lets the wheel scroll while text is being selected by dragging. AppKit's
/// selection loop asks the window only for mouse-up, drag and periodic events,
/// so a wheel turned mid-drag waited in the queue until the button came up.
/// A window hosting text routes those wheel events as they arrive; the loop's
/// next periodic event then extends the selection into the scrolled text.
/// Other drags, such as a resize handle or a slider, keep the stock behavior.
@MainActor enum DragSelectionWheel {
    /// The window whose press on text is being dispatched. A selection loop
    /// runs inside that mouse-down, so this is set for exactly its duration.
    private static weak var selecting: NSWindow?

    /// Dispatches a window's event, noting while it runs whether a press
    /// began on a text view.
    static func sendEvent(_ event: NSEvent, in window: NSWindow, send: () -> Void) {
        guard event.type == .leftMouseDown, startsOnText(event, in: window) else { return send() }
        let previous = selecting
        selecting = window
        defer { selecting = previous }
        send()
    }

    /// The next event a text selection loop asked for, after dispatching any
    /// wheel events that arrive first. Other requests pass through unchanged.
    static func nextEvent(matching mask: NSEvent.EventTypeMask, dequeue: Bool, in window: NSWindow,
                          next: (NSEvent.EventTypeMask) -> NSEvent?,
                          scroll: (NSEvent) -> Void) -> NSEvent? {
        let dispatchWheel = dequeue && selecting === window
            && mask.contains(.leftMouseDragged) && !mask.contains(.scrollWheel)
        let requested = dispatchWheel ? mask.union(.scrollWheel) : mask
        var candidate = next(requested)
        while dispatchWheel, let wheel = candidate, wheel.type == .scrollWheel {
            scroll(wheel)
            candidate = next(requested)
        }
        return candidate
    }

    private static func startsOnText(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var ancestor = content.hitTest(point)
        while let view = ancestor {
            if let text = view as? NSTextView, !text.isFieldEditor { return true }
            ancestor = view.superview
        }
        return false
    }
}
