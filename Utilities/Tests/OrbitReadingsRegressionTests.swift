// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitReadingsRegressionTests {
    static func run(_ suite: TestSuite) {
        var gate = DiskAlertGate()
        func time(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }
        func next(_ free: UInt64, at seconds: Int, volume: String = "A") -> DiskAlertGate.Alert? {
            let disk = DiskDeviceReading(id: volume, name: volume, mountPath: "/\(volume)",
                                         totalBytes: 10_000_000_000, freeBytes: free,
                                         usedBytes: 10_000_000_000 - free,
                                         isInternal: false, isRemovable: true, isEjectable: true)
            return gate.next(from: DiskReading(devices: [disk]), threshold: 10, now: time(seconds))
        }

        let warning: UInt64 = 700_000_000, urgent: UInt64 = 100_000_000
        guard let first = next(warning, at: 0) else { return suite.expect(false, "missing warning") }
        gate.finish(first, accepted: true, now: time(5))
        guard let escalation = next(urgent, at: 6) else { return suite.expect(false, "missing escalation") }
        gate.finish(escalation, accepted: false, now: time(10))
        gate.finish(escalation, accepted: true, now: time(11))
        if let other = next(urgent, at: 20, volume: "B") {
            gate.finish(other, accepted: true, now: time(20))
        } else {
            suite.expect(false, "another volume is independent of a denied escalation")
        }
        suite.expect(next(urgent, at: 21, volume: "B") == nil, "volume B has its own accepted cooldown")
        suite.expect(next(urgent, at: 69) == nil, "the retry delay runs from delivery completion")
        suite.expect(next(warning, at: 70) == nil, "denied escalation preserves the original warning cooldown")
        guard let retry = next(urgent, at: 70) else {
            return suite.expect(false, "duplicate completion cannot suppress the one-minute retry")
        }
        gate.finish(retry, accepted: true, now: time(80))
        suite.expect(next(urgent, at: 21_619, volume: "B") == nil, "volume A's retry preserves B's cooldown")
        suite.expect(next(urgent, at: 21_620, volume: "B") != nil, "each volume expires independently")
        suite.expect(next(urgent, at: 21_679) == nil, "accepted escalation replaces the earlier deadline")
        suite.expect(next(urgent, at: 21_680)?.isCritical == true, "escalation expires at six hours exactly")
    }
}
