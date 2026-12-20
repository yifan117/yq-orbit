// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.
// Modified by YQ Software Solutions, 20 December 2026. Use one modifier test for protected commands.

import CoreGraphics
import Foundation

enum QuitProtectionShortcut: String, CaseIterable, Identifiable {
    case quit
    case close

    var id: String { rawValue }
    var character: String { self == .quit ? "q" : "w" }
    /// The US position, used only while no layout and no character can be read.
    var fallbackKeyCode: Int64 { self == .quit ? 12 : 13 }
    var symbol: String { self == .quit ? "⌘Q" : "⌘W" }
}

enum QuitProtectionMode: String, CaseIterable, Identifiable {
    case hold
    case doublePress
    case extraModifier

    var id: String { rawValue }
}

enum QuitProtectionExtraModifier: String, CaseIterable, Identifiable {
    case shift
    case option
    case control

    var id: String { rawValue }
}

enum QuitProtectionScope: String, CaseIterable, Identifiable {
    case all
    case selectedOnly
    case allExceptSelected

    var id: String { rawValue }
}

struct QuitProtectionConfiguration: Equatable {
    var enabled: Bool
    var mode: QuitProtectionMode
    var holdDurationMilliseconds: Double
    var doublePressIntervalMilliseconds: Double
    var extraModifier: QuitProtectionExtraModifier
    var scope: QuitProtectionScope
    var exceptions: [String]
    var showFeedback: Bool
}

enum QuitProtectionSupport {
    static let holdDurationRange = 250.0...2_000.0
    static let doublePressIntervalRange = 200.0...1_500.0
    static let defaultHoldDurationMilliseconds = 800.0
    static let defaultDoublePressIntervalMilliseconds = 600.0

    private static func milliseconds(_ value: Double, in bounds: ClosedRange<Double>,
                                     fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return max(bounds.lowerBound, min(value, bounds.upperBound))
    }

    static func sanitizedHoldDuration(_ value: Double) -> Double {
        milliseconds(value, in: holdDurationRange, fallback: defaultHoldDurationMilliseconds)
    }

    static func sanitizedDoublePressInterval(_ value: Double) -> Double {
        milliseconds(value, in: doublePressIntervalRange, fallback: defaultDoublePressIntervalMilliseconds)
    }

    /// CGEvent timestamps are monotonic nanoseconds. Confirmation uses them
    /// directly so a busy main run loop cannot make a valid second press miss
    /// its configured interval.
    static func isWithinDoublePressInterval(firstTimestamp: UInt64,
                                            secondTimestamp: UInt64,
                                            intervalMilliseconds: Double) -> Bool {
        guard secondTimestamp >= firstTimestamp else { return false }
        let allowedNanoseconds = UInt64(
            sanitizedDoublePressInterval(intervalMilliseconds) * 1_000_000
        )
        return secondTimestamp - firstTimestamp <= allowedNanoseconds
    }

    static func usesNativeQuitRequest(for shortcut: QuitProtectionShortcut,
                                      bundleIdentifier: String? = nil,
                                      confirmedWithExtraModifier: Bool = false) -> Bool {
        switch (shortcut, bundleIdentifier) {
        case (.close, _): return false
        case (.quit, nil): return true
        case (.quit, let id?):
            // Modified replay in a remote session can trigger a different
            // command on the guest. In that case target the host instead.
            if requiresSyntheticQuit(bundleIdentifier: id) { return false }
            return confirmedWithExtraModifier || !keyForwardingBundleIdentifiers.contains(id)
        }
    }

    static func requiresSyntheticQuit(bundleIdentifier: String) -> Bool {
        bundleIdentifier == "com.valvesoftware.steam"
    }

    /// Remote screens and virtual machines pass ⌘Q on to the computer they
    /// show, which quits its own app. Terminating one of them instead quits
    /// the local window onto that computer.
    static let keyForwardingBundleIdentifiers: Set<String> = [
        // Remote screens
        "com.apple.ScreenSharing",
        "com.apple.RemoteDesktop",
        "com.microsoft.rdc.macos",
        "com.p5sys.jump.mac.viewer",
        "com.p5sys.jump.mac.viewer.web",
        "com.edovia.screens.5",
        "com.realvnc.rvncconnect",
        "com.realvnc.vncviewer",
        "com.teamviewer.TeamViewer",
        "com.philandro.anydesk",
        "com.carriez.rustdesk",
        "com.splashtop.stb.macosx",
        "com.splashtop.stp.macosx",
        "com.2X.Client.Mac",
        "com.lemonmojo.RoyalTSX.App",
        "com.devolutions.remotedesktopmanager",
        "com.citrix.receiver.icaviewer.mac",
        "com.omnissa.horizon.client.mac",
        "com.vmware.horizon",
        "tv.parsec.www",
        "com.moonlight-stream.Moonlight",
        // Virtual machines
        "com.parallels.desktop.console",
        "com.parallels.desktop.appstore",
        "com.vmware.fusion",
        "com.utmapp.UTM",
        "org.virtualbox.app.VirtualBoxVM",
        "codes.rambo.VirtualBuddy",
    ]

