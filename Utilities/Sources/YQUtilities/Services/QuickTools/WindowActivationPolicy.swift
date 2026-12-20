// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit

struct WindowActivationRetention {
    private(set) var count = 0

    mutating func retain() -> Bool {
        count += 1
        return count == 1
    }

    mutating func release() -> Bool {
        guard count > 0 else { return false }
        count -= 1
        return count == 0
    }
}

/// A visible window needs a Dock and Command-Tab entry. Only undo a
/// promotion made here, since another feature can already be regular.
enum WindowActivationPolicy {
    private static var retention = WindowActivationRetention()
    private static var ownsPromotion = false

    static func retain() {
        _ = retention.retain()
        reconcile()
    }

    static func release() {
        if retention.release() { reconcile() }
    }

    // Every retain can retry a failed promotion. After a failed demotion
    // we still own the change and can retry when the next interval ends.
    private static func reconcile() {
        let needsEntry = retention.count > 0
        guard needsEntry != ownsPromotion else { return }
        if needsEntry && NSApp.activationPolicy() == .regular { return }
        if NSApp.setActivationPolicy(needsEntry ? .regular : .accessory) {
            ownsPromotion = needsEntry
        }
    }
}
