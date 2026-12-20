// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

/// Owned exclusively by the serial pasteboard queue. Each event observes
/// the result of earlier clears even if the UI has yet to process them.
final class ClipboardCleanup {
    enum Event {
        case poll(TimeInterval)
        case system
    }

    private var sample: (revision: Int, date: Date)?
    private var emptied: Int?

    func process(
        _ event: Event, now: Date, read: () -> Int, erase: () -> Int, authorized: () -> Bool
    ) -> Int? {
        guard authorized() else { return nil }
        let observed = read()
        guard authorized() else { return nil }
        if case .poll(let delay) = event {
            guard let prior = sample else {
                sample = (observed, now)
                return nil
            }
            let action = ClipboardAutoClearSupport.decide(
                changeCount: observed, lastChangeCount: prior.revision,
                lastClearedChangeCount: emptied ?? -1, lastChangeDate: prior.date,
                now: now, delay: delay
            )
            switch action {
            case .noteChange:
                sample = (observed, now)
                return nil
            case .wait: return nil
            case .clear: break
            }
        }
        // Recheck both the item and permission after a potentially slow IPC.
        guard observed != emptied, read() == observed, authorized() else { return nil }
        let revision = erase()
        emptied = revision
        sample = (revision, now)
        return revision
    }
}
