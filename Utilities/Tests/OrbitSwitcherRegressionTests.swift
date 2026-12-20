// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import CoreGraphics
import Foundation

enum OrbitSwitcherRegressionTests {
    static func run(_ suite: TestSuite) {
        suite.run("Orbit switcher ordering and focus") {
            typealias Entry = WindowUseOrder.Entry
            let entries = [Entry(windowID: 6, pid: 2), Entry(windowID: nil, pid: 1),
                           Entry(windowID: 5, pid: 3), Entry(windowID: 5, pid: 1),
                           Entry(windowID: 7, pid: 1), Entry(windowID: 8, pid: 4)]
            let indices = WindowUseOrder.order(entries, windowHistory: [5, 5],
                                               appHistory: [1, 1], frontToBack: [8, 7, 6, 8])
            suite.expect(indices == [2, 3, 4, 1, 5, 0],
                         "duplicate history keys preserve input ties and unranked apps share one depth order")
            let ids: [CGWindowID] = [6, 5, 6, 7, 8]
            suite.expect(WindowUseOrder.promoting(7, previous: 6, in: ids, limit: 3) == [7, 6, 5],
                         "the cap applies after removing both promoted IDs")
            suite.expect(WindowUseOrder.reconciled(ids, existing: [6, 7, 9], frontToBack: [9, 9, 6]) == [6, 6, 7, 9],
                         "reconciliation only deduplicates newly discovered windows")

            var history = WindowFocusHistory()
            guard let older = history.activate(1), let newer = history.activate(2) else {
                suite.expect(false, "recorded activations return requests")
                return
            }
            history.focus(6, for: newer)
            suite.expect(history.focus(6, for: older) && !history.focus(7, for: older),
                         "a late answer cannot steal a newer window or retain an unresolved anchor")
            suite.expect(history.frontAppFocus(for: 2).observedWindows == [6],
                         "the same window appears once after conflicting reads")

            var full = WindowFocusHistory()
            guard let active = full.activate(9) else {
                suite.expect(false, "a recorded activation provides a history anchor")
                return
            }
            for id in 1...WindowUseOrder.limit { full.focus(CGWindowID(id), for: active) }
            full.switched(to: 900, pid: 10, previous: 800, now: 5)
            let after = full.frontAppFocus(for: 10, now: 5.01)
            suite.expect(after.observedWindows.count == WindowUseOrder.limit
                         && after.observedWindows.prefix(2) == [900, 800]
                         && after.observedWindows.last == 3 && after.recentSwitch == nil,
                         "a cross-app switch at capacity replaces two tail entries without a local focus pair")

            var burst = SwitcherFocusBurst()
            let stamp = UUID()
            for id: CGWindowID in [1, 4, 2, 4] { burst.add(id, pid: 8, observation: stamp) }
            burst.discard(4)
            burst.add(4, pid: 8)
            let prior = SwitcherFocusBurst.Known(windowID: 3, observation: stamp)
            suite.expect(burst.resolve(known: prior) { [3, 1] } == 2,
                         "a re-announced window follows earlier off-screen candidates")
            suite.expect(burst.pid == nil && burst.isEmpty, "resolving releases all burst evidence")
        }

        suite.run("Orbit switcher selection and previews") {
            let hidden = SwitcherItem.window(id: 1, title: "One", appName: "Editor", pid: 9,
                                             windowOwnerPID: 90, isOnScreen: false,
                                             isFullscreen: true, frame: .zero).withHiddenSpaceState(true)
            let here = SwitcherItem.window(id: 3, title: "Two", appName: "Editor", pid: 9,
                                           isOnScreen: true, frame: .zero)
            let items = [hidden, SwitcherItem.appOnly(appName: "Files", pid: 7), here]
            let groups = SwitcherSupport.appGroups(items: items, currentSpaceOnly: true)
            suite.expect(groups.map(\.representativeIndex) == [2, 1] && groups.first?.itemIDs == ["w:1", "w:3"],
                         "local representatives keep the original app order and all window IDs")
            suite.expect(SwitcherSupport.sessionSourceItem(frontmostPID: 90, focusedWindowID: 1, items: items) == hidden,
                         "the helper's explicit focus takes priority over a visible host window")
            suite.expect(hidden.withMinimized(false).isOnHiddenSpace && hidden.withMinimized(true).windowOwnerPID == 90,
                         "minimization keeps Space and helper ownership")
            suite.expect(SwitcherSupport.commitTargetID(itemIDs: ["a", "b", "c", "d"], selectedIndex: 2,
                                                         closingItemIDs: ["b", "c", "d"]) == "a",
                         "closing the entire tail falls back to the last surviving predecessor")
            suite.expect(SwitcherSupport.visibleSelectionIndices(appPIDs: [1, 1, 1, 2, 3, 2], limit: 4) == [0, 1, 3, 4],
                         "both most recent windows survive before filling slots with new apps")

            var mask = [UInt8](repeating: 0, count: 21 * 21)
            for y in 0...20 {
                let radius = 10 - abs(10 - y)
                for x in (10 - radius)...(10 + radius) { mask[21 * y + x] = 250 }
            }
            let corners = SwitcherSupport.opaqueQuadCorners(alpha: mask, width: 21, height: 21)
            suite.expect(corners?.topLeft == CGPoint(x: 10, y: 0) && corners?.topRight == corners?.topLeft
                         && corners?.bottomLeft == CGPoint(x: 0, y: 10) && corners?.bottomRight == CGPoint(x: 20, y: 10),
                         "equal diagonal scores keep the first pixel in scan order at the opacity threshold")
        }

        suite.run("Orbit switcher shortcuts and activation snapshots") {
            let key = GlobalShortcut(keyCode: 48, modifiers: .command)
            let other = GlobalShortcut(keyCode: 50, modifiers: .command)
            let previous = GlobalShortcut(keyCode: 48, modifiers: [.command, .shift])
            let rows = [LiveSystemShortcut(id: 1, shortcut: key, enabled: true),
                        LiveSystemShortcut(id: 1, shortcut: other, enabled: true),
                        LiveSystemShortcut(id: 2, shortcut: previous, enabled: true)]
            func owned(secure: Bool, fullscreen: Bool) -> Set<Int32> {
                SwitcherSupport.nativeHotkeyIDs(takeOverSystemShortcuts: true, secureInputEnabled: secure,
                                                exclusiveFullscreen: fullscreen, appsShortcut: key,
                                                windowShortcut: key, liveEntries: rows)
            }
            suite.expect(owned(secure: false, fullscreen: false) == [1, 2],
                         "native hotkey mapping keeps the first entry and implicit Shift variant")
            suite.expect(owned(secure: true, fullscreen: false).isEmpty
                         && owned(secure: false, fullscreen: true).isEmpty,
                         "secure input and exclusive fullscreen each release native shortcuts")
            var probes = 0
            let actions = SwitcherSupport.secureInputActionShortcuts(for: key, excluding: [key]) { code, _, shift in
                probes += 1
                return code == 48 && shift ? "W" : nil
            }
            suite.expect(actions.contains(previous) && !actions.contains(key) && probes == 252,
                         "each Command layout is sampled once and physical Q/W skip the label lookup")
            suite.expect(SwitcherSupport.letterAction(typedCharacter: "é", keyCode: 1, pinSearchEnabled: true) == .pinSearch
                         && SwitcherSupport.letterAction(typedCharacter: "Q", keyCode: 1, pinSearchEnabled: true) == .quitApp,
                         "layout letters take precedence over the physical S fallback")

            let partial: [[String: Any]] = [
                [kCGWindowNumber as String: 42, kCGWindowOwnerPID as String: 8, kCGWindowLayer as String: 0],
                [kCGWindowOwnerPID as String: 9, kCGWindowLayer as String: 0],
                [kCGWindowNumber as String: 17, kCGWindowLayer as String: 0]
            ]
            let snapshot = SwitcherWindowServerSnapshot(windowInfo: partial, capturesActivationBaseline: true)
            suite.expect(snapshot.normalLevelOwnerPIDs == [8, 9] && snapshot.normalLevelWindowIDs == [42, 17],
                         "owner and window history retain independent fields from partial rows")
            suite.expect(snapshot.activationWindowIDs(ownerPID: 8, targetWindowID: 42, currentWindowIDs: [42]) == nil,
                         "incomplete owner evidence invalidates the entire activation baseline")
        }
    }
}
