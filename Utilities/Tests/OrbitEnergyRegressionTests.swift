// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 2026-12-20. Exercise accessory precedence and demand transitions.

import Foundation

enum OrbitEnergyRegressionTests {
    private final class Reader: PeripheralBluetoothReading {
        var cancels = 0
        func start() {}
        func cancel() { cancels += 1 }
    }

    static func run(_ suite: TestSuite) {
        let existing = PeripheralBatteryDevice(id: "profiler", name: "Keys", percent: 40, kind: .keyboard)
        let readings: [BluetoothBatteryReading] = [
            .init(id: "1", name: " KEYS\n", percent: 1),
            .init(id: "1", name: "Other", percent: 5),
            .init(id: "2", name: "Other", percent: 101),
            .init(id: "2", name: " \n", percent: 2),
            .init(id: "2", name: " Other ", percent: 100),
            .init(id: "2", name: "Mouse", percent: 23),
            .init(id: "3", name: "Mouse", percent: 0)
        ]
        let merged = PeripheralBatterySupport.mergingBluetoothReadings(
            readings, into: [existing], knownKinds: ["other": .trackpad])
        suite.expect(merged == [
            .init(id: "BluetoothGATT:3", name: "Mouse", percent: 0, kind: .mouse),
            existing,
            .init(id: "BluetoothGATT:2", name: " Other ", percent: 100, kind: .trackpad)
        ], "valid IDs precede name checks, invalid readings reserve nothing, and percentages sort inclusively")

        let queue = DispatchQueue(label: "energy.test.reader")
        var now = 1.0
        var readers: [Reader] = []
        var completions: [([BluetoothBatteryReading]) -> Void] = []
        let sampler = PeripheralBatterySampler(
            bluetoothQueue: queue, readFast: { [] }, readProfiler: { _ in Data() },
            makeBluetoothRead: { _, _, completion in
                let reader = Reader()
                readers.append(reader)
                completions.append(completion)
                return reader
            }, currentTime: { now })
        sampler.setEnabled(true)
        _ = sampler.sample(now: now)
        queue.sync {}
        sampler.setEnabled(true)
        sampler.setEnabled(false)
        sampler.setEnabled(false)
        sampler.setEnabled(true)
        _ = sampler.sample(now: now)
        queue.sync {
            suite.expect(readers.map(\.cancels) == [1, 0], "only the interrupted reader is cancelled, once")
            completions.first?([readings[0]])
            completions.last?([readings[6]])
        }
        for (time, expected) in [(300.99, [0]), (301.0, [])] {
            sampler.setEnabled(false)
            now = time
            sampler.setEnabled(true)
            let result = sampler.sample(now: now)
            suite.expect(result.devices.map(\.percent) == expected, "pause at age \(time - 1) honours cache expiry")
        }
        queue.sync {}
        sampler.setEnabled(false)
        queue.sync {}
    }
}
