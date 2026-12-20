// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ Software Solutions, 2026-12-20. Supply menu and device snapshots without AX or HID calls.

import Foundation

enum MouseNavigationKeys {
    struct Shortcut {
        let character: String
        let menuModifiers: UInt32 = 0
    }
}

final class AXUIElement {
    let key: String
    let enabled: Bool
    let children: [AXUIElement]
    init(_ key: String = "", enabled: Bool = true, children: [AXUIElement] = []) {
        self.key = key
        self.enabled = enabled
        self.children = children
    }
}

struct MenuFixture {
    let kAXMenuItemCmdCharAttribute = "key"
    let kAXMenuItemCmdModifiersAttribute = "modifiers"
    let kAXEnabledAttribute = "enabled"
    let kAXChildrenAttribute = "children"
    func AXUIElementSetMessagingTimeout(_ item: AXUIElement, _ timeout: Float) {}
    func attribute<T>(_ name: String, from item: AXUIElement, search: inout MenuSearch) -> T? {
        switch name {
        case kAXMenuItemCmdCharAttribute: return item.key as? T
        case kAXMenuItemCmdModifiersAttribute: return NSNumber(value: 0) as? T
        case kAXEnabledAttribute: return NSNumber(value: item.enabled) as? T
        case kAXChildrenAttribute: return item.children as? T
        default: fatalError("Unexpected menu attribute")
        }
    }

    func check() {
        let preferred = AXUIElement("[")
        let fallback = AXUIElement("b")
        let disabled = AXUIElement("[", enabled: false, children: [preferred])
        let branch = AXUIElement(children: [AXUIElement(children: [disabled, fallback])])
        let root = AXUIElement(children: [branch, preferred, AXUIElement("[")])
        var search = MenuSearch(shortcuts: [.init(character: "["), .init(character: "B")])
        findMenuItems(in: root, depth: 0, search: &search)
        precondition(search.visited == 6 && search.answeredInFull)
        precondition(search.enabledMatches[0] === preferred && search.enabledMatches[1] === fallback)
        precondition(search.disabledMatches[0].first === disabled)

        for size in [599, 600] {
            var limited = MenuSearch(shortcuts: [.init(character: "[")])
            let tree = AXUIElement(children: Array(repeating: fallback, count: size))
            findMenuItems(in: tree, depth: 0, search: &limited)
            precondition(limited.visited == 600 && limited.answeredInFull == (size == 599))
        }
    }
}

typealias IOHIDEventSystemClient = [IOHIDServiceClient]
typealias Entry = MouseAccelerationRecoveryEntry
typealias Journal = MouseAccelerationRecoveryJournal
typealias Identity = MouseAccelerationDeviceIdentity
struct IOHIDServiceClient {
    let id: UInt64
    let name: String
}

enum RecoveryFixture {
    static var journal = Journal(bootTime: 1, entries: [])
    static var attempts: [UInt64] = []
    static func loadJournal() -> Journal? { journal }
    static func writeJournal(_ value: Journal) -> Bool {
        journal = value
        return true
    }
    static func services(using client: IOHIDEventSystemClient) -> [IOHIDServiceClient]? { client }
    static func isMouse(_ service: IOHIDServiceClient) -> Bool { true }
    static func registryID(of service: IOHIDServiceClient) -> UInt64? { service.id }
    static func identity(of service: IOHIDServiceClient) -> Identity? {
        Identity(vendorID: nil, productID: nil, locationID: nil, transport: nil,
                 physicalUniqueID: nil, serialNumber: service.name)
    }
    static func setAndVerify(_ value: MouseAccelerationStoredValue, key: String, on service: IOHIDServiceClient) -> Bool {
        attempts.append(service.id)
        return service.id != 3
    }
    static func restore(_ entry: Entry, on service: IOHIDServiceClient) -> Bool {
        setAndVerify(entry.original, key: entry.key, on: service)
    }

    static func check() {
        let devices = [IOHIDServiceClient(id: 1, name: "A"), .init(id: 2, name: "B"), .init(id: 3, name: "C")]
        journal.entries = devices.map {
            Entry(registryID: $0.id, identity: identity(of: $0)!, key: MouseAccelerationSupport.linearScalingKey,
                  original: .init(rawValue: 0, isBoolean: true))
        }
        let reconnected = [devices[0], IOHIDServiceClient(id: 4, name: "B"), devices[2]]
        precondition(!restorePending(using: reconnected, preservingConnectedEntries: true))
        precondition(attempts == [4] && journal.entries.map(\.registryID) == [1, 3])
        precondition(!restorePending(using: devices))
        precondition(attempts == [4, 1, 3] && journal.entries.map(\.registryID) == [3])
        precondition(restorePending(using: [.init(id: 5, name: "C")]))
        precondition(attempts == [4, 1, 3, 5] && journal.entries.isEmpty)
    }
}

@main
enum PointingChecks {
    static func main() {
        MenuFixture().check()
        RecoveryFixture.check()
        print("Menu and recovery checks passed")
    }
}
