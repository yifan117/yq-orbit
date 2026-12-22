// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
import AppKit

// The simulation uses a private notification centre and in-memory preferences.
enum DefaultsKey {
    static let bluetoothSleepEnabled = "bluetoothSleepEnabled"
    static let bluetoothSleepRestoreOnWake = "bluetoothSleepRestoreOnWake"
    static let bluetoothSleepRestorePending = "bluetoothSleepRestorePending"
}

enum AppFeature {
    case bluetoothSleep
    var isAvailable: Bool { fatalError("Do not resolve live settings in a simulation") }
}

final class Simulation: BluetoothSleepEnvironment {
    var supported = true
    let events = NotificationCenter()
    var power = false
    var pending = false
    var restore = false
    var enabled = true
    var reads = 0
    var writes: [Bool] = []
    var service: BluetoothSleepService!

    func connect(supported: Bool = true) {
        self.supported = supported
        service = BluetoothSleepService(self)
    }

    func readPower() -> Bool { reads += 1; return power }
    func writePower(_ value: Bool) { writes.append(value); power = value }

    func sleep() { events.post(name: NSWorkspace.willSleepNotification, object: nil) }
    func wake() { events.post(name: NSWorkspace.didWakeNotification, object: nil) }
}

@main
struct RadioChecks {
    static func main() {
        for bits in 0..<64 {
            let rig = Simulation()
            let initiallyOn = bits & 1 != 0
            let restore = bits & 2 != 0
            let userPoweredOn = bits & 4 != 0
            let relaunch = bits & 8 != 0
            let disable = bits & 16 != 0
            let supported = bits & 32 != 0
            rig.connect(supported: supported)
            rig.power = initiallyOn
            rig.restore = restore
            rig.service.syncWithPreferences()
            rig.service.syncWithPreferences()
            precondition(rig.reads == 0)
            rig.sleep()
            let owed = initiallyOn && supported && restore
            precondition(rig.pending == owed)
            precondition(rig.power == (initiallyOn && !supported))
            precondition(rig.reads == (supported ? 1 : 0))
            if userPoweredOn { rig.power = true }
            if relaunch {
                rig.service.stop()
                rig.service = nil
                rig.connect(supported: supported)
            }
            rig.enabled = !disable
            if relaunch || disable { rig.service.syncWithPreferences() }
            rig.wake()
            rig.wake()
            precondition(!rig.pending)
            precondition(rig.reads == (supported ? 1 : 0) + (owed ? 1 : 0))
            var expected: [Bool] = initiallyOn && supported ? [false] : []
            if owed && !userPoweredOn { expected.append(true) }
            precondition(rig.writes == expected)
            if !disable { rig.service.stop() }
            let reads = rig.reads
            rig.sleep()
            rig.wake()
            precondition(rig.reads == reads && rig.writes == expected)
            rig.service = nil
        }
        print("64 Bluetooth sleep, wake and recovery scenarios passed")
    }
}
