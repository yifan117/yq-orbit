// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import ApplicationServices
import Foundation

enum OrbitGeometryRegressionTests {
    static func run(_ suite: TestSuite) {
        let symbol = NotchAccessorySupport.symbol(for:name:)
        suite.expect(symbol(.device, "AIRPODS pro with AirPods MAX") == "airpodsmax"
                     && symbol(.audio, "AirPods Pro 2") == "airpodspro"
                     && symbol(.audio, "AirPods") == "airpods",
                     "specific audio models win regardless of name order or case")
        suite.expect(symbol(.mouse, "AirPods Pro") == "computermouse"
                     && symbol(.device, "Travel Track Pad") == "rectangle.and.hand.point.up.left"
                     && symbol(.audio, "Keyboard") == "headphones",
                     "only generic devices infer their category from the product name")

        let meeting = NotchCalendarSupport.firstMeetingURL(in:)
        suite.expect(meeting("  zoommtg://zoom.us/join?confno=123&amp;pwd=abc\n")?.absoluteString
                     == "zoommtg://zoom.us/join?confno=123&pwd=abc", "preserve native schemes and decode query separators")
        suite.expect(meeting("meet.google.com/abc-defg-hij")?.scheme == "https"
                     && meeting(" \n ") == nil, "bare meeting addresses gain HTTPS, blank fields stay empty")
        suite.expect(meeting("https://example.com/a then https://zoom.us/j/123?pwd=abc and https://zoom.us/j/456")?.absoluteString
                     == "https://zoom.us/j/123?pwd=abc", "skip unrelated links and stop before trailing prose")

        let bounds = CGRect(x: -20, y: 4, width: 400, height: 180)
        var row: [String: Any] = [kCGWindowOwnerPID as String: 42, kCGWindowNumber as String: 91,
                                  kCGWindowLayer as String: -1, kCGWindowBounds as String: bounds.dictionaryRepresentation]
        let window = NotchAppFullscreen.window(from:ownerPID:)
        suite.expect(window(row, 42) == .init(number: 91, ownerPID: 42, layer: -1, alpha: 1, bounds: bounds)
                     && window(row, 41) == nil, "owner filtering preserves negative coordinates and the default alpha")
        row[kCGWindowAlpha as String] = 0
        suite.expect(window(row, nil)?.alpha == 0, "a transparent window stays transparent")
        for key in [kCGWindowOwnerPID, kCGWindowNumber, kCGWindowLayer, kCGWindowBounds] {
            var bad = row
            bad[key as String] = "invalid"
            suite.expect(window(bad, nil) == nil, "invalid required window field \(key) discards that row")
        }

        var scan = NotchStatusItemOwners.Discovery()
        scan.record(pid: 9, isHost: true, result: .noValue, hasBar: false, previous: [])
        scan.record(pid: 8, isHost: false, result: .cannotComplete, hasBar: false, previous: [8])
        scan.record(pid: 7, isHost: false, result: .attributeUnsupported, hasBar: true, previous: [7])
        scan.record(pid: 6, isHost: false, result: .success, hasBar: true, previous: [])
        suite.expect(scan.owners == [9, 8, 6] && scan.hosts == [9],
                     "host, retained and confirmed owners preserve order, unsupported owners retire")
        func frames() -> [CGRect]? {
            scan.frames(windows: [Int](), modernBar: bounds, extras: { _ in [] },
                        children: { _ in [] }, frame: { _ in nil }, role: { _ in nil })
        }
        suite.expect(frames() == [], "a known owner with a transient failure needs no new host")
        scan.record(pid: 5, isHost: false, result: .success, hasBar: false, previous: [])
        suite.expect(frames() == nil, "a missing value on a successful read requires coverage on a modern bar")
    }
}
