// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026. Use isolated queues and synthetic window metadata.

import AppKit
import ApplicationServices

// SUITE
let suite = TestSuite()
final class Jobs {
    static let main = Jobs()
    var delayed: [DispatchWorkItem] = []
    func asyncAfter(deadline: Double, execute: DispatchWorkItem) {
        suite.expect(deadline == 0.15, "background refresh retains its coalescing interval")
        delayed.append(execute)
    }
}
extension Double { static func now() -> Double { 0 } }

final class Inventory {
    typealias DispatchQueue = Jobs
    var pendingWindowIDs: [CGWindowID: UUID] = [:], pendingPIDs: Set<pid_t> = []
    var discoveriesForRefresh: [UUID: CGWindowID] = [:]
    var discoveryWait: (tickets: Set<UUID>, isPending: () -> Bool)?
    var needsFullRefresh = false, refreshInFlight = false
    var lifetime: UUID? = UUID(), pendingRefresh: DispatchWorkItem?
    private var emptySelectionRefresh: EmptySelectionRefresh?
    var scans = 0, invalidations = 0
    func refresh() { scans += 1 }
    func invalidate() { invalidations += 1 }
// INVENTORY

    func check() {
        let ticket = UUID()
        pendingWindowIDs[91] = ticket
        suite.expect(!confirmedEmptySelection(for: 8) && invalidations == 1, "first empty result requests a scan")
        suite.expect(!confirmedEmptySelection(for: 8) && emptySelectionRefresh?.discoveries == [91]
                     && invalidations == 1, "catch-up waits for the pending owner")
        pendingWindowIDs[92] = UUID()
        suite.expect(confirmedEmptySelection(for: 8), "new traffic cannot starve a shortcut")
        pendingWindowIDs = [:]
        suite.expect(!confirmedEmptySelection(for: 9) && confirmedEmptySelection(for: 9),
                     "a clean scan confirms only its own generation")
        pendingPIDs = [31]
        suite.expect(!confirmedEmptySelection(for: 10) && !confirmedEmptySelection(for: 10)
                     && invalidations == 4, "an app-only change starts catch-up directly")

        let queue = Jobs.main
        refreshInFlight = true
        invalidatePendingRefresh()
        suite.expect(queue.delayed.isEmpty, "an in-flight scan owns further invalidations")
        refreshInFlight = false
        pendingWindowIDs[91] = ticket
        let other = UUID()
        discoveriesForRefresh[other] = 92
        discoveryWait = ([ticket, other], { true })
        invalidatePendingRefresh()
        invalidatePendingRefresh()
        suite.expect(queue.delayed.count == 1 && scans == 0, "an unresolved owner blocks immediate refresh")
        pendingWindowIDs = [:]
        invalidatePendingRefresh()
        suite.expect(scans == 1 && pendingRefresh == nil && queue.delayed.first?.isCancelled == true,
                     "a ready shortcut supersedes a queued scan")
        discoveryWait = ([other], { false })
        invalidatePendingRefresh()
        lifetime = UUID()
        queue.delayed.last?.perform()
        suite.expect(scans == 1, "an old lifetime cannot run the coalesced scan")
        pendingRefresh = nil
        invalidatePendingRefresh()
        queue.delayed.last?.perform()
        suite.expect(scans == 2 && pendingRefresh == nil, "ordinary delayed work releases its slot")
    }
}

// No app icons are requested by the close fixture.
enum SwitcherAppIconCache { static func icon(for pid: pid_t) -> NSImage? { nil } }
// ITEM
enum SwitcherSupport {
// RESTORE
}
extension SwitcherWindowCloseTests.Activator {
// CLOSE
}
extension SwitcherWindowCloseTests {
// PENDING
}

let inventory = Inventory()
inventory.check()
SwitcherWindowCloseTests.run(suite)
OrbitInventoryRegressionTests.run(suite)
suite.finish()
