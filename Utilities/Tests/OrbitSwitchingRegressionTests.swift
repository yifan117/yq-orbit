// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026. Cover switcher session and selection boundaries.

import AppKit

enum OrbitSwitchingRegressionTests {
    static func run(_ suite: TestSuite) {
        let document = SwitcherItem.window(id: 42, title: "  Résumé  ", appName: " Editor ", pid: 7,
                                           windowOwnerPID: 17, isOnScreen: true, frame: .zero)
        let other = SwitcherItem.window(id: 43, title: "editor", appName: " Editor ", pid: 7,
                                        isOnScreen: true, frame: .zero)
        let empty = SwitcherItem.appOnly(appName: "Notes", pid: 9)
        let list = [empty, document, other]
        suite.expect(document.accessibilityTitle == "  Résumé  , Editor"
                     && document.windowDetail(noOpenWindow: "Empty") == document.title,
                     "document labels preserve title spacing and trim the app suffix")
        suite.expect(other.displaySubtitle == nil && other.windowDetail(noOpenWindow: "Empty") == nil
                     && empty.windowDetail(noOpenWindow: "Empty") == "Empty",
                     "repeated app names and windowless entries have distinct details")
        let records = list.map { SwitcherSearchRecord(id: $0.id, title: $0.title, appName: $0.appName) }
        suite.expect(SwitcherSupport.filteredSearchIDs(records: records, query: "EDITOR  resume") == [document.id],
                     "search terms may span title and app in either order")
        suite.expect(SwitcherSupport.visibleSelectionIndices(items: list, limit: 1, frontmostPID: 17) == [1]
                     && SwitcherSupport.needsFocusedWindowLookup(frontmostPID: 17, items: list),
                     "a helper resolves its host before capping the list or counting focus candidates")
        suite.expect(SwitcherSupport.orderedForSession(list, currentID: other.id) == [other, empty, document],
                     "moving the last entry to the front preserves the rest of the session order")
        suite.expect(SwitcherSupport.expandGroupedWindows(orderedWindows: list, representatives: [other])
                     == [other, document], "expansion retains only represented apps and skips their duplicate")
        var lookups: [pid_t] = []
        let owners = SwitcherSupport.usableApps([pid_t(7), -1, 7], windowOwnerPIDs: [7, 17, 23, 23, 17],
            pid: { $0 }, isRegular: { _ in false }, isEmbeddedHelper: { $0 == 17 },
            resolve: { lookups.append($0); return $0 == 23 ? nil : $0 })
        suite.expect(owners == [7, 7, 17] && lookups == [17, 23],
                     "each missing owner is resolved once even when lookup fails")
        let times: [CGWindowID: TimeInterval] = [42: 1, 43: 2]
        suite.expect(SwitcherSupport.staleCacheVictims(ids: [42, 43, 44], active: [42],
                                                        lastTouched: times, limit: 2) == [44]
                     && SwitcherSupport.cacheByteBudgetVictims(sizes: [42: 30, 43: 9, 44: 3], active: [42],
                                                               lastTouched: times, budget: 29) == [44, 43],
                     "cache pressure leaves active windows intact even when they alone exceed the budget")
        for (start, step) in [(0, 1), (1, 1), (2, -1)] {
            let delta = SwitcherSupport.iconRowEdgeHoverDelta(hoveredIndex: start, firstVisibleIndex: start,
                                                               visibleCount: 1, itemCount: 3)
            suite.expect(delta == step && SwitcherSupport.iconRowIndexAfterEdgeHoverStep(
                firstVisibleIndex: start + step, visibleCount: 1, itemCount: 3, delta: step) == start + step,
                         "single-slot hover prefers forward until the last icon")
        }
        var reads: [String] = []
        func read<T>(_ name: String, _ value: T) -> T { reads.append(name); return value }
        let restore = SwitcherSupport.shouldRestoreSourceAfterTargetMinimizeIntent(
            targetPID: 7, sourcePID: 9, frontmostPID: 12,
            focusedWindowID: read("focus", 43), targetWindowID: 42,
            targetIsMinimized: read("minimized", false), ownPID: 99,
            frontmostMatchesTargetBundle: read("bundle", false), frontmostCanBeSystemPromotion: true)
        suite.expect(!restore && reads == ["bundle", "minimized"],
                     "foreign promotion requires minimisation evidence and skips the focus query")
        let shifted = GlobalShortcut(keyCode: 48, modifiers: [.command, .shift])
        let native = SwitcherSupport.nativeHotkeysToSuppress(takeOverSystemShortcuts: true,
            appsShortcut: shifted, windowShortcut: shifted,
            nativeShortcuts: [.commandTab: .switcherDefault, .commandShiftTab: shifted])
        suite.expect(native == [.commandShiftTab], "a required Shift never claims the unshifted shortcut")

        pendingGestures(suite)
        filteredClose(suite, document: document, sibling: other)
    }

    private static func pendingGestures(_ suite: TestSuite) {
        let model = SwitcherHoverSelectionTests.Service()
        func press(_ scope: SwitcherSessionScope, reverse: Bool = false) -> UInt64? {
            model.claimPendingKey(match: (.switcherAllWindowsDefault, scope, reverse),
                                  secureInputReplay: false)?.generation
        }
        let token = press(.allWindows)
        for _ in 0..<66 { _ = press(.allWindows) }
        _ = press(.frontmostApp, reverse: true)
        suite.expect(token != nil && model.routePendingStarts.count == 1
                     && model.routePendingSessionStart?.additionalNavigation == 64,
                     "a held gesture caps navigation and ignores competing scopes")
        _ = press(.allWindows, reverse: true)
        suite.expect(model.routePendingSessionStart?.additionalNavigation == 63,
                     "a reverse step can leave the forward cap")
        guard !model.routePendingStarts.isEmpty else { return }
        model.routePendingStarts[0].commitWhenReady = true
        let immediate = press(.allWindows)
        suite.expect(immediate == nil && model.routePendingStarts.count == 2
                     && model.routePendingSessionStart?.generation == token
                     && model.routePendingStarts.last?.generation != token,
                     "a quick second window gesture queues behind its source activation")
    }

    private static func filteredClose(_ suite: TestSuite, document: SwitcherItem, sibling: SwitcherItem) {
        let model = SwitcherHoverSelectionTests.Service()
        model.sessionActive = true
        model.sessionItems = [document, sibling]
        model.windows = model.sessionItems
        model.searchQuery = "resume"
        model.applySearchFilter(preferredItemID: nil)
        var renamed = document
        renamed.title = "Draft"
        let reused = SwitcherItem.window(id: 42, title: "Replacement", appName: document.appName,
                                         pid: document.pid, windowOwnerPID: 18, isOnScreen: true, frame: .zero)
        model.updateSessionTitles(from: [renamed, reused])
        suite.expect(model.windows == [document], "a reused window number invalidates an earlier title update")
        model.closingItemIDs = [document.id]
        model.applyClosedWindowRemoval(itemID: document.id, windowID: 42)
        suite.expect(model.sessionActive && model.windows.isEmpty && model.sessionItems == [sibling]
                     && model.closingItemIDs.isEmpty && model.totalWindowCount == 1,
                     "closing the last search match keeps unrelated windows available")
        model.searchQuery = ""
        model.applySearchFilter(preferredItemID: nil)
        suite.expect(model.windows == [sibling] && model.selectedIndex == 0,
                     "clearing the query selects the surviving window")
    }
}
