// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 2026-12-20. Test journal and rollback decisions without HID access.

import Foundation

typealias Entry = MouseAccelerationRecoveryEntry
typealias Journal = MouseAccelerationRecoveryJournal
typealias Identity = MouseAccelerationDeviceIdentity

struct IOHIDServiceClient {
    let id: UInt64
    let identity: Identity
    let mouse: Bool
}

enum MouseAccelerationGuard {
    static var available = true
    struct Handle {
        func stop() -> Bool { true }
    }

    static func start() -> Handle? { available ? Handle() : nil }
}

final class DeviceFixture {
    var client: [IOHIDServiceClient]?
    var recoveryGuard: MouseAccelerationGuard.Handle?
    func pauseAndRestore() { MouseAccelerationRecovery.calls.append("pause") }
}

enum MouseAccelerationRecovery {
    static var calls: [String] = []
    static var journal = Journal(bootTime: 1, entries: [])
    static var writable = true
    static var canApply = true
    static var canRestore = true

    static func services(using client: [IOHIDServiceClient]) -> [IOHIDServiceClient]? { client }
    static func isMouse(_ service: IOHIDServiceClient) -> Bool { service.mouse }
    static func identity(of service: IOHIDServiceClient) -> Identity? { service.identity }
    static func registryID(of service: IOHIDServiceClient) -> UInt64? { service.id }
    static func journalForMutation() -> Journal? { journal }

    static func captureEntry(for service: IOHIDServiceClient, registryID: UInt64, identity: Identity) -> Entry? {
        calls.append("capture")
        return Entry(registryID: registryID, identity: identity, key: MouseAccelerationSupport.linearScalingKey,
                     original: .init(rawValue: 0, isBoolean: true))
    }

    static func record(_ entry: Entry, in state: inout Journal) -> Bool {
        calls.append("record")
        guard writable else { return false }
        state.upsert(entry)
        journal = state
        return true
    }

    static func remove(registryID: UInt64, from state: inout Journal) -> Bool {
        calls.append("remove")
        state.remove(registryID: registryID)
        journal = state
        return true
    }

    static func applyTarget(for entry: Entry, to service: IOHIDServiceClient) -> Bool {
        precondition(journal.entries.contains(entry), "changed a device before saving its original value")
        calls.append("apply")
        return canApply
    }

    static func restore(_ entry: Entry, on service: IOHIDServiceClient) -> Bool {
        calls.append("restore")
        return canRestore
    }
}

@main
enum DeviceChecks {
    static func main() {
        typealias Store = MouseAccelerationRecovery
        func device(_ id: UInt64, _ serial: String, mouse: Bool = true) -> IOHIDServiceClient {
            let identity = Identity(vendorID: nil, productID: nil, locationID: nil, transport: nil,
                                    physicalUniqueID: nil, serialNumber: serial)
            return IOHIDServiceClient(id: id, identity: identity, mouse: mouse)
        }
        func check(_ devices: [IOHIDServiceClient], _ expected: [String], line: Int = #line) {
            Store.calls = []
            let service = DeviceFixture()
            service.client = devices
            service.applyLinearMode()
            precondition(Store.calls == expected, "line \(line): \(Store.calls) != \(expected)")
        }

        let original = device(1, "A")
        let moved = device(2, "A")
        let duplicate = device(3, "A")
        let trackpad = device(4, "A", mouse: false)
        MouseAccelerationGuard.available = false
        check([original], [])
        MouseAccelerationGuard.available = true
        Store.writable = false
        check([original], ["capture", "record"])
        Store.writable = true
        check([trackpad, original], ["capture", "record", "apply"])
        check([original], ["apply"])
        check([moved, device(1, "B")], [])
        MouseAccelerationGuard.available = false
        check([original], ["pause"])
        MouseAccelerationGuard.available = true

        let entry = Store.journal.entries[0]
        func restoreID(_ devices: [IOHIDServiceClient], reserved: Set<UInt64> = [1]) -> UInt64? {
            let index = Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
            return Store.service(for: entry, in: devices, servicesByID: index, reservedRegistryIDs: reserved)?.id
        }
        precondition(restoreID([original, duplicate]) == 1)
        precondition(restoreID([moved, trackpad]) == 2)
        precondition(restoreID([moved, duplicate]) == nil)
        precondition(restoreID([moved, duplicate], reserved: [1, 3]) == 2)

        Store.canApply = false
        Store.canRestore = false
        check([original], ["apply", "restore"])
        precondition(Store.journal.entries == [entry])
        Store.canRestore = true
        check([original], ["apply", "restore", "remove"])
        precondition(Store.journal.entries.isEmpty)
        print("Orbit input device checks passed")
    }
}
