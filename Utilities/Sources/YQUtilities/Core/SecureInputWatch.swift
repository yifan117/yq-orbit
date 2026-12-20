// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import Carbon.HIToolbox
import Foundation
import IOKit

/// Tells its owner when macOS Secure Event Input turns on or off, without
/// polling. The flag has no notification of its own, but the window server
/// records its holder in the console users list on `IOResources`, and every
/// update of that list publishes a resource, which takes `IOResources` busy
/// and back. Measured on 27.2: one busy pair per change, plus a pair about
/// every ten seconds for unrelated updates. Each message rereads the flag,
/// about a microsecond, and only a change reaches the owner.
///
/// Main thread only. Where the interest cannot be registered, nothing is
/// watched and the owner still reads the flag whenever it applies its state.
final class SecureInputWatch {
    private let onChange: (Bool) -> Void
    private var subscription: Subscription?
    private var lastSeen = false

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    // Keep the registration and its port together. A failed registration
    // owns no callback and leaves start() free to retry.
    private final class Subscription {
        let port: IONotificationPortRef
        let token: io_object_t

        init?(owner: SecureInputWatch) {
            let service = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources")
            guard service != MACH_PORT_NULL else { return nil }
            defer { IOObjectRelease(service) }
            guard let channel = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
            var interest: io_object_t = 0
            let context = Unmanaged.passUnretained(owner).toOpaque()
            let status = IOServiceAddInterestNotification(channel, service, kIOBusyInterest, { address, _, _, _ in
                guard let address else { return }
                let watch = Unmanaged<SecureInputWatch>.fromOpaque(address).takeUnretainedValue()
                watch.recheck()
            }, context, &interest)
            guard status == KERN_SUCCESS else {
                IONotificationPortDestroy(channel)
                return nil
            }
            port = channel
            token = interest
        }

        deinit {
            if token != 0 { IOObjectRelease(token) }
            IONotificationPortDestroy(port)
        }
    }

    func start() {
        guard subscription == nil, let active = Subscription(owner: self) else { return }
        subscription = active
        IONotificationPortSetDispatchQueue(active.port, DispatchQueue.main)
        lastSeen = IsSecureEventInputEnabled()
    }

    func stop() {
        subscription = nil
    }

    private func recheck() {
        let enabled = IsSecureEventInputEnabled()
        guard enabled != lastSeen else { return }
        lastSeen = enabled
        onChange(enabled)
    }
}
