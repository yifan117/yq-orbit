// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum ClipboardAutoClearDecision: Equatable { case wait, clear, noteChange }

enum ClipboardAutoClearSupport {
    static func decide(changeCount: Int, lastChangeCount: Int, lastClearedChangeCount: Int,
                       lastChangeDate: Date, now: Date, delay: TimeInterval) -> ClipboardAutoClearDecision {
        switch changeCount {
        case lastChangeCount where changeCount == lastClearedChangeCount:
            return .wait
        case lastChangeCount:
            guard delay.isFinite, delay >= 0 else { return .wait }
            let expiry = lastChangeDate.addingTimeInterval(delay)
            return now >= expiry ? .clear : .wait
        default:
            return .noteChange
        }
    }

    static func clearIsAuthorized(enqueuedGeneration: Int, currentGeneration: Int,
                                  featureIsAvailable: Bool, triggerIsEnabled: Bool) -> Bool {
        guard featureIsAvailable && triggerIsEnabled else { return false }
        return currentGeneration == enqueuedGeneration
    }
}
