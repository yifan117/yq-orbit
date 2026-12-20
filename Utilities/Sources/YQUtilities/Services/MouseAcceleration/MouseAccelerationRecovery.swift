// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Use transactional journal updates and stop matching at a second fallback device.
// YQ Software Solutions, 2026-12-20. Collect verified restores before pruning the journal and defer fallback property reads.

import Darwin
import Foundation
import HIDEventSystem

enum MouseAccelerationRecovery {
    private static let journalName = "MouseAccelerationRecovery.json"

    static func restorePending() -> Bool {
        guard let journal = loadJournal() else { return false }
        guard !journal.entries.isEmpty else { return true }
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        return restorePending(using: client)
    }

    static func restorePending(using client: IOHIDEventSystemClient,
                               preservingConnectedEntries: Bool = false) -> Bool {
        guard var journal = loadJournal(), let devices = services(using: client) else { return false }
        let indexed = devices.reduce(into: [UInt64: IOHIDServiceClient]()) { result, device in
            if let id = registryID(of: device) { result[id] = device }
        }
        let connected = preservingConnectedEntries ? indexed.compactMapValues(identity(of:)) : [:]
        // Reserve all original IDs for the entire pass. A successful restore
        // must not make its device eligible for a second entry's fallback.
        let reserved = Set(journal.entries.map(\.registryID))
        var restored = Set<UInt64>()
        for entry in journal.entriesToRestore(preserving: connected) {
            if let device = service(for: entry, in: devices, servicesByID: indexed, reservedRegistryIDs: reserved),
               restore(entry, on: device) {
                restored.insert(entry.registryID)
            }
        }
        journal.entries.removeAll { restored.contains($0.registryID) }
        return writeJournal(journal) && journal.entries.isEmpty
    }

    static func journalForMutation() -> MouseAccelerationRecoveryJournal? {
        loadJournal()
    }

    static func record(_ entry: MouseAccelerationRecoveryEntry,
                       in journal: inout MouseAccelerationRecoveryJournal) -> Bool {
        update(&journal) { $0.upsert(entry) }
    }

    static func remove(registryID: UInt64,
                       from journal: inout MouseAccelerationRecoveryJournal) -> Bool {
        update(&journal) { $0.remove(registryID: registryID) }
    }

    // Keep the in-memory view aligned with the durable journal even if
    // the store refuses the change.
    private static func update(_ journal: inout MouseAccelerationRecoveryJournal,
                               edit: (inout MouseAccelerationRecoveryJournal) -> Void) -> Bool {
        var candidate = journal
        edit(&candidate)
        guard writeJournal(candidate) else { return false }
        journal = candidate
        return true
    }

    static func hasPendingEntries() -> Bool {
        guard let url = journalURL,
              FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let journal = loadJournal() else { return true }
        return !journal.entries.isEmpty
    }

