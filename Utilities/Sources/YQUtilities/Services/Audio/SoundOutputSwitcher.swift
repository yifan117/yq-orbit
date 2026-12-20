// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Tie each registered shortcut to its Carbon handle.

import Carbon.HIToolbox
import Combine
import Foundation

/// Cycles the system output through the devices selected in the mixer panel.
final class SoundOutputSwitcher: ObservableObject {
    static let shared = SoundOutputSwitcher()

    @Published private(set) var registrationFailed = false
    @Published private(set) var lastSwitchFailed = false

    private struct Registration {
        let shortcut: GlobalShortcut
        let handle: EventHotKeyRef
    }

    private static let identifier = EventHotKeyID(signature: 0x5655_534F, id: 4) // VUSO
    private var registration: Registration?
    private var eventHandler: EventHandlerRef?

    private init() {}

    func syncWithPreferences() {
        AppFeature.soundOutputSwitcher.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.soundOutputSwitcherEnabled)
            ? registerHotkey()
            : unregisterHotkey()
    }

    func stop() {
        unregisterHotkey()
    }

    func selectedDeviceUIDs() -> [String] {
        Defaults.sanitizedSoundOutputSwitcherDeviceUIDs(
            UserDefaults.standard.array(forKey: DefaultsKey.soundOutputSwitcherDeviceUIDs) ?? []
        )
    }

    func setSelectedDeviceUIDs(_ uids: [String]) {
        let sanitized = Defaults.sanitizedSoundOutputSwitcherDeviceUIDs(uids)
        if sanitized.isEmpty {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.soundOutputSwitcherDeviceUIDs)
        } else {
            UserDefaults.standard.set(sanitized, forKey: DefaultsKey.soundOutputSwitcherDeviceUIDs)
        }
        lastSwitchFailed = false
    }

    @discardableResult
    func switchToNextOutput() -> Bool {
        let ok = AppVolumeMixer.shared.switchToNextSoundOutput(in: selectedDeviceUIDs())
        lastSwitchFailed = !ok
        return ok
    }

    private func registerHotkey() {
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.soundOutputSwitcherShortcut,
                                            fallback: .soundOutputSwitcherDefault)
        guard registration?.shortcut != shortcut else { return }
        unregisterHotkey()
        installHandlerIfNeeded()
        var handle: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.carbonKeyCode, shortcut.carbonModifiers,
                                         Self.identifier, GetEventDispatcherTarget(), 0, &handle)
        guard status == noErr, let handle else { registrationFailed = true; return }
        registration = Registration(shortcut: shortcut, handle: handle)
        registrationFailed = false
        SystemShortcutTakeover.claim(DefaultsKey.soundOutputSwitcherShortcut, shortcut: shortcut)
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            guard let event, let context, SoundOutputSwitcher.matches(event) else {
                return OSStatus(eventNotHandledErr)
            }
            let owner = Unmanaged<SoundOutputSwitcher>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { owner.switchToNextOutput() }
            return noErr
        }, 1, &spec, context, &eventHandler)
    }

    private static func matches(_ event: EventRef) -> Bool {
        var key = EventHotKeyID()
        GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                          nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
        return key.id == identifier.id && key.signature == identifier.signature
    }

    /// Lets go of the global key while a shortcut field is listening, so the
    /// user can record the very combination this feature uses. The next
    /// `syncWithPreferences` takes it back.
    func suspendShortcut() { unregisterHotkey() }

    private func unregisterHotkey() {
        if let registration {
            UnregisterEventHotKey(registration.handle)
            SystemShortcutTakeover.release(DefaultsKey.soundOutputSwitcherShortcut)
        }
        registration = nil
        registrationFailed = false
        lastSwitchFailed = false
    }
}
