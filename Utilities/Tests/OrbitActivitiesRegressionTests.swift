// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitActivitiesRegressionTests {
    static func run(_ suite: TestSuite) {
        var acknowledgements = 0
        weak var playing: NotchTimerAlert?
        let alert = NotchTimerAlert(sound: {
            acknowledgements += 1
            playing?.stop()
        }, stopSound: {})
        playing = alert
        alert.start(enabled: true)
        alert.start(enabled: true)
        suite.expect(acknowledgements == 2, "an immediate acknowledgement permits a fresh alarm")
        let now = Date(timeIntervalSinceReferenceDate: 10)
        for seconds in [Double.nan, .infinity, -.infinity, -10, 0, 59.5] {
            let end = now.addingTimeInterval(seconds)
            suite.expect(NotchKeepAwakeSupport.minutesLeft(until: end, now: now) == 1,
                         "non-finite or short awake sessions show one minute")
        }
        inbox(suite)
        geometry(suite)
        watch(suite)
        cards(suite)
        battery(suite)
        displays(suite)
    }

    private static func inbox(_ suite: TestSuite) {
        var inbox = NotchNotificationInbox()
        let batch = (0..<55).map { index in
            NotchSystemNotification(id: UUID(), content: .init(app: "Chat", title: String(index), subtitle: "", body: ""),
                                    received: Date(timeIntervalSince1970: Double(index)), canOpen: true)
        }
        _ = inbox.update([])
        var duplicate = batch[54]
        duplicate.canOpen = false
        let live = batch + [duplicate]
        suite.expect(inbox.update(live) == batch, "the first instance of each new banner arrives in scan order")
        suite.expect(inbox.items == Array(batch.suffix(50).reversed()), "a large arrival keeps the newest 50 in reverse order")
        suite.expect(inbox.update(live).isEmpty && inbox.items.first == duplicate, "refresh uses the last copy of an existing id")
        inbox.windowCreated(at: 10)
        let held = NotchSystemNotification(id: UUID(), content: batch[0].content, received: batch[0].received, canOpen: true)
        _ = inbox.update([held])
        guard let check = inbox.arrivalCheck else {
            suite.expect(false, "focus decisions must hold a new banner")
            return
        }
        _ = inbox.update([])
        let settled = inbox.settleArrivals(check, centerFocused: false, checkedAt: check.notBefore)
        suite.expect(settled?.first?.canOpen == false && inbox.items.first?.id == held.id && inbox.items.count == 50,
                     "an expired pending banner settles at the front without a stale open action")
        let title = NotchNotificationSupport.Text(identifier: "title", value: " Sender ")
        suite.expect(NotchNotificationSupport.content(from: [title, .init(identifier: "title", value: " ")])?.title == "Sender"
                     && NotchNotificationSupport.content(from: [title, title]) == nil,
                     "blank fields do not turn one labelled card into a stack")
    }

    private static func geometry(_ suite: TestSuite) {
        let ring = [CGPoint(x: -1, y: -1), CGPoint(x: -1, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: -1)]
        let expected = [CGPoint(x: 0, y: -1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: -1, y: 0)]
        for outline in [ring, Array(ring.reversed()), [ring[0]] + ring] {
            suite.expect(NotchMascotGeometry.resample(outline, count: 4) == expected,
                         "eye outlines start at the upper crossing and retain clockwise spacing across duplicate vertices")
        }
        let track = NotchMascotSupport.track(stripWidth: 260, stripHeight: 32, wing: 40, cameraWidth: 180,
                                            floats: false, bodyHeight: 32, side: .right)
        let pass = NotchMascotMotion.path(for: .lap, on: track)
        let jumps = pass.keyTimes.indices.dropFirst().filter { pass.keyTimes[$0] == pass.keyTimes[$0 - 1] }
        suite.expect(jumps.contains { abs(pass.x[$0] - pass.x[$0 - 1]) > track.width },
                     "a mirrored lap changes ends offstage without a cross-screen frame")
        let short = CGRect(x: -900, y: 100, width: 800, height: 733)
        suite.expect(NotchLockScreenLayout.rowFrame(in: short) != nil && NotchLockScreenLayout.playerFrame(in: short) == nil,
                     "a row can fit when the player is one point short")
        let exact = CGRect(x: -900, y: 100, width: 800, height: 734)
        suite.expect(NotchLockScreenLayout.playerFrame(in: exact) == CGRect(x: -730, y: 350, width: 460, height: 190),
                     "at minimum height the player uses display-relative login clearance")
    }

    private static func watch(_ suite: TestSuite) {
        suite.expect(NotchWatchSupport.parse("−1 234.567,89", decimalSeparator: ".") == -1234567.89,
                     "mixed marks use the last decimal mark even with a space and a typographic sign")
        suite.expect(NotchWatchSupport.parse("0,125") == 0.125 && NotchWatchSupport.parse("1,125") == 1125,
                     "zero distinguishes a fraction from grouping")
        suite.expect(NotchWatchSupport.parse("1.2,3.4") == nil, "multiple decimal points remain invalid")
        suite.expect(NotchWatchSupport.sameFingerprint([0, 2, 4, 6], [1, 1, 5, 6])
                     && !NotchWatchSupport.sameFingerprint([0, 2, 4, 6], [1, 1, 5, 7])
                     && !NotchWatchSupport.sameFingerprint([0], [255]), "watch noise tolerates three single-level changes")
    }

    private static func cards(_ suite: TestSuite) {
        let tiles = NotchAgentSupport.tiles(cards: [.spend, .trend, .limits, .resets, .live], providers: [.codex, .claude],
                                            codexAccounts: ["two", "one"], claudeAccount: "three")
        let rows = NotchAgentSupport.rows(tiles, width: 390)
        suite.expect(rows.map(\.count) == [1, 1, 2, 2, 1] && tiles.compactMap(\.accountID) == ["two", "one", "three"],
                     "a chart breaks pairing without changing provider or account order")
        suite.expect(NotchAgentSupport.rows(tiles, width: 389).count == tiles.count && tiles.last?.idleProviderCount == 2,
                     "a narrow layout keeps both idle providers on the live card")

        let now = Date(timeIntervalSinceReferenceDate: 100)
        func limits(_ provider: AgentProvider, _ kind: AgentLimitWindow.Kind, _ used: Double) -> AgentLimits {
            let window = AgentLimitWindow(id: "fixture", kind: kind, minutes: nil, scope: nil,
                                          usedPercent: used, resetsAt: nil)
            return AgentLimits(provider: provider, windows: [window], observedAt: now, source: .sessionLog)
        }
        var snapshot = AgentUsageSnapshot()
        snapshot.limits = [.codex: limits(.codex, .session, 99), .claude: limits(.claude, .weekly, 1)]
        suite.expect(NotchAgentSupport.restingLimit(snapshot, focus: .weekly, now: now)?.provider == .claude,
                     "one chosen window overrides more heavily used fallback windows on other accounts")
        snapshot.limits[.codex] = limits(.codex, .weekly, 1)
        suite.expect(NotchAgentSupport.restingLimit(snapshot, focus: .session, now: now)?.provider == .claude,
                     "equal fallback windows use provider order independent of dictionary iteration")
    }

    private static func battery(_ suite: TestSuite) {
        var tracker = NotchAccessoryBatteryState()
        func sample(_ name: String, _ value: Int, _ time: Double) -> Int {
            let device = PeripheralBatteryDevice(id: name, name: name, percent: value, kind: .mouse)
            return tracker.consume(.init(devices: [device], observedAt: [name: time]), observedAfter: 1).count
        }
        let alerts = [sample(" Mouse ", 19, 1), sample("mouse", 25, 1), sample("mouse", 18, 2),
                      sample("mouse", 25, 3), sample("Mouse", 20, 4), sample("Mouse", 19, 5)]
        suite.expect(alerts == [0, 0, 0, 0, 1, 0], "a stale recovery from another sampler cannot rearm a low battery")
    }

    private static func displays(_ suite: TestSuite) {
        let frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let windows = [
            NotchAppFullscreen.WindowInfo(number: 2, ownerPID: 42, layer: 0, alpha: 1, bounds: frame.insetBy(dx: 20, dy: 20)),
            NotchAppFullscreen.WindowInfo(number: 3, ownerPID: 7, layer: 0, alpha: 1, bounds: frame)
        ]
        let result = NotchAppFullscreen.coveredDisplays(windows: windows, frontmostPID: 42, ownPID: 9,
                                                        displays: [1: frame], menuBarHidden: false, confirmed: [3])
        suite.expect(result.displays.isEmpty && result.confirmed == [3],
                     "a covered background window retains confirmation without hiding the foreground island")
    }
}
