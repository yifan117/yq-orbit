// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Coalesce calendar reads around the latest callback.

import EventKit
import Foundation

/// EventKit can wait for calaccessd. Keep that wait off the main thread and
/// collapse refreshes during a stalled read into one fresh status check.
final class CalendarPermissionReader {
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.calendar-permission", qos: .utility)
    private let readStatus: () -> EKAuthorizationStatus
    private typealias Completion = (EKAuthorizationStatus) -> Void
    private var latest: Completion?
    private var needsReread = false

    init(readStatus: @escaping () -> EKAuthorizationStatus = { EKEventStore.authorizationStatus(for: .event) }) {
        self.readStatus = readStatus
    }

    /// Called on the main thread. Only the latest requested result is published.
    func refresh(_ publish: @escaping (EKAuthorizationStatus) -> Void) {
        let busy = latest != nil
        latest = publish
        if busy { needsReread = true }
        else { beginRead() }
    }

    private func beginRead() {
        needsReread = false
        queue.async {
            let status = self.readStatus()
            DispatchQueue.main.async { self.finish(status) }
        }
    }

    private func finish(_ status: EKAuthorizationStatus) {
        if needsReread {
            beginRead()
            return
        }
        let completion = latest
        latest = nil
        completion?(status)
    }
}
