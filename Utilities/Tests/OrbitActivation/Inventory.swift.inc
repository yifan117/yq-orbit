// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

enum SwitcherQuickCommitTests {
    // HISTORY
}
extension SwitcherQuickCommitTests.HistoryFixture {
    // CONFIRM
}

enum Tiles {
    typealias AXUIElement = NSNumber
    static var reads = [String]()
    static func readURL(_ item: NSNumber) -> (url: URL?, answered: Bool) {
        reads.append("url \(item)")
        return (URL(fileURLWithPath: item == 1 ? "/Other.app" : "/Apps/../Fixture.app"), item != 2)
    }
    static func readRunning(_ item: NSNumber) -> (isRunning: Bool, answered: Bool) {
        reads.append("running \(item)")
        return (item != 3, true)
    }
    // TILES
    static func check() {
        let list = tiles(in: [1, 2, 3, 4], bundlePath: "/Fixture.app", including: 4)
        suite.expect(list.tiles == [2, 4] && !list.complete, "running tiles preserve order and incomplete evidence")
        suite.expect(reads == ["url 1", "url 2", "running 2", "url 3", "running 3", "running 4"],
                     "skip unrelated running checks and never requery the selected URL")
    }
}

final class WindowUseTracker {
    static let shared = WindowUseTracker()
    var history = WindowFocusHistory()
    var records = [String]()
    static func frontToBack() -> (windows: [CGWindowID], apps: [pid_t]) {
        shared.records.append("stack")
        return ([2, 1], [])
    }
    func frontAppFocus(for pid: pid_t) -> WindowFocusHistory.FrontAppFocus { history.frontAppFocus(for: pid, now: 2) }
    func recordObservedFocus(windowID: CGWindowID, pid: pid_t, observedByAccessibility: Bool) {
        records.append("\(windowID) \(observedByAccessibility)")
    }
}
final class Inventory {
    final class Source {
        var discoveries: [UUID: CGWindowID] = [:]
        var pendingRequest: Bool? { discoveries.isEmpty ? nil : true }
    }
    var groupedSources = [pid_t: Source]()
    var unlistedFocus: (ticket: UUID, pid: pid_t)?
    var discoveryWait: (tickets: Set<UUID>, resume: () -> Void)?
    var focusBurst = SwitcherFocusBurst(), focusBurstWork: DispatchWorkItem?, focusBurstGeneration = 0
    struct Snapshot { let items = [SwitcherItem(windowID: 1), SwitcherItem(windowID: 2)] }
    let remembered = Snapshot()
    // INVENTORY
    func check() {
        let a = UUID(), b = UUID(), c = UUID()
        let group = Source()
        group.discoveries = [a: 1, b: 2]
        groupedSources[10] = group
        unlistedFocus = (a, 10)
        discoveryWait = ([a, b], {
            suite.expect(self.discoveryWait == nil && self.groupedSources.isEmpty, "cleanup precedes resumption")
            self.discoveryWait = ([c], {})
        })
        finishDiscoveries([a])
        suite.expect(unlistedFocus == nil && discoveryWait?.tickets == [b] && group.discoveries == [b: 2], "partial ticket resolution")
        finishDiscoveries([b])
        suite.expect(discoveryWait?.tickets == [c], "a reentrant wait survives the previous completion")

        let tracker = WindowUseTracker.shared
        let request = tracker.history.activate(10)!
        let scheduled = DispatchWorkItem {}
        focusBurstWork = scheduled
        for id: CGWindowID in [1, 99] {
            focusBurst.add(1, pid: 10)
            focusBurst.add(2, pid: 10)
            tracker.history.focus(id, for: request)
            flushFocusBurst()
        }
        suite.expect(scheduled.isCancelled && focusBurstGeneration == 2 && focusBurstWork == nil, "retire deferred work")
        suite.expect(tracker.records == ["1 true", "stack", "2 false"], "only listed AX evidence outranks stack order")
    }
}

SourceHistoryTests.run(suite)
SpaceWindowBridge.check()
WindowActivator.check()
Observer().check()
AXRead.check()
Batch.check()
Tiles.check()
Inventory().check()
let panel = Panel()
panel.check()
AppSwitcher.check()
await WindowPreviewProvider.check()
suite.finish()
