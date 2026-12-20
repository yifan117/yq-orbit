// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Reconcile the registered Keep Awake shortcut with its Carbon handle.

import Carbon.HIToolbox
import Combine
import Foundation

/// Global Keep Awake shortcut via Carbon (no Accessibility permission required).
final class HotkeyManager: ObservableObject {
    static let shared = HotkeyManager()

    @Published private(set) var registrationFailed = false
    var onActivate: (() -> Void)?

    private struct Registration {
        let shortcut: GlobalShortcut
        let handle: EventHotKeyRef
    }

    private var registration: Registration?
    private var eventHandler: EventHandlerRef?
    private static let identifier = EventHotKeyID(signature: 0x5655_544C, id: 1) // 'VUTL'

    private init() {}

    func syncWithPreferences() {
        setEnabled(AppFeature.keepAwake.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.hotkeyEnabled))
    }

    func setEnabled(_ enabled: Bool) {
        let desired = enabled ? GlobalShortcutRole.keepAwake.assignedShortcut() : nil
        if let registration, registration.shortcut == desired { return }

        if let old = registration {
            UnregisterEventHotKey(old.handle)
            registration = nil
            SystemShortcutTakeover.release(DefaultsKey.keepAwakeShortcut)
        }
        registrationFailed = false
        guard let desired else { return }

        installHandlerIfNeeded()
        var handle: EventHotKeyRef?
        let status = RegisterEventHotKey(desired.carbonKeyCode, desired.carbonModifiers, Self.identifier,
                                         GetEventDispatcherTarget(), 0, &handle)
        guard status == noErr, let handle else {
            registrationFailed = true
            return
        }
        registration = Registration(shortcut: desired, handle: handle)
        registrationFailed = false
        SystemShortcutTakeover.claim(DefaultsKey.keepAwakeShortcut, shortcut: desired)
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            let skip = OSStatus(eventNotHandledErr)
            guard let event, let context else { return skip }
            var delivered = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &delivered)
            // The shared dispatcher can send the same numeric ID for another feature.
            let expected = HotkeyManager.identifier
            guard delivered.id == expected.id, delivered.signature == expected.signature else { return skip }
            let owner = Unmanaged<HotkeyManager>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { owner.onActivate?() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }
}