    static func services(using client: IOHIDEventSystemClient) -> [IOHIDServiceClient]? {
        IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]
    }

    static func registryID(of service: IOHIDServiceClient) -> UInt64? {
        let value = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value
        return MouseAccelerationSupport.validatedRegistryID(value)
    }

    static func identity(of service: IOHIDServiceClient) -> MouseAccelerationDeviceIdentity? {
        guard registryID(of: service) != nil else { return nil }
        return MouseAccelerationDeviceIdentity(
            vendorID: numberProperty("VendorID", of: service),
            productID: numberProperty("ProductID", of: service),
            locationID: numberProperty("LocationID", of: service),
            transport: stringProperty("Transport", of: service),
            physicalUniqueID: stringProperty("PhysicalDeviceUniqueID", of: service),
            serialNumber: stringProperty("SerialNumber", of: service)
        )
    }

    static func isMouse(_ service: IOHIDServiceClient) -> Bool {
        guard IOHIDServiceClientConformsTo(service,
                                           UInt32(kHIDPage_GenericDesktop),
                                           UInt32(kHIDUsage_GD_Mouse)) != 0 else {
            return false
        }
        let accelerationType = stringProperty(MouseAccelerationSupport.pointerAccelerationTypeKey,
                                              of: service)
        return accelerationType != MouseAccelerationSupport.trackpadAccelerationType
    }

    static func captureEntry(for service: IOHIDServiceClient,
                             registryID: UInt64,
                             identity: MouseAccelerationDeviceIdentity) -> MouseAccelerationRecoveryEntry? {
        func capture(_ key: String) -> MouseAccelerationRecoveryEntry? {
            storedValue(for: key, on: service).map {
                MouseAccelerationRecoveryEntry(registryID: registryID, identity: identity, key: key, original: $0)
            }
        }
        return capture(MouseAccelerationSupport.linearScalingKey) ?? capture(accelerationKey(for: service))
    }

    static func applyTarget(for entry: MouseAccelerationRecoveryEntry,
                            to service: IOHIDServiceClient) -> Bool {
        setAndVerify(MouseAccelerationSupport.targetValue(
                         for: entry.key,
                         originalIsBoolean: entry.original.isBoolean
                     ),
                     key: entry.key,
                     on: service)
    }

    static func restore(_ entry: MouseAccelerationRecoveryEntry,
                        on service: IOHIDServiceClient) -> Bool {
        setAndVerify(entry.original, key: entry.key, on: service)
    }

    private static var journalURL: URL? {
        PrivateFileStore.containerURL?.appendingPathComponent(journalName, isDirectory: false)
    }

    private static func loadJournal() -> MouseAccelerationRecoveryJournal? {
        guard let bootTime = currentBootTime(), let url = journalURL else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return MouseAccelerationRecoveryJournal(bootTime: bootTime, entries: [])
        }
        guard let data = try? Data(contentsOf: url),
              let journal = try? JSONDecoder().decode(MouseAccelerationRecoveryJournal.self,
                                                      from: data) else { return nil }
        guard journal.bootTime == bootTime else {
            try? FileManager.default.removeItem(at: url)
            return MouseAccelerationRecoveryJournal(bootTime: bootTime, entries: [])
        }
        var seen = Set<UInt64>()
        for item in journal.entries {
            guard MouseAccelerationSupport.validatedRegistryID(item.registryID) != nil,
                  MouseAccelerationSupport.isRestorableKey(item.key),
                  seen.insert(item.registryID).inserted else { return nil }
        }
        return journal
    }

    @discardableResult
    private static func writeJournal(_ journal: MouseAccelerationRecoveryJournal) -> Bool {
        guard let url = journalURL else { return false }
        do {
            if journal.entries.isEmpty {
                let manager = FileManager.default
                if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
                return true
            }
            guard let container = PrivateFileStore.containerURL,
                  PrivateFileStore.createDirectory(at: container) else { return false }
            return PrivateFileStore.write(try JSONEncoder().encode(journal), to: url)
        } catch {
            return false
        }
    }

    private static func currentBootTime() -> Int64? {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0,
              bootTime.tv_sec > 0 else { return nil }
        return Int64(bootTime.tv_sec)
    }

    private static func accelerationKey(for service: IOHIDServiceClient) -> String {
        if let key = stringProperty(MouseAccelerationSupport.pointerAccelerationTypeKey,
                                    of: service),
           key == MouseAccelerationSupport.pointerAccelerationKey
            || key == MouseAccelerationSupport.mouseAccelerationKey {
            return key
        }
        if storedValue(for: MouseAccelerationSupport.pointerAccelerationKey, on: service) != nil {
            return MouseAccelerationSupport.pointerAccelerationKey
        }
        return MouseAccelerationSupport.mouseAccelerationKey
    }

    private static func service(for entry: MouseAccelerationRecoveryEntry,
                                in services: [IOHIDServiceClient],
                                servicesByID: [UInt64: IOHIDServiceClient],
                                reservedRegistryIDs: Set<UInt64>) -> IOHIDServiceClient? {
        if let exact = servicesByID[entry.registryID],
           let liveIdentity = identity(of: exact),
           entry.identity.matches(liveIdentity) {
            return exact
        }
        guard entry.identity.canMatchAcrossRegistryIDs else { return nil }
        var candidate: IOHIDServiceClient?
        for service in services where isMouse(service) {
            guard let id = registryID(of: service), !reservedRegistryIDs.contains(id),
                  let identity = identity(of: service), entry.identity.matches(identity) else { continue }
            // A second plausible recipient makes restoration unsafe.
            guard candidate == nil else { return nil }
            candidate = service
        }
        return candidate
    }

    private static func storedValue(for key: String,
                                    on service: IOHIDServiceClient) -> MouseAccelerationStoredValue? {
        guard let value = IOHIDServiceClientCopyProperty(service, key as CFString),
              let number = value as? NSNumber else { return nil }
        return MouseAccelerationStoredValue(
            rawValue: number.int64Value,
            isBoolean: CFGetTypeID(value) == CFBooleanGetTypeID()
        )
    }

    private static func setAndVerify(_ value: MouseAccelerationStoredValue,
                                     key: String,
                                     on service: IOHIDServiceClient) -> Bool {
        if storedValue(for: key, on: service) == value { return true }
        guard IOHIDServiceClientSetProperty(service, key as CFString, cfValue(value)) == true else {
            return false
        }
        return storedValue(for: key, on: service) == value
    }

    private static func cfValue(_ value: MouseAccelerationStoredValue) -> CFTypeRef {
        if value.isBoolean {
            return value.rawValue == 0 ? kCFBooleanFalse : kCFBooleanTrue
        }
        return value.rawValue as CFNumber
    }

    private static func numberProperty(_ key: String,
                                       of service: IOHIDServiceClient) -> Int64? {
        (IOHIDServiceClientCopyProperty(service, key as CFString) as? NSNumber)?.int64Value
    }

    private static func stringProperty(_ key: String,
                                       of service: IOHIDServiceClient) -> String? {
        guard let value = IOHIDServiceClientCopyProperty(service, key as CFString) else {
            return nil
        }
        if let string = value as? String, !string.isEmpty { return string }
        return nil
    }
}
