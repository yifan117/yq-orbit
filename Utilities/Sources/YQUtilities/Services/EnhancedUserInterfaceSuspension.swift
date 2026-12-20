// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import ApplicationServices

/// Some apps ignore resize requests while enhanced accessibility is on.
/// Keep the original owner for restoration even if focus changes mid-drag.
struct EnhancedUserInterfaceSuspension {
    private let application: AXUIElement
    private static let attribute = "AXEnhancedUserInterface" as CFString

    static func suspend(forAppOf window: AXUIElement) -> EnhancedUserInterfaceSuspension? {
        var owner: pid_t = 0
        guard AXUIElementGetPid(window, &owner) == .success, owner != 0 else { return nil }
        return Self(owner: owner)
    }

    private init?(owner: pid_t) {
        application = AXUIElementCreateApplication(owner)
        AXUIElementSetMessagingTimeout(application, 0.35)
        guard enhanced else { return nil }
        enhanced = false
        // On macOS 27 the write can report cannotComplete even when applied.
        // Only an affirmative read-back means the flag is still on.
        if enhanced { return nil }
    }

    func resume() {
        enhanced = true
    }

    private var enhanced: Bool {
        get {
            var current: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(application, Self.attribute, &current)
            return status == .success && (current as? Bool) == true
        }
        nonmutating set {
            let flag: CFBoolean = newValue ? kCFBooleanTrue : kCFBooleanFalse
            _ = AXUIElementSetAttributeValue(application, Self.attribute, flag)
        }
    }
}