    /// The WindowServer rows for macOS's own app switcher, forward and back.
    static let nativeAppSwitcherIDs: Set<Int32> = [
        SwitcherNativeSymbolicHotKey.commandTab.rawValue,
        SwitcherNativeSymbolicHotKey.commandShiftTab.rawValue,
    ]

    /// Whether a key down opens or steps macOS's own app switcher. The rows
    /// are the WindowServer's, so a remapped switcher key is followed and one
    /// switched off, as the App Switcher's take-over does while it owns ⌘Tab,
    /// is not. `nil` rows mean the private calls are gone, and only the
    /// factory ⌘Tab, forward or back, is assumed.
    static func opensNativeSwitcher(keyCode: Int64,
                                    flags: CGEventFlags,
                                    entries: [LiveSystemShortcut]?) -> Bool {
        let modifiers = GlobalShortcutModifiers(cgFlags: flags)
        guard let entries else {
            return keyCode == 48 && modifiers.intersection([.control, .option]).isEmpty
        }
        for row in entries where row.enabled && nativeAppSwitcherIDs.contains(row.id) {
            if row.requiresFunctionKey && !flags.contains(.maskSecondaryFn) { continue }
            if row.shortcut.keyCode == keyCode && row.shortcut.modifiers == modifiers { return true }
        }
        return false
    }

    static func scopeAllows(_ scope: QuitProtectionScope,
                            bundleIdentifier: String?,
                            exceptions: [String]) -> Bool {
        let contains = bundleIdentifier.map { exceptions.contains($0) } ?? false
        switch scope {
        case .all: return true
        case .selectedOnly: return contains
        case .allExceptSelected: return !contains
        }
    }

    /// Only the exact Command shortcut is protected by hold/double press.
    /// Extra-modifier mode deliberately claims the bare shortcut too, so a
    /// user cannot bypass protection by pressing plain Command-Q/Command-W.
    static func isBaseShortcut(keyCharacter: String?,
                               keyCode: Int64,
                               commandLabel: String?,
                               command: Bool,
                               control: Bool,
                               option: Bool,
                               shift: Bool,
                               shortcut: QuitProtectionShortcut) -> Bool {
        guard command, matchesModifiers(control, option, shift, requiring: nil) else { return false }
        return matchesKey(keyCharacter: keyCharacter, keyCode: keyCode,
                          commandLabel: commandLabel, shortcut: shortcut)
    }

    static func isExtraShortcut(keyCharacter: String?,
                                keyCode: Int64,
                                commandLabel: String?,
                                command: Bool,
                                control: Bool,
                                option: Bool,
                                shift: Bool,
                                shortcut: QuitProtectionShortcut,
                                extraModifier: QuitProtectionExtraModifier) -> Bool {
        guard command, matchesModifiers(control, option, shift, requiring: extraModifier) else {
            return false
        }
        return matchesKey(keyCharacter: keyCharacter, keyCode: keyCode,
                          commandLabel: commandLabel, shortcut: shortcut)
    }

    private static func matchesModifiers(_ control: Bool, _ option: Bool, _ shift: Bool,
                                         requiring extra: QuitProtectionExtraModifier?) -> Bool {
        switch (control, option, shift) {
        case (false, false, false): return extra == nil
        case (true, false, false): return extra == .control
        case (false, true, false): return extra == .option
        case (false, false, true): return extra == .shift
        default: return false
        }
    }

    /// `commandLabel` is what the layout's Command table types on this key, the
    /// table macOS resolves Command-Q through; `keyCharacter` is the bare one,
    /// "й" on Russian and ";" on Greek for the very key that quits.
    static func matchesKey(keyCharacter: String?,
                           keyCode: Int64,
                           commandLabel: String?,
                           shortcut: QuitProtectionShortcut) -> Bool {
        guard let label = commandLabel ?? keyCharacter else { return keyCode == shortcut.fallbackKeyCode }
        return label.lowercased() == shortcut.character
    }

    static func modeFor(_ rawValue: String?) -> QuitProtectionMode {
        guard let rawValue, let value = QuitProtectionMode(rawValue: rawValue) else { return .hold }
        return value
    }

    static func extraModifierFor(_ rawValue: String?) -> QuitProtectionExtraModifier {
        guard let rawValue, let value = QuitProtectionExtraModifier(rawValue: rawValue) else { return .shift }
        return value
    }

    static func scopeFor(_ rawValue: String?) -> QuitProtectionScope {
        guard let rawValue, let value = QuitProtectionScope(rawValue: rawValue) else { return .all }
        return value
    }
}
