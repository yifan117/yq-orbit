// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation
import CoreGraphics

enum DefaultsKey {
    static let ddcVolumeStep = "step"
    static let ddcVolumeMinimum = "minimum"
    static let ddcVolumeMaximum = "maximum"
}

final class LocalProbe {
    enum Access { case enabled, unavailable }
    struct DispatchQueue {
        static let main = DispatchQueue()
        func async(_ block: () -> Void) { block() }
    }

    final class FanControlHardware {
        var failure: FanControlHardwareError?
        var telemetryReads = 0
        func readOnlySnapshot() throws -> FanControlSnapshot {
            if let failure { throw failure }
            return .empty
        }
        func telemetrySnapshot() throws -> FanControlSnapshot {
            telemetryReads += 1
            var result = FanControlSnapshot.empty
            result.fans = [.init(index: 0, actualRPM: 3000, minimumRPM: 0, maximumRPM: 0,
                                 targetRPM: 0, isManuallyControlled: false)]
            return result
        }
    }
    let probeQueue = DispatchQueue()
    var probeHardware: FanControlHardware?
    var accessState = Access.unavailable
    var snapshot = FanControlSnapshot.empty
    var error: FanControlErrorCode?

    static func check() {
        let probe = LocalProbe()
        let hardware = FanControlHardware()
        probe.probeHardware = hardware
        hardware.failure = .alreadyControlled
        probe.refreshLocalProbe()
        precondition(probe.error == .alreadyControlled && probe.snapshot.fans.first?.actualRPM == 3000)
        hardware.failure = .unsupported
        probe.refreshLocalProbe()
        precondition(probe.error == .unsupportedHardware && hardware.telemetryReads == 2)
        hardware.failure = .noFans
        probe.refreshLocalProbe()
        precondition(probe.error == .noFans && hardware.telemetryReads == 2 && probe.snapshot.fans.isEmpty)
        probe.accessState = .enabled
        hardware.failure = nil
        probe.refreshLocalProbe()
        precondition(probe.error == .noFans)
        print("Local fan probe passed")
    }
}

final class MonitorProbe {
    enum BrightnessBridge {
        typealias Transfer = (CFTypeRef, UInt32, UInt32, inout [UInt8], UInt32) -> Int32
        static var writeI2C: Transfer?
        static var readI2C: Transfer?
    }
    var pauses: [UInt32] = []
    var ends = 0
    func usleep(_ delay: UInt32) { pauses.append(delay) }
    func paceDDCCommand(for id: UInt32) {}
    func recordDDCCommandEnd(for id: UInt32) { ends += 1 }

    func check() {
        var writes = 0
        var reads = 0
        var accepted = true
        BrightnessBridge.writeI2C = { _, _, _, _, _ in
            writes += 1
            return accepted ? 0 : 1
        }
        BrightnessBridge.readI2C = { _, _, _, frame, _ in
            reads += 1
            guard reads == 3 else { return 1 }
            frame = [0x6e, 0x88, 2, 0, 0x10, 0, 0, 100, 0, 45]
            frame.append(frame.reduce(0x50, ^))
            return 0
        }
        func probe(_ current: () -> Bool = { true }) -> DDCProbe {
            ddcProbe(0x10, for: 7, service: NSObject(), chip: 0x37, classifyingChannel: true,
                     attempts: 3, whileCurrent: current)
        }
        precondition(probe() == .replied(current: 45, maximum: 100))
        precondition(writes == 4 && reads == 3 && ends == 1)
        precondition(pauses == [10000, 50000, 20000, 10000, 50000, 20000, 10000, 10000, 50000])
        precondition(probe() == .writeOnly && writes == 8 && reads == 6)
        accepted = false
        precondition(probe() == .dead && writes == 12 && reads == 6)
        accepted = true
        precondition(probe { writes == 12 } == .dead && writes == 13 && reads == 6 && ends == 4)
        print("Monitor channel probe passed")
    }
}
