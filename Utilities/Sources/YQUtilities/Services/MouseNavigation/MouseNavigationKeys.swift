// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Resolve the Command-plus fallback during the primary layout scan.
// YQ Software Solutions, 2026-12-20. Publish navigation equivalents together after probing the current menu.

import AppKit
import Carbon.HIToolbox

/// Where Back and Forward actually sit on the current keyboard.
///
/// Apps declare both commands as Command-[ and Command-], but on keyboards
/// where the brackets can only be typed with Option, macOS moves the shortcut
/// to a key that can be reached and the app's menu shows that other key
/// instead. Looking for a literal bracket in the menu then finds nothing at
/// all. The same move happens the other way around, mirrored, when the
/// interface reads right to left.
///
/// macOS does not say where it moved the shortcut to, but it performs the same
/// move on a menu of ours, and the keys it writes back there are the ones the
/// app in front is showing too. The Settings Go menu declares both commands,
/// so its items carry the answer. Without that menu, a hidden pair of items
/// declaring the brackets is added to the app's menu for one turn of the run
/// loop instead. Main thread only, like everything that touches the menu.
enum MouseNavigationKeys {
    /// The key a command ended up on, and the modifiers a menu reports for it.
    struct Shortcut: Equatable {
        var character: String
        var menuModifiers: UInt32
    }

    private static var resolved: [MouseNavigationDirection: Shortcut] = [:]

    /// What to look for in the menu of the app in front. The Go item is read
    /// on every click, since macOS keeps it on the current keyboard. Until the
    /// system has answered, the declared bracket with Command alone stands in,
    /// which is already the right answer on every keyboard that can type it.
    static func shortcut(for direction: MouseNavigationDirection) -> Shortcut {
        if let item = NSApp?.mainMenu.flatMap({ SettingsWindow.navigationItem(for: direction, in: $0) }),
           let shortcut = shortcut(of: item) {
            return shortcut
        }
        return resolved[direction] ?? Shortcut(
            character: MouseNavigationSupport.commandCharacter(for: direction),
            menuModifiers: 0)
    }

    /// Asks the system where it put the two shortcuts. The answer only lands on
    /// the next turn of the run loop, so nothing is known when this returns;
    /// it is asked once when the feature starts and again whenever the keyboard
    /// changes, both far ahead of any click.
    static func refresh() {
        guard let mainMenu = NSApp?.mainMenu else { return }
        // macOS gives a shortcut only to the first item that declares it, so a
        // hidden pair beside the Go menu would come back with no key at all.
        guard MouseNavigationDirection.allCases.contains(where: {
            SettingsWindow.navigationItem(for: $0, in: mainMenu) == nil
        }) else { return }
        let host = NSMenuItem()
        let menu = NSMenu()
        let directions = MouseNavigationDirection.allCases
        let items = directions.map { direction -> NSMenuItem in
            let key = MouseNavigationSupport.commandCharacter(for: direction)
            let probe = NSMenuItem(title: "", action: nil, keyEquivalent: key)
            probe.keyEquivalentModifierMask = .command
            probe.isHidden = true
            menu.addItem(probe)
            return probe
        }
        host.isHidden = true
        host.submenu = menu
        mainMenu.addItem(host)
        DispatchQueue.main.async {
            defer { mainMenu.removeItem(host) }
            // Resolve both directions in the same menu snapshot. A failed
            // probe drops the stale equivalent for that direction.
            resolved = Dictionary(uniqueKeysWithValues: zip(directions, items).compactMap { direction, item in
                shortcut(of: item).map { (direction, $0) }
            })
        }
    }

    /// What to look for, most likely first: the key the Go item carries, then
    /// the declared bracket. AppKit may re-localize an inactive app's menu only
    /// once it is active, so after a switch to a keyboard that types brackets
    /// the Go item can still carry the key of the one before; the bracket is
    /// what the app in front shows then.
    static func candidates(for direction: MouseNavigationDirection) -> [Shortcut] {
        let declared = Shortcut(character: MouseNavigationSupport.commandCharacter(for: direction), menuModifiers: 0)
        let current = shortcut(for: direction)
        return current == declared ? [current] : [current, declared]
    }

