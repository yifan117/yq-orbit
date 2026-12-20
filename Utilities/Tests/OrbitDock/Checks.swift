// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20: Cover click reads and shortcut fallback.

extension Checks {
    static func run() {
        let hide = ClickOptions(cycle: false, minimize: true, hide: true)
        let cycle = ClickOptions(cycle: true, minimize: true, hide: true)
        let minimize = ClickOptions(cycle: false, minimize: true, hide: false)
        var probes = [String]()
        func decide(_ options: ClickOptions, front: Bool = true, toggle: DockClickAction? = nil,
                    first: WindowInventory = WindowInventory(), retry: WindowInventory = WindowInventory(),
                    expected: [String]) -> DockClickAction {
            probes = []
            let result = options.resolve(frontmost: front, toggle: toggle, readWindows: { timeout in
                probes.append("read \(timeout)")
                return timeout == 0.35 ? first : retry
            }, hasVisibleWindows: {
                probes.append("visible")
                return true
            }, countCandidates: { ids in
                probes.append("count")
                return ids.count
            }, ownsBatch: { ids in
                probes.append("owns")
                return ids.contains(11)
            })
            precondition(probes == expected, "Unexpected synchronous reads: \(probes)")
            return result.0
        }
        precondition(decide(hide, front: false, expected: []) == .passThrough)
        precondition(decide(hide, expected: ["visible"]) == .hide)
        precondition(decide(hide, toggle: .restore, expected: ["read 0.35"]) == .restore)
        let retry = ["read 0.35", "visible", "read 0.7"]
        precondition(decide(minimize, expected: retry + ["owns"]) == .minimize)
        precondition(decide(minimize, retry: WindowInventory(minimized: [11]), expected: retry + ["owns"]) == .restore)
        precondition(decide(cycle, retry: WindowInventory(unminimized: [3, 4]),
                            expected: retry + ["count", "owns"]) == .cycleWindows)
        precondition(decide(cycle, first: WindowInventory(unminimized: [3, 4], hasFullscreen: true),
                            expected: ["read 0.35", "owns"]) == .hide)

        var menu = MinimizeMenu()
        var presses = [Int]()
        func press(_ item: Int) -> Bool { presses.append(item); return item == 1 }
        precondition(menu.inspect(1, key: "m", flags: 0, identifier: nil))
        precondition(menu.inspect(2, key: "M", flags: 2, identifier: "miniaturizeAll:"))
        precondition(menu.inspect(3, key: "M", flags: 2, identifier: "miniaturizeAll:"))
        precondition(menu.perform(enabled: { $0 != 2 }, press: press) == .shortcutUnsafe && presses.isEmpty)
        precondition(menu.perform(enabled: { _ in true }, press: press) == .performed && presses == [2, 1])
        precondition(menu.perform(enabled: { _ in true }, press: { _ in false }) == .unavailable)
        precondition(menu.inspect(4, key: "M", flags: 2, identifier: nil))
        precondition(menu.perform(enabled: { _ in true }, press: { _ in false }) == .shortcutUnsafe)

        var boundary = MinimizeMenu()
        for id in 1...600 { precondition(boundary.inspect(id, key: nil, flags: nil, identifier: nil)) }
        precondition(boundary.perform(enabled: { _ in true }, press: press) == .unavailable)
        func unexpectedRead() -> String? { fatalError("Read beyond menu budget") }
        precondition(!boundary.inspect(601, key: unexpectedRead(), flags: nil, identifier: nil))
        precondition(boundary.perform(enabled: { _ in true }, press: press) == .shortcutUnsafe)
        print("Dock click checks passed")
    }
}
