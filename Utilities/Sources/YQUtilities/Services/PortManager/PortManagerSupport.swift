// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20: share endpoint splitting across local links and wildcard detection.

import Foundation

struct PortManagerEntry: Identifiable, Equatable {
    let port: Int
    let protocolName: String
    let address: String
    let pid: Int32
    let processName: String
    let startedAt: UInt64?
    var id: String { "\(protocolName)-\(port)-\(pid)-\(address)" }
}

enum PortManagerSupport {
    private static func hostPart(_ address: String) -> String? {
        address.lastIndex(of: ":").map { String(address[..<$0]) }
    }

    static func browserURL(for entry: PortManagerEntry) -> URL? {
        guard entry.protocolName == "TCP", (1...65535).contains(entry.port),
              let host = hostPart(entry.address), !host.isEmpty else { return nil }
        let local = ["*": "localhost", "0.0.0.0": "127.0.0.1", "[::]": "[::1]", "::": "[::1]"]
        var destination = URLComponents()
        destination.scheme = "http"
        destination.host = local[host] ?? host
        destination.port = entry.port
        return destination.url
    }
    /// Keep TCP limited to listeners while including bound UDP sockets, which
    /// have no LISTEN state on macOS.
    static let lsofArguments = ["-nP", "+c0", "-iTCP", "-sTCP:LISTEN", "-iUDP", "-F", "pcnPT"]

    /// Whether an lsof endpoint such as `*:3000` or `127.0.0.1:3000` is bound
    /// to every interface rather than one specific address. A wildcard bind
    /// accepts connections from other machines on the network unless a
    /// firewall stops them, so it is worth pointing out.
    static func listensOnAllInterfaces(_ endpoint: String) -> Bool {
        guard let host = hostPart(endpoint) else { return false }
        return ["*", "0.0.0.0", "::", "[*]", "[0.0.0.0]", "[::]"].contains(host)
    }

    static func parseLsof(_ text: String) -> [PortManagerEntry] {
        var process: Int32 = 0
        var command = ""
        var transport = "TCP"
        var seen = Set<Binding>()
        var entries: [PortManagerEntry] = []

        for field in text.split(separator: "\n") {
            let value = field.dropFirst()
            switch field.first {
            case "p": process = Int32(value) ?? 0
            case "c": command = String(value)
            case "P": transport = String(value)
            case "n" where process > 0:
                guard let socket = Binding(value, pid: process, transport: transport),
                      seen.insert(socket).inserted else { continue }
                entries.append(PortManagerEntry(port: socket.port, protocolName: transport,
                                                address: socket.endpoint, pid: process,
                                                processName: command, startedAt: nil))
            default: break
            }
        }
        return entries.sorted { ($0.port, $0.processName) < ($1.port, $1.processName) }
    }

    private struct Binding: Hashable {
        let pid: Int32
        let transport: String
        let endpoint: String
        let port: Int

        init?(_ address: Substring, pid: Int32, transport: String) {
            // Connected sockets end with their peer's port.
            guard !address.contains("->"),
                  let suffix = address.split(separator: ":").last,
                  let number = Int(suffix), number > 0 else { return nil }
            self.pid = pid
            self.transport = transport
            endpoint = String(address)
            port = number
        }
    }
}