    /// The key macOS left on an item declaring one of the commands, or nil
    /// when the item carries none.
    private static func shortcut(of item: NSMenuItem) -> Shortcut? {
        MouseNavigationSupport.sanitizedCommandCharacter(item.keyEquivalent).map { key in
            let flags = item.keyEquivalentModifierMask
            let modifiers = MouseNavigationSupport.menuModifiers(
                shift: flags.contains(.shift), option: flags.contains(.option),
                control: flags.contains(.control), command: flags.contains(.command),
                character: key)
            return Shortcut(character: key, menuModifiers: modifiers)
        }
    }

    /// Forgets the answer, so the declared brackets stand in again until the
    /// next one arrives.
    static func reset() { resolved.removeAll() }

    /// Resolve the active menu equivalent in the Command map. Never drop
    /// extra modifiers and send a different shortcut in their place.
    static func commandStroke(for shortcut: Shortcut, layout: Data? = nil)
        -> (keyCode: CGKeyCode, needsShift: Bool)? {
        // AX omits Command by default. Shift is the only additional bit
        // that the synthetic navigation command knows how to reproduce.
        let shift: UInt32 = 1
        guard shortcut.menuModifiers & ~shift == 0 else { return nil }
        let stroke: (keyCode: CGKeyCode, needsShift: Bool)?
        if let layout {
            // A miss in a supplied layout is final.
            stroke = keyStroke(for: shortcut.character, layout: layout, command: true)
        } else {
            stroke = keyStroke(for: shortcut.character, command: true)
        }
        return stroke.map { ($0.keyCode, $0.needsShift || shortcut.menuModifiers == shift) }
    }

    /// The key a finger would press for a character on the current keyboard,
    /// for the rare fallback that has to type the shortcut instead of pressing
    /// the menu item. Nil when no key produces it without Option, which is the
    /// case the system's own move exists to avoid.
    static func keyStroke(for character: String, command: Bool = false) -> (keyCode: CGKeyCode, needsShift: Bool)? {
        guard Thread.isMainThread,
              let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        return keyStroke(for: character, layout: data, command: command)
    }

    /// Some layouts, including Dvorak–QWERTY Command, have a distinct
    /// Command map. Resolve the same modifiers the caller will actually post.
    static func keyStroke(for character: String, layout: Data,
                           command: Bool) -> (keyCode: CGKeyCode, needsShift: Bool)? {
        // Examine each map once. Remember the first Equal in case the
        // Command map gives no explicit Plus, even with Shift held.
        let allowEqual = command && character == "+"
        var equal: CGKeyCode?
        for shifted in [false, true] {
            for key in CGKeyCode(0)...127 {
                switch Int(key) {
                case kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadMinus: continue
                default: break
                }
                guard let output = producedCharacter(from: layout, keyCode: key, shift: shifted,
                                                      command: command) else { continue }
                if output == character { return (key, shifted) }
                if allowEqual && equal == nil && output == "=" { equal = key }
            }
        }
        return equal.map { ($0, true) }
    }

    private static func producedCharacter(from layout: Data, keyCode: UInt16, shift: Bool, command: Bool) -> String? {
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let modifiers = UInt32(((shift ? shiftKey : 0) | (command ? cmdKey : 0)) >> 8)
        let status = layout.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(base,
                                  keyCode,
                                  UInt16(kUCKeyActionDown),
                                  modifiers,
                                  UInt32(LMGetKbdType()),
                                  UInt32(kUCKeyTranslateNoDeadKeysBit),
                                  &deadKeyState,
                                  characters.count,
                                  &length,
                                  &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }
}
