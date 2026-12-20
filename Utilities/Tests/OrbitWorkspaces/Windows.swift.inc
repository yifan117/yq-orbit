// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

import AppKit

enum PointerDisplayLookupContract {
    enum Event {}
    // Screens
}
extension PointerDisplayLookupContract.Bridge {
    // Display
}

enum Server {
    // Query
    static var connection: UInt32 = 1
    static var windowQuery: WindowQuery?
    static var rows: [UInt]?
    static func windowIDList() -> CFArray? {
        guard let rows else { return nil }
        let array = CFArrayCreateMutable(nil, 0, nil)!
        for bits in rows { CFArrayAppendValue(array, UnsafeRawPointer(bitPattern: bits)) }
        return array
    }
    // IDs
    static func check(_ suite: TestSuite) {
        suite.expect(allWindowIDs() == nil, "unavailable ID snapshot")
        for invalid: [UInt] in [[], [5, 0], [5, UInt.max]] {
            rows = invalid
            suite.expect(allWindowIDs() == nil, "reject the entire malformed snapshot")
        }
        rows = [3, 8, 3, UInt(UInt32.max)]
        suite.expect(allWindowIDs() == [8, 3, UInt32.max], "decode integer slots and deduplicate")

        suite.expect(windowTags(of: []) == nil, "a missing query is unavailable even for an empty filter")
        var requests = [[UInt32]]()
        var cursor = -1
        var fail = false
        windowQuery = WindowQuery(query: { _, ids, _ in
            requests.append((ids as! [NSNumber]).map(\.uint32Value))
            return .passRetained(NSObject())
        }, windows: { fail ? nil : .passRetained($0) }, advance: { _ in cursor += 1; return cursor < 2 },
        windowID: { _ in 7 }, tags: { _ in UInt64(cursor + 8) })
        suite.expect(windowTags(of: []) == [:] && requests.isEmpty, "never issue an unfiltered query")
        suite.expect(windowTags(of: [7, 9]) == [7: 9] && requests == [[7, 9]], "latest row wins, missing IDs stay absent")
        fail = true
        suite.expect(windowTags(of: [7]) == nil, "failed iterator creation is distinct from no matches")
    }
}

struct SwitcherItem {
    var windowID: CGWindowID?
    var pid: pid_t = 40
    var windowOwnerPID: pid_t = 41
    var isOnScreen = true
    var isMinimized = false
}
enum WindowFocusHistory {
    struct Request { let pid, focusPID: pid_t }
}
final class WindowUseTracker {
    static let shared = WindowUseTracker()
    var replacements = [[CGWindowID]]()
    func confirmSwitchSource(_ id: CGWindowID, replacing previous: CGWindowID, for request: WindowFocusHistory.Request) {
        replacements.append([previous, id])
    }
}
final class Inventory {
    enum ProcessInfo { static let processInfo = Fixture(); struct Fixture { let processIdentifier: pid_t = 99 } }
    // History
    var generation: UUID? = UUID()
    var pending = [pid_t: UUID]()
    var observed = [pid_t: Set<CGWindowID>]()
    var onChange: ((pid_t, CGWindowID?) -> Void)?
    // Titles

    func check(_ suite: TestSuite) {
        let ticket = UUID()
        let source = GroupedSource(representative: .init(windowID: 1), frontmostPID: 41, discoveries: [ticket: 2])
        let items = [SwitcherItem(windowID: 2), .init(windowID: 3, pid: 42), .init(windowID: 3, isMinimized: true)]
        source.observedWindowID = 3
        source.confirm(in: items, axFocus: 2, tickets: [UUID()])
        suite.expect(source.confirmed == nil && source.awaitsDiscovery, "foreign completion cannot claim focus")
        source.confirm(in: items, axFocus: 2, tickets: [ticket])
        suite.expect(source.confirmed?.windowID == 2 && source.pendingRequest == nil, "eligible discovery replaces stale observation")
        let other = GroupedSource(representative: .init(windowID: 4), frontmostPID: 41, discoveries: [ticket: 2])
        other.observedWindowID = 3
        other.confirm(in: items + [.init(windowID: 3)], axFocus: 2, tickets: [ticket])
        suite.expect(WindowUseTracker.shared.replacements == [[1, 2], [4, 3]], "valid direct observation takes priority")

        var changed = [pid_t]()
        onChange = { owner, id in if id == nil { changed.append(owner) } }
        observed[41] = [2, 3]
        refreshUnobserved(in: items, accessibilityGranted: true)
        pending[41] = ticket
        refreshUnobserved(in: items, accessibilityGranted: false)
        suite.expect(changed.isEmpty, "skip observed titles and denied reads")
        let excluded = [SwitcherItem(windowID: nil, windowOwnerPID: 43),
                        .init(windowID: 4, pid: 99, windowOwnerPID: 44), .init(windowID: 5, windowOwnerPID: 99)]
        refreshUnobserved(in: items + excluded, accessibilityGranted: true)
        suite.expect(changed == [41], "one reread per pending owner, excluding windowless entries")
        generation = nil
        refreshUnobserved(in: items, accessibilityGranted: true)
        suite.expect(changed == [41], "stopped subscription stays silent")
    }
}

let suite = TestSuite()
OrbitWorkspacesRegressionTests.run(suite)
Server.check(suite)
Inventory().check(suite)
Dock().check(suite)
Keys().check(suite)
Hop().check(suite)
Restore.check(suite)
Watcher().check(suite)
suite.finish()
