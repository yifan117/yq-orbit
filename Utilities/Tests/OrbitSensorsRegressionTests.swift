// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitSensorsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Fixture = DiskCapacityTests.Fixture
        let saved = (Fixture.volumes, Fixture.importantReads, Fixture.metadataReads)
        defer { (Fixture.volumes, Fixture.importantReads, Fixture.metadataReads) = saved }
        let sampler = DiskCapacityTests.Sampler()
        var first = DiskCapacityTests.URL(path: "/Volumes/First")
        first.values.volumeAvailableCapacity = 12
        first.values.volumeIsEjectable = false
        var second = first
        second.path = "/Volumes/Second"
        second.values.volumeAvailableCapacity = 0
        Fixture.volumes = [first, second]
        var info = DiskCapacityTests.Sampler.DiskMetadata()
        info.wholeDisk = "disk7"
        info.bsdName = "disk7s1"
        info.ioCounterIDs = ["absent"]
        info.fileSystem = "APFS"
        sampler.metadataCache[first.path] = (info, 0, true)
        info.bsdName = "disk7s2"
        info.isInternal = true
        sampler.metadataCache[second.path] = (info, 0, true)

        let reading = sampler.sample(now: 1, refreshMetadata: false)
        let devices = reading.devices
        suite.expect(devices.map(\.id) == [second.path, first.path] && devices.map(\.freeBytes) == [0, 12],
                     "shared media preserve mount capacity and sort by resolved internal status")
        suite.expect(devices.map(\.isEjectable) == [false, true] && devices.map(\.bsdName) == ["disk7s2", "disk7s1"],
                     "only the external removable mount gains inferred ejectability")
        suite.expect(devices.allSatisfy { $0.ioCounterID == nil && $0.fileSystem == "APFS" }
                     && reading.uniqueIODevices.count == 1, "missing counters fall back to one physical device")
    }
}
