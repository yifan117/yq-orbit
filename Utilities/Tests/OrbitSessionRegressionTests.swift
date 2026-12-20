// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Added session control regression tests.

import Foundation

enum OrbitSessionRegressionTests {
    static func run(_ suite: TestSuite) {
        var gesture = CleaningUnlockCounter(requiredKeyCode: 53, threshold: 2, pressWindow: 6)
        func press(_ time: Double, _ code: Int64 = 53, repeatKey: Bool = false) -> Bool {
            gesture.registerKeyDown(code: code, time: time, isRepeat: repeatKey)
        }
        suite.expect(!press(0) && !press(5, 99, repeatKey: true) && press(6),
                     "a repeating unrelated key leaves the inclusive Escape window intact")
        suite.expect(!press(11, repeatKey: true) && !press(12.01) && gesture.progress == 1,
                     "auto-repeat cannot extend the window after the threshold")
        suite.expect(!press(13, 55) && gesture.progress == 0 && !press(14),
                     "a modifier ends the streak before the next Escape")

        let aux = CleaningSystemKeyEvent.auxiliaryControlButtonsSubtype
        let signed = Int(Int32(bitPattern: 0xffff_0b81))
        suite.expect(CleaningSystemKeyEvent.decode(subtype: aux, data1: signed)
                     == CleaningSystemKeyEvent(code: 75_535, isKeyDown: false, isRepeat: true),
                     "the high key field is unsigned even when the event payload is negative")
        suite.expect(CleaningSystemKeyEvent.decode(subtype: aux, data1: 0x0035_8a01) == nil,
                     "an unknown state byte cannot reset an Escape streak")

        var gate = CleaningMouseReleaseGate()
        gate.buttonDown(4)
        gate.buttonDown(4)
        suite.expect(!gate.requestDeactivation() && gate.buttonUp(4) && !gate.buttonUp(4),
                     "a repeated down needs one release and a duplicate release does nothing")
        gate.buttonDown(1)
        suite.expect(!gate.requestDeactivation() && gate.releaseWaitExpired()
                     && gate.deactivationPending && !gate.buttonUp(1),
                     "timeout forgets old presses without consuming the queued unlock")
        gate.buttonDown(0)
        suite.expect(!gate.buttonUp(1) && gate.buttonUp(0),
                     "a late release cannot finish a newer press")
        gate.reset()
        gate.buttonDown(0)
        suite.expect(!gate.releaseWaitExpired() && gate.pressedButtons == [0],
                     "a timeout without an unlock request leaves current presses alone")

        typealias Processes = CommandBarKillProcessOrderContract.Processes
        let processes = Processes()
        processes.entries = [42, 11].map {
            .init(pid: $0, name: "Agent", cpuPercent: 3, memoryBytes: 10)
        }
        for ascending in [false, true] {
            processes.sortAscending = ascending
            for column in [Processes.SortBy.name, .cpu, .memory, .pid] {
                processes.sortBy = column
                let expected: [pid_t] = column == .pid && !ascending ? [42, 11] : [11, 42]
                suite.expect(processes.sortedEntries.map(\.pid) == expected,
                             "only a descending PID sort reverses ties for identical process rows")
            }
        }
    }
}
