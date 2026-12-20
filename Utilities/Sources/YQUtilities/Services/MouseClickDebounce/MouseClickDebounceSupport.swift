// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Track each button as idle, delivered or suppressed.

import CoreGraphics
import Foundation

struct MouseClickDebounceConfig {
    let enabled: Bool
    let windowMilliseconds: Int
}

enum MouseClickDebounceEvent: Equatable {
    case down
    case dragged
    case up
}

struct MouseClickDebounceInput: Equatable {
    let button: Int64
    let event: MouseClickDebounceEvent

    /// Primary, secondary and middle clicks only. Extra buttons keep their
    /// existing navigation, shortcut and gesture ownership untouched.
    static func resolve(type: CGEventType, buttonNumber: Int64) -> MouseClickDebounceInput? {
        switch type {
        case .leftMouseDown: return MouseClickDebounceInput(button: 0, event: .down)
        case .leftMouseDragged: return MouseClickDebounceInput(button: 0, event: .dragged)
        case .leftMouseUp: return MouseClickDebounceInput(button: 0, event: .up)
        case .rightMouseDown: return MouseClickDebounceInput(button: 1, event: .down)
        case .rightMouseDragged: return MouseClickDebounceInput(button: 1, event: .dragged)
        case .rightMouseUp: return MouseClickDebounceInput(button: 1, event: .up)
        case .otherMouseDown where buttonNumber == 2:
            return MouseClickDebounceInput(button: 2, event: .down)
        case .otherMouseDragged where buttonNumber == 2:
            return MouseClickDebounceInput(button: 2, event: .dragged)
        case .otherMouseUp where buttonNumber == 2:
            return MouseClickDebounceInput(button: 2, event: .up)
        default: return nil
        }
    }
}

/// Conservative switch-bounce filtering with exact Down/Up ownership.
///
/// A healthy click passes through immediately. After its accepted Up, a new
/// Down inside the short filter window is suppressed together with its own Up.
/// The Up of an accepted Down is never suppressed, so resetting the state or
/// stopping the tap cannot leave a button held in the target app.
struct MouseClickDebounceState {
    private enum Press {
        case idle
        case delivered
        case suppressed
    }

    private struct Button {
        var press = Press.idle
        var releasedAt: UInt64?
        var timestamp: UInt64 = 0

        mutating func consume(_ event: MouseClickDebounceEvent, at now: UInt64, milliseconds: Int) -> Bool {
            if now < timestamp { self = Button() }
            timestamp = now
            switch (event, press) {
            case (.down, .idle):
                let interval = UInt64(max(milliseconds, 0)) * 1_000_000
                let bounced = releasedAt.map { now - $0 < interval } ?? false
                press = bounced ? .suppressed : .delivered
                return bounced
            case (.down, _):
                // A repeated packet never changes who owns the eventual Up.
                return true
            case (.dragged, _):
                return press == .suppressed
            case (.up, _):
                defer { press = .idle }
                if press == .delivered { releasedAt = now }
                return press == .suppressed
            }
        }
    }

    // Only primary, secondary and middle can enter this filter.
    private var buttons = Array(repeating: Button(), count: 3)

    mutating func reset() {
        self = Self()
    }

    mutating func shouldSuppress(button: Int64,
                                 event: MouseClickDebounceEvent,
                                 timestampNanoseconds: UInt64,
                                 config: MouseClickDebounceConfig) -> Bool {
        guard (0...2).contains(button) else { return false }
        let index = Int(button)
        guard config.enabled else {
            buttons[index] = Button()
            return false
        }
        return buttons[index].consume(event, at: timestampNanoseconds, milliseconds: config.windowMilliseconds)
    }
}
