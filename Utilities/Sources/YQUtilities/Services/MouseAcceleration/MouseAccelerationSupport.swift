// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Separate device ownership decisions from HID writes and use a token-bound retry cursor.

import Foundation

struct MouseAccelerationDeviceIdentity: Codable, Equatable {
    let vendorID: Int64?
    let productID: Int64?
    let locationID: Int64?
    let transport: String?
    let physicalUniqueID: String?
    let serialNumber: String?

    func matches(_ other: MouseAccelerationDeviceIdentity) -> Bool {
        if let physicalUniqueID, let otherID = other.physicalUniqueID {
            return physicalUniqueID == otherID
        }
        if let serialNumber, let otherSerial = other.serialNumber {
            return serialNumber == otherSerial
        }
        return vendorID == other.vendorID
            && productID == other.productID
            && locationID == other.locationID
            && transport == other.transport
    }

    var canMatchAcrossRegistryIDs: Bool {
        physicalUniqueID != nil
            || serialNumber != nil
            || ((vendorID ?? 0) > 0 && (productID ?? 0) > 0 && (locationID ?? 0) > 0)
    }
}

struct MouseAccelerationStoredValue: Codable, Equatable {
    let rawValue: Int64
    let isBoolean: Bool
}

struct MouseAccelerationRecoveryEntry: Codable, Equatable {
    let registryID: UInt64
    let identity: MouseAccelerationDeviceIdentity
    let key: String
    let original: MouseAccelerationStoredValue
}

struct MouseAccelerationRecoveryJournal: Codable, Equatable {
    let bootTime: Int64
    var entries: [MouseAccelerationRecoveryEntry]

    func entry(registryID: UInt64,
               identity: MouseAccelerationDeviceIdentity) -> MouseAccelerationRecoveryEntry? {
        entries.first { $0.registryID == registryID && $0.identity.matches(identity) }
    }

    func entriesToRestore(preserving connectedDevices: [UInt64: MouseAccelerationDeviceIdentity])
        -> [MouseAccelerationRecoveryEntry] {
        entries.filter { entry in
            guard let identity = connectedDevices[entry.registryID] else { return true }
            return !entry.identity.matches(identity)
        }
    }

    enum Ownership {
        case existing(MouseAccelerationRecoveryEntry)
        case available
        case unresolved
    }

    // The original value must survive hotplug and registry ID reuse. An
    // exact match takes precedence even if another entry shares a serial.
    func ownership(of id: UInt64, identity: MouseAccelerationDeviceIdentity) -> Ownership {
        var blocked = false
        for entry in entries {
            if entry.registryID == id {
                if entry.identity.matches(identity) { return .existing(entry) }
                blocked = true
            } else if identity.canMatchAcrossRegistryIDs && entry.identity.matches(identity) {
                blocked = true
            }
        }
        return blocked ? .unresolved : .available
    }

    mutating func upsert(_ entry: MouseAccelerationRecoveryEntry) {
        entries.removeAll { $0.registryID == entry.registryID }
        entries.append(entry)
        entries.sort { $0.registryID < $1.registryID }
    }

    mutating func remove(registryID: UInt64) {
        entries.removeAll { $0.registryID == registryID }
    }
}

/// A short settling window after hotplug, never a repeating idle timer.
struct MouseAccelerationReapplySchedule {
    private static let intervals: [TimeInterval] = [0, 0.25, 0.75, 1.5, 2.5]
    private var pending: (token: UUID, index: Int)?

    mutating func restart() -> UUID {
        let token = UUID()
        pending = (token, 0)
        return token
    }

    func isCurrent(_ token: UUID) -> Bool {
        pending?.token == token
    }

    mutating func nextDelay(for token: UUID) -> TimeInterval? {
        guard let cursor = pending, cursor.token == token else { return nil }
        guard cursor.index < Self.intervals.count else {
            cancel()
            return nil
        }
        // Keep the token live through the last scheduled callback.
        pending = (token, cursor.index + 1)
        return Self.intervals[cursor.index]
    }

    mutating func cancel() {
        pending = nil
    }
}

enum MouseAccelerationSupport {
    static let linearScalingKey = "HIDUseLinearScalingMouseAcceleration"
    static let pointerAccelerationTypeKey = "HIDPointerAccelerationType"
    static let pointerAccelerationKey = "HIDPointerAcceleration"
    static let mouseAccelerationKey = "HIDMouseAcceleration"
    static let trackpadAccelerationType = "HIDTrackpadAcceleration"

    static func validatedRegistryID(_ value: UInt64?) -> UInt64? {
        guard let value, value != 0 else { return nil }
        return value
    }

    static func isRestorableKey(_ key: String) -> Bool {
        key == linearScalingKey || key == pointerAccelerationKey || key == mouseAccelerationKey
    }

    static func targetValue(for key: String,
                            originalIsBoolean: Bool) -> MouseAccelerationStoredValue {
        if key == linearScalingKey {
            return MouseAccelerationStoredValue(rawValue: 1, isBoolean: originalIsBoolean)
        }
        return MouseAccelerationStoredValue(rawValue: -1, isBoolean: false)
    }
}
