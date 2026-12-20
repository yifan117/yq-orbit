// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Deduplicate USB entries during discovery and stop at the first usable device class.
// Modified by YQ Software Solutions on 2026-12-20: decode USB properties and select the strongest available device identity.

import Foundation
import IOKit
import IOKit.usb

/// An external USB device plugged into the Mac.
struct ConnectedUSBDevice: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let vendorName: String?
    let vendorId: Int
    let productId: Int
    let locationId: UInt32
}

/// Samples connected external USB peripherals via IOKit on demand.
/// Only external, removable devices are reported (built-in peripherals,
/// internal sensors and root controllers are excluded).
final class USBDeviceSampler {
    func sample() -> [ConnectedUSBDevice] {
        for service in ["IOUSBHostDevice", kIOUSBDeviceClassName] {
            guard let query = IOServiceMatching(service) else { continue }
            var matches = io_iterator_t()
            guard IOServiceGetMatchingServices(kIOMainPortDefault, query, &matches) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(matches) }
            var devices: [ConnectedUSBDevice] = []
            var identifiers = Set<String>()
            while case let entry = IOIteratorNext(matches), entry != 0 {
                defer { IOObjectRelease(entry) }
                if let item = parseDevice(entry), identifiers.insert(item.id).inserted { devices.append(item) }
            }
            if !devices.isEmpty {
                return devices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
        return []
    }

    static func deduplicated(_ devices: [ConnectedUSBDevice]) -> [ConnectedUSBDevice] {
        var seenIDs = Set<String>()
        return devices.filter { seenIDs.insert($0.id).inserted }
    }

    private func parseDevice(_ entry: io_registry_entry_t) -> ConnectedUSBDevice? {
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }

        var entryID: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(entry, &entryID) != KERN_SUCCESS {
            entryID = 0
        }

        return Self.parseDevice(properties: dict, registryEntryID: entryID)
    }

    /// Pure parser for testability.
    static func parseDevice(properties dict: [String: Any],
                            registryEntryID: UInt64 = 0) -> ConnectedUSBDevice? {
        func flagged(_ key: String) -> Bool {
            if let number = dict[key] as? NSNumber { return number.boolValue }
            guard let text = dict[key] as? String else { return false }
            return ["yes", "1", "true"].contains(text.lowercased())
        }

        func label(_ fields: String...) -> String {
            for key in fields {
                if let text = dict[key] as? String {
                    return text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return ""
        }

        guard !flagged("Built-In"), !flagged("non-removable") else { return nil }
        // Infrastructure (hubs and display-mode billboards) is never a peripheral.
        switch (dict["bDeviceClass"] as? NSNumber)?.intValue {
        case 9, 17: return nil
        default: break
        }
        let vendor = (dict[kUSBVendorID as String] as? NSNumber ?? dict["idVendor"] as? NSNumber)?.intValue ?? 0
        let product = (dict[kUSBProductID as String] as? NSNumber ?? dict["idProduct"] as? NSNumber)?.intValue ?? 0
        guard vendor != 0 || product != 0 else { return nil }
        let name = label(kUSBProductString as String, "USB Product Name", "Product Name")
        let maker = label(kUSBVendorString as String, "USB Vendor Name", "Vendor Name")
        let location = (dict["locationID"] as? NSNumber)?.uint32Value ?? 0
        let serial = label(kUSBSerialNumberString as String)
        let identity: String
        switch (registryEntryID, serial, location) {
        case (0, "", 0): identity = name
        case (0, "", _): identity = "loc\(location)"
        case (0, _, _): identity = serial
        default: identity = String(registryEntryID)
        }
        return ConnectedUSBDevice(id: "\(vendor)-\(product)-\(identity)", name: name,
                                  vendorName: maker.isEmpty ? nil : maker,
                                  vendorId: vendor, productId: product, locationId: location)
    }
}
