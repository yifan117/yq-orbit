// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import CoreGraphics
import Darwin
import Foundation

/// One row of the WindowServer's symbolic hotkey table as it stands right now.
struct LiveSystemShortcut: Equatable {
    let id: Int32
    let shortcut: GlobalShortcut
    let enabled: Bool
    let requiresFunctionKey: Bool

    init(id: Int32, shortcut: GlobalShortcut, enabled: Bool,
         requiresFunctionKey: Bool = false) {
        self.id = id
        self.shortcut = shortcut
        self.enabled = enabled
        self.requiresFunctionKey = requiresFunctionKey
    }

    init(id: Int32, keyCode: Int64, flags: CGEventFlags, enabled: Bool) {
        self.init(id: id, shortcut: GlobalShortcut(keyCode: keyCode,
                                                   modifiers: GlobalShortcutModifiers(cgFlags: flags)),
                  enabled: enabled, requiresFunctionKey: flags.contains(.maskSecondaryFn))
    }
}

/// The WindowServer's own shortcut table, reached through the same private
/// SkyLight calls the App Switcher's take-over uses. Every symbol is resolved
/// at runtime and every reader tolerates its absence, so a macOS that drops
/// them leaves the app on its plist fallback rather than crashing.
enum SymbolicHotKeys {
    typealias SetEnabledFunction = @convention(c) (Int32, Bool) -> CGError
    typealias IsEnabledFunction = @convention(c) (Int32) -> Bool
    typealias GetValueFunction =
        @convention(c) (Int32, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> CGError

    /// Writes go through `SystemShortcutTakeover.apply`, which owns the
    /// write-ahead marker and the restore-after-crash bookkeeping. Nothing
    /// else should call this directly.
    static let setEnabled: SetEnabledFunction? = resolve("CGSSetSymbolicHotKeyEnabled")
    static let isEnabled: IsEnabledFunction? = resolve("CGSIsSymbolicHotKeyEnabled")
    static let getValue: GetValueFunction? = resolve("CGSGetSymbolicHotKeyValue")

    private static func resolve<Function>(_ name: String) -> Function? {
        let process = UnsafeMutableRawPointer(bitPattern: -2)
        guard let address = dlsym(process, name) else { return nil }
        return unsafeBitCast(address, to: Function.self)
    }

    /// macOS 26 populates ids up to 255; scanning the headroom costs a few
    /// milliseconds of WindowServer round trips per full read, which the
    /// recorder pays on a save, and spares a hardcoded ceiling.
    static let scanRange: Range<Int32> = 0..<512

    /// The key code an entry carries when no key is assigned to it.
    static let unassignedKeyCode: UInt32 = 0xFFFF

    /// Every populated row, read fresh: System Settings can change the table
    /// while a shortcut field is open. `nil` when the private calls are gone.
    /// A caller that already knows its ids should use `entries(for:)` instead
    /// of paying for the whole scan.
    static func liveEntries() -> [LiveSystemShortcut]? {
        read(scanRange)
    }

    static func entries(for ids: Set<Int32>) -> [LiveSystemShortcut]? {
        read(ids.sorted())
    }

    private static func read<IDs: Sequence>(_ ids: IDs) -> [LiveSystemShortcut]? where IDs.Element == Int32 {
        guard let lookup = getValue, let enabled = isEnabled else { return nil }
        var rows: [LiveSystemShortcut] = []
        for id in ids {
            var character: UInt32 = 0
            var code: UInt32 = 0
            var bits: UInt32 = 0
            let status = lookup(id, &character, &code, &bits)
            if status == .success && code != unassignedKeyCode {
                let flags = SpaceHopSupport.eventFlags(fromCarbonModifiers: bits)
                rows.append(LiveSystemShortcut(id: id, keyCode: Int64(code), flags: flags, enabled: enabled(id)))
            }
        }
        return rows
    }
}
