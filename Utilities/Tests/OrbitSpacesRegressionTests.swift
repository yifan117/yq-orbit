// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import ApplicationServices
import Foundation

enum OrbitSpacesRegressionTests {
    static func run(_ suite: TestSuite) {
        suite.run("Orbit window cycle tag fallback") {
            typealias Bridge = SwitcherFullscreenScopeTests.Bridge
            let saved = (Bridge.windowQuery, Bridge.windowServerTags, Bridge.getWindowTags)
            defer { (Bridge.windowQuery, Bridge.windowServerTags, Bridge.getWindowTags) = saved }
            Bridge.windowQuery = Bridge.windowServer
            Bridge.windowServerTags = [1: 1 << 18, 2: 1 << 45, 3: 0]
            var requests: [CGWindowID] = []
            Bridge.getWindowTags = { _, id, words, width in
                requests.append(id)
                suite.expect(width == UInt.bitWidth, "the tag API receives a bit count")
                words[0] = 1 << 18
                return id == 4 ? .failure : .success
            }
            let results = [1, 2, 3, 4].map { Bridge.isExcludedFromWindowCycle(CGWindowID($0)) }
            suite.expect(results == [true, false, true, false] && requests == [3, 4],
                         "trust nonzero batch tags, retry zero or absent tags, ignore partial failed reads")
        }

        suite.run("Orbit focus press delivery") {
            typealias Bridge = SwitcherActivationTests.Bridge
            let saved = Bridge.postEventRecord
            defer { Bridge.postEventRecord = saved }
            var psn = ProcessSerialNumber()
            psn.lowLongOfPSN = 37
            Bridge.postEventRecord = nil
            suite.expect(Bridge.postKeyPress(5, psn: &psn) == .failed, "missing transport cannot deliver a press")
            for failure: UInt8 in [1, 2, 0] {
                var sent: [UInt8] = []
                Bridge.postEventRecord = { target, bytes in
                    let type = bytes[8]
                    sent.append(type)
                    let data = UnsafeRawPointer(bytes)
                    let far = CGPoint(x: 300_000, y: 300_000)
                    suite.expect(target.pointee.lowLongOfPSN == 37 && bytes[4] == 0xf8 && bytes[0x3a] == 0x10
                                 && data.loadUnaligned(fromByteOffset: 0x3c, as: CGWindowID.self) == 0x12345678
                                 && data.loadUnaligned(fromByteOffset: 0x10, as: CGPoint.self) == far
                                 && data.loadUnaligned(fromByteOffset: 0x20, as: CGPoint.self) == far,
                                 "each event carries the same PSN, window and off-screen coordinates")
                    bytes[0x3c] = 0 // A mutable transport must not corrupt the release.
                    return type == failure ? .failure : .success
                }
                let result = Bridge.postKeyPress(0x12345678, psn: &psn)
                suite.expect(sent == (failure == 1 ? [1] : [1, 2])
                             && result == (failure == 1 ? .failed : failure == 2 ? .releaseFailed : .delivered),
                             "release only follows a delivered press, with its own failure outcome")
            }
        }
    }
}
