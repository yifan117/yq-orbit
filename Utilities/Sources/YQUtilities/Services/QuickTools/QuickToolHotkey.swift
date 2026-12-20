// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Grouped Carbon registration and shortcut ownership.

import Carbon.HIToolbox
import Foundation

/// One Carbon global hotkey with the register/unregister lifecycle the quick
/// tools share. A single process-wide event handler routes presses to the
/// owning instance by id, so each tool stays a few lines.
final class QuickToolHotkey {
    private static var instances: [UInt32: QuickToolHotkey] = [:]
    private static var sharedHandler: EventHandlerRef?

    private let hotKeyID: UInt32
    private struct Registration {
        let reference: EventHotKeyRef
        let shortcut: GlobalShortcut
        let key: String
    }

    private var registration: Registration?
    var onPress: (() -> Void)?
    var isRegistered: Bool { registration != nil }

    init(id: UInt32) {
        hotKeyID = id
    }

    /// Applies the wanted state; returns false when macOS refused the
    /// registration (combination taken by another app).
    @discardableResult
    func sync(enabled: Bool, shortcut: GlobalShortcut, storageKey: String) -> Bool {
        guard enabled else {
            unregister()
            return true
        }
        if registration?.shortcut == shortcut { return true }
        unregister()
        Self.installSharedHandlerIfNeeded()
        Self.instances[hotKeyID] = self
        let event = EventHotKeyID(signature: 0x5655_5154, id: hotKeyID)
        var handle: EventHotKeyRef?
        guard RegisterEventHotKey(shortcut.carbonKeyCode, shortcut.carbonModifiers, event,
                                  GetEventDispatcherTarget(), 0, &handle) == noErr,
              let handle else { return false }

        registration = Registration(reference: handle, shortcut: shortcut, key: storageKey)
        SystemShortcutTakeover.claim(storageKey, shortcut: shortcut)
        return true
    }

    func unregister() {
        if let current = registration {
            UnregisterEventHotKey(current.reference)
            SystemShortcutTakeover.release(current.key)
            registration = nil
        }
        Self.instances.removeValue(forKey: hotKeyID)
    }

    /// Releases every quick tool key at once, for the moment a shortcut field
    /// is listening and the combination being typed must reach it instead of
    /// firing a tool. Each owner registers again on its next `sync`.
    static func unregisterAll() {
        for instance in instances.values { instance.unregister() }
    }

    private static func installSharedHandlerIfNeeded() {
        guard sharedHandler == nil else { return }
        var press = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                  eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
            guard let event, let owner = QuickToolHotkey.owner(of: event) else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async { owner.onPress?() }
            return noErr
        }, 1, &press, nil, &sharedHandler)
    }

    private static func owner(of event: EventRef) -> QuickToolHotkey? {
        var key = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID), nil,
                                       MemoryLayout<EventHotKeyID>.size, nil, &key)
        guard status == noErr, key.signature == 0x5655_5154 else { return nil }
        return instances[key.id]
    }
}
