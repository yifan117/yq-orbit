// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Added app-only system sampler fixtures.

enum DefaultsKey {
    static let menuBarDiskStyle = "unusedDiskStyle"
    static let networkSpeedUnit = "unusedSpeedUnit"
}

enum BreakdownKind { case cpu, gpu }
enum Fixture { static var now: TimeInterval = 0 }

extension ProcessUsageService {
    func check() {
        let first = ProcessUsage(pid: 23, name: "pid 23", value: 75, startedAt: 11)
        let second = ProcessUsage(pid: 23, name: "Editor", value: 60, startedAt: 12)
        let other = ProcessUsage(pid: 7, name: "Player", value: 80, startedAt: 9)
        let rows = Self.energyRows(cpu: [first, other], gpu: [second])
        precondition(rows == [ProcessUsage(pid: 23, name: "Editor", value: 100), other])

        func sample(_ kind: BreakdownKind, _ load: () -> [ProcessUsage]?) -> [ProcessUsage] {
            refresh(kind, limit: 5, now: Fixture.now, freshness: 1, load: load)
        }
        precondition(sample(.cpu) { rows } == rows)
        Fixture.now = 1
        precondition(sample(.cpu) { fatalError("fresh cache read") } == rows)
        Fixture.now = 2
        let value = sample(.cpu) {
            precondition(sample(.cpu) { fatalError("duplicate load") } == rows)
            precondition(sample(.gpu) { [other] } == [other])
            return nil
        }
        precondition(value == rows)
        Fixture.now = 18
        precondition(sample(.cpu) { nil } == rows)
        Fixture.now = 19
        precondition(sample(.cpu) { nil }.isEmpty)
        precondition(sample(.gpu) { [] }.isEmpty)
        precondition(sample(.gpu) { fatalError("empty result must be cached") }.isEmpty)
    }
}

extension DiskSampler {
    static func check() {
        var disk = Activity(time: 0, counters: DiskIOCounters(read: 50, written: 1))
        let first = disk.update(.init(read: 1, written: 31), at: 15)
        precondition(first.0 == 0 && first.1 == 2)
        precondition(disk.update(.init(read: 90, written: 40), at: 31).0 == nil)
        let resumed = disk.update(.init(read: 100, written: 60), at: 33)
        precondition(resumed.0 == 5 && resumed.1 == 10)
        precondition(disk.totals == DiskIOCounters(read: 10, written: 50))

        var gate = DiskAlertGate()
        let start = Date(timeIntervalSince1970: 0)
        func device(_ id: String, _ free: UInt64) -> DiskDeviceReading {
            DiskDeviceReading(id: id, name: id, mountPath: id, totalBytes: 10_000_000_000, freeBytes: free,
                              usedBytes: 10_000_000_000 - free, isInternal: true, isRemovable: false,
                              isEjectable: false)
        }
        let exact = device("warning", 500_000_000)
        let urgent = device("urgent", 499_999_999)
        let disks = DiskReading(devices: [exact, urgent])
        let alert = gate.next(from: disks, threshold: 10, now: start)!
        precondition(alert.isCritical && alert.name == urgent.name)
        precondition(gate.next(from: disks, threshold: 10, now: start)?.isCritical == false)
        gate.finish(alert, accepted: false, now: start)
        precondition(gate.next(from: disks, threshold: 10, now: start.addingTimeInterval(59)) == nil)
        precondition(gate.next(from: disks, threshold: 10, now: start.addingTimeInterval(60))?.name == urgent.name)
    }
}

extension PowerSampler {
    static func check() {
        let fields: [String: Any] = [
            "ExternalConnected": true, "AdapterDetails": ["Watts": 67],
            "CurrentCapacity": 1, "MaxCapacity": 3, "Voltage": 12000, "InstantAmperage": -500,
            "BatteryData": ["DesignCapacity": "100", "NominalChargeCapacity": "89"],
            "FullChargeCapacity": 91
        ]
        let notebook = decode(fields, installed: true)
        precondition(notebook.hasBattery && notebook.healthPercent == 89 && notebook.batteryWatts == -6)
        precondition(notebook.chargePercent == 33 && notebook.adapterMaxWatts == 67)
        let desktop = decode(fields, installed: false)
        precondition(!desktop.hasBattery && desktop.chargePercent == nil && desktop.adapterMaxWatts == 67)
        precondition(decode(nil, installed: true).isEmpty)
    }
}

extension SMCClient {
    private func call(_ request: inout SMCParamStruct) -> SMCParamStruct? {
        var reply = SMCParamStruct()
        switch request.data8 {
        case 5:
            precondition(request.key == Self.fourCC("#KEY") && request.keyInfo.dataSize == 4)
            reply.bytes.3 = 3
        case 8:
            reply.key = Self.fourCC(["PSTR", "TEMP", "PDTR"][Int(request.data32)])
        case 9:
            precondition(request.key != Self.fourCC("TEMP"), "filter before querying metadata")
            if request.key != Self.fourCC("PSTR") { reply.result = 1 }
            reply.keyInfo.dataSize = 4
            reply.keyInfo.dataType = Self.fourCC("flt ")
        default: fatalError("unexpected controller request")
        }
        return reply
    }

    static func check() {
        let client = SMCClient()
        let matches = client.keys { $0.hasPrefix("P") }
        precondition(matches.count == 1 && matches[0].name == "PSTR")
        precondition(matches[0].dataType == "flt " && matches[0].dataSize == 4)
        precondition(client.key(named: "PSTR")?.code == matches[0].code && client.key(named: "PDTR") == nil)
        precondition(MemoryLayout<SMCParamStruct>.stride == 80)
        precondition(fourCC("PSTR") == 0x50535452 && fourCCString(0x50443052) == "PD0R")
    }
}

ProcessUsageService().check()
DiskSampler.check()
PowerSampler.check()
SMCClient.check()
print("Orbit metrics sampler checks passed")
