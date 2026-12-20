// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: isolate numeric address resolution from interface enumeration.

import Combine
import Darwin
import Foundation
import SystemConfiguration

/// View-owned. Every reading comes from the local interface list, so no
/// request leaves the machine and there is no provider to name.
final class NetworkAddressService: ObservableObject {
    @Published private(set) var localAddresses: [String] = []

    func refreshLocalAddresses() {
        let addresses = Self.readLocalAddresses()
        guard addresses != localAddresses else { return }
        localAddresses = addresses
    }

    func cancel() {
        localAddresses = []
    }

    static func includesLocalAddress(name: String, flags: UInt32, family: Int32) -> Bool {
        family == AF_INET && flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING)
            && MetricFormat.includeNetworkInterface(name)
    }

    static func readLocalAddresses() -> [String] {
        let names = connectionNames()
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        // Consume the linked list while its storage belongs to this call.
        guard let first else { return [] }
        let interfaces = sequence(first: first) { $0.pointee.ifa_next }
        var unique = Set<String>()
        for pointer in interfaces {
            let entry = pointer.pointee
            guard entry.ifa_addr != nil else { continue }
            let name = String(cString: entry.ifa_name)
            guard let ip = numericHost(for: entry, name: name) else { continue }
            unique.insert(names[name].map { "\(ip) (\($0))" } ?? ip)
        }
        return unique.sorted()
    }

    private static func numericHost(for entry: ifaddrs, name: String) -> String? {
        guard let address = entry.ifa_addr else { return nil }
        let socket = address.pointee
        guard includesLocalAddress(name: name, flags: entry.ifa_flags,
                                   family: Int32(socket.sa_family)) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = getnameinfo(address, socklen_t(socket.sa_len), &buffer, socklen_t(buffer.count),
                                 nil, 0, NI_NUMERICHOST)
        return result == 0 ? String(cString: buffer) : nil
    }

    /// The system's own name per interface ("Wi-Fi", "Ethernet"), keyed by BSD
    /// name. An interface the system has no name for keeps no tag.
    private static func connectionNames() -> [String: String] {
        var names: [String: String] = [:]
        for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let display = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            else { continue }
            names[bsd] = display
        }
        return names
    }
}
