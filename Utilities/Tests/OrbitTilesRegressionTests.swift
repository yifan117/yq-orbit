// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitTilesRegressionTests {
    static func run(_ suite: TestSuite) {
        filesAndMenus(suite)
        pilesAndRecovery(suite)
        edges(suite)
        startup(suite)
    }

    private static func filesAndMenus(_ suite: TestSuite) {
        for path in ["file:/a", "file://localhost/a%20b", "file:///a%252Fb", "file:///a%2500"] {
            suite.expect(ShelfFileResolution.isLocalFile(URL(string: path)!), "valid local resource \(path)")
        }
        for path in ["file://localhost.example/a", "file://user@localhost/a", "file://localhost:3/a",
                     "file:///a?", "file:///a#", "file:///a%2fb", "file:///a%2Fb", "file:///a%00", "https://host/a"] {
            suite.expect(!ShelfFileResolution.isLocalFile(URL(string: path)!), "reject ambiguous resource \(path)")
        }

        let files = ["one", "two", "three"].map { URL(string: "file:///\($0)")! }
        let apps = ["Z", "a", "absent", "b"].map { URL(string: "file:///\($0).app")! }
        var visits: [URL] = [], names: [String] = [], icons: [URL] = []
        let menu = ShelfMenuSupport.commonApplications(for: files, applicationsFor: { url in
            visits.append(url)
            return url == files.last ? Array(apps.prefix(3)) : apps + [apps[1]]
        }, fileExists: { $0 != apps[2].path }, displayName: { names.append($0); return $0 },
           icon: { icons.append($0); return nil }, limit: 1)
        suite.expect(visits == files && names.sorted() == ["/Z.app", "/a.app"],
                     "intersect before naming each installed bundle once")
        suite.expect(menu.map(\.url) == [apps[1]] && icons == [apps[1]],
                     "rank without case before applying the icon budget")
    }

    private static func pilesAndRecovery(_ suite: TestSuite) {
        func labels(_ agreement: CountAgreement) -> ShelfTooltipStrings {
            .init(itemsFormat: "%d total", itemsFew: "%d few",
                  imageSingular: "%d I", imageFew: "%d II", imagePlural: "%d III",
                  fileSingular: "%d F", fileFew: "%d FF", filePlural: "%d FFF",
                  noteSingular: "%d N", noteFew: "%d NN", notePlural: "%d NNN",
                  linkSingular: "%d L", linkFew: "%d LL", linkPlural: "%d LLL", agreement: agreement)
        }
        let digits = labels(.byLastDigits)
        suite.expect(digits.form(for: -111) == .many && digits.form(for: -121) == .one &&
                     digits.form(for: -124) == .few && digits.form(for: .min) == .many,
                     "signed counts agree by magnitude, including the teen exception")
        suite.expect(labels(.byWholeNumber).form(for: -4) == .few && labels(.byWholeNumber).form(for: 24) == .many
                     && labels(.oneAndMany).form(for: -2) == .many, "whole counts and two-form counts differ")
        let pile = ShelfTooltipPileBreakdown(images: 1, files: 12, notes: 0, links: 10)
        suite.expect(ShelfTooltipSupport.text(forPile: pile, strings: digits) == "23 few: 1 I, 12 FFF, 10 LLL"
                     && ShelfTooltipSupport.text(forPile: .init(), strings: digits) == "0 total",
                     "skip absent kinds while formatting the total independently")

        func load(_ raw: String) -> ShelfStoreLoad { ShelfPersistenceSupport.load(Data(raw.utf8)) }
        suite.expect(ShelfPersistenceSupport.load(nil) == .items([]) && load("[]") == .items([])
                     && load("{}") == .unreadable && load("[null]") == .unreadable,
                     "only an absent or explicitly empty list is an empty shelf")
        let batch = #"{"kind":"batch","children":[{"kind":"text","text":"ok"}]}"#
        guard case .items(let complete) = load("[\(batch)]"),
              case .partial(let outer) = load("[false,\(batch)]"),
              case .partial(let inner) = load(#"[{"kind":"batch","children":[null,{"kind":"text","text":"ok"}]}]"#)
        else { return suite.expect(false, "top-level and nested loss both protect the store") }
        for rows in [complete, outer, inner] {
            suite.expect(rows.count == 1 && rows.first?.children?.first?.text == "ok", "recover the intact leaf")
        }
    }

    private static func edges(_ suite: TestSuite) {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let b = a.offsetBy(dx: 100, dy: 0)
        let left = ShelfEdgeScreen(frame: a, visibleFrame: a.insetBy(dx: 5, dy: 0))
        let right = ShelfEdgeScreen(frame: b, visibleFrame: b)
        func hit(_ x: CGFloat, _ y: CGFloat, _ screens: [ShelfEdgeScreen]) -> ShelfEdgeMatch? {
            ShelfEdgeDragSupport.match(at: CGPoint(x: x, y: y), screens: screens, distance: 10)
        }
        suite.expect(hit(4, 50, [left]) == nil && hit(5, 50, [left])?.edge == .left
                     && hit(96, 50, [left]) == nil, "exclude both reserved Dock margins")
        suite.expect(hit(95, 50, [left, right]) == nil && hit(100, 50, [right, left]) == nil,
                     "neither side of a shared seam qualifies")
        suite.expect(hit(190, 110, [right])?.edge == .right && hit(190, 111, [right]) == nil,
                     "include the exact corner distance")
        let narrow = CGRect(x: 0, y: 0, width: 20, height: 30)
        let both = ShelfEdgeScreen(frame: narrow, visibleFrame: narrow)
        suite.expect(hit(10, 10, [both])?.edge == .left, "prefer the left edge if both qualify")
        let shiftedFrame = a.offsetBy(dx: 0, dy: 6)
        let shifted = ShelfEdgeScreen(frame: shiftedFrame, visibleFrame: shiftedFrame)
        suite.expect(hit(6, 5, [shifted, left])?.screen == a && hit(6, 6, [shifted, left])?.screen == shifted.frame,
                     "nearest qualifying frame wins, with input order breaking ties")
    }

    private static func startup(_ suite: TestSuite) {
        typealias Snapshot = WindowDirectionalModifierPointerSnapshot
        let idle = Snapshot(leftMouseDown: 0, rightMouseDown: 0, otherMouseDown: 0, scrollWheel: 0)
        let scroll = Snapshot(leftMouseDown: 0, rightMouseDown: 0, otherMouseDown: 0, scrollWheel: 1)
        var order = ""
        let ready = WindowDirectionalModifierStartupGuard.resolve(
            armedAt: idle, currentSnapshot: { order += "s"; return idle },
            mouseButtonPressed: { order += "b"; return false }, startObserving: { order += "O"; return true },
            isCurrent: { order += "c"; return true }, lookupTarget: { order += "L"; return 7 })
        guard case .ready(7) = ready else { return suite.expect(false, "a clean startup returns its target") }
        suite.expect(order == "csbOcsbLcsb", "check ownership, counters and buttons around both operations")
        var samples = 0, checks = 0
        let interrupted = WindowDirectionalModifierStartupGuard.resolve(
            armedAt: idle, currentSnapshot: { samples += 1; return samples == 1 ? idle : scroll },
            mouseButtonPressed: { checks += 1; return false }, startObserving: { true },
            lookupTarget: { suite.expect(false, "no target lookup after observer race"); return 1 })
        guard case .cancelled = interrupted else { return suite.expect(false, "observer race cancels") }
        suite.expect(samples == 2 && checks == 2, "sample counters and buttons at both boundaries")

        var current = true
        func attempt(_ observe: Bool, _ target: Int?) -> WindowDirectionalModifierStartupOutcome<Int> {
            WindowDirectionalModifierStartupGuard.resolve(
                armedAt: nil, currentSnapshot: { suite.expect(false, "unarmed start skips snapshots"); return idle },
                mouseButtonPressed: { false }, startObserving: { observe }, isCurrent: { current },
                lookupTarget: { current = false; return target })
        }
        guard case .observationFailed = attempt(false, 1), current,
              case .targetUnavailable = attempt(true, nil), !current else {
            return suite.expect(false, "failed operations retain their specific outcomes")
        }
        current = true
        guard case .cancelled = attempt(true, 1) else { return suite.expect(false, "revalidate after lookup") }
        suite.expect(!current, "successful lookup cannot revive a cancelled request")
    }
}
