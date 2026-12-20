// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 to separate new readings from pending restores.

import Foundation

/// What closed-lid screen dimming should do next, decided from plain values
/// so it can be tested without a display, a lid or the option ever having
/// run. `KeepAwakeManager` is the only caller and does the actual reading,
/// writing and persistence the decision implies.
enum LidDimmingSupport {
    enum Action: Equatable {
        /// Persist `save`, then dim the panel to zero.
        case dim(save: Double)
        /// Write this value back and clear whatever was persisted.
        case restore(Double)
        case none
    }

    // A sleeping panel can report zero (#370). Only save a level that can light it again.
    static func lidClosed(currentBrightness: Double?) -> Action {
        switch currentBrightness {
        case let level? where level > 0: return .dim(save: level)
        default: return .none
        }
    }

    // A persisted value is already owed, including during recovery after a restart.
    static func restoring(saved: Double?) -> Action {
        saved.map(Action.restore) ?? .none
    }
}
