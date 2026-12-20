// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Resolve wheel deltas per axis and track burst direction transitions.

import Foundation

/// The pure half of the mouse button shortcuts feature: which buttons can
/// carry a shortcut, how the mappings persist and who owns a button when two
/// features could answer the same click.
enum MouseButtonShortcutSupport {
    /// Buttons a shortcut can live on. CoreGraphics numbers left, right and
    /// middle as 0, 1 and 2; everything from 3 up is an extra button (3 and 4
    /// are the standard Back and Forward side buttons). Left and right never
    /// arrive as extra-button events, and the middle button stays with its
    /// own feature, so mappings start at 3.
    static let buttonRange: ClosedRange<Int64> = 3...31

    static let backButtonNumber: Int64 = 3
    static let forwardButtonNumber: Int64 = 4
    /// Negative values cannot collide with CoreGraphics mouse button numbers.
    /// They let the existing persisted dictionary represent the two directions
    /// of a side wheel without adding another preference or storage format.
    static let sideWheelLeftInput: Int64 = -2
    static let sideWheelRightInput: Int64 = -1

    /// A wheel driver can emit several horizontal packets for one physical
    /// move. Keep the first packet for each direction in that burst and let a
    /// quiet gap begin a new move, without a timer or work between events.
    struct SideWheelGestureGate {
        static let quietNanoseconds: UInt64 = 250_000_000

        private enum Burst {
            case empty
            case one(Int64)
            case both
        }
        private var burst = Burst.empty
        private var lastPacket: UInt64 = 0

        mutating func shouldFire(_ input: Int64, at timestamp: UInt64) -> Bool {
            guard input == sideWheelLeftInput || input == sideWheelRightInput else { return false }
            if timestamp < lastPacket || timestamp - lastPacket > Self.quietNanoseconds {
                burst = .empty
            }
            lastPacket = timestamp
            switch burst {
            case .empty: burst = .one(input)
            case .one(let prior) where prior != input: burst = .both
            default: return false
            }
            return true
        }

        mutating func reset() {
            self = Self()
        }
    }

    static func canMap(_ input: Int64) -> Bool {
        input == sideWheelLeftInput
            || input == sideWheelRightInput
            || buttonRange.contains(input)
    }

    /// Whether an extra mouse button is physically down right now. This is
    /// used only to recover state after the system disabled an event tap: an
    /// Up may have bypassed the tap while it was off, so stale consumed state
    /// must survive only for buttons that are still held.
    static func isPressed(_ button: Int64, pressedButtons: Int) -> Bool {
        guard button >= 0, button < Int64(Int.bitWidth) else { return false }
        return pressedButtons & (1 << Int(button)) != 0
    }

    /// Resolves only horizontal mouse-wheel movement. Vertical scrolling stays
    /// ordinary scrolling, and the caller first excludes touch gestures.
    static func sideWheelInput(isContinuous: Bool,
                               vertical: (line: Double, fixedPoint: Double, point: Double),
                               horizontal: (line: Double, fixedPoint: Double, point: Double)) -> Int64? {
        func delta(_ axis: (line: Double, fixedPoint: Double, point: Double)) -> Double? {
            guard axis.line.isFinite, axis.fixedPoint.isFinite, axis.point.isFinite else { return nil }
            if isContinuous && axis.point != 0 { return axis.point }
            if axis.fixedPoint != 0 { return axis.fixedPoint }
            return axis.line != 0 ? axis.line : axis.point
        }
        guard let x = delta(horizontal), let y = delta(vertical), abs(x) > abs(y) else { return nil }
        return x.sign == .plus ? sideWheelLeftInput : sideWheelRightInput
    }

    /// Mappings persist as a plain dictionary of button number to the same
    /// storage form every other shortcut in the app uses. Anything that does
    /// not parse (a hand-edited plist, an imported backup from a newer
    /// version) is dropped rather than trusted.
    static func decode(_ raw: [String: String]?) -> [Int64: GlobalShortcut] {
        guard let raw else { return [:] }
        var mappings: [Int64: GlobalShortcut] = [:]
        for (key, value) in raw {
            guard let button = Int64(key), canMap(button),
                  let shortcut = GlobalShortcut(storageValue: value) else { continue }
            mappings[button] = shortcut
        }
        return mappings
    }

    static func encode(_ mappings: [Int64: GlobalShortcut]) -> [String: String] {
        var raw: [String: String] = [:]
        for (button, shortcut) in mappings where canMap(button) {
            raw[String(button)] = shortcut.storageValue
        }
        return raw
    }

    /// Whether a button fires its shortcut right now, given plain readers so
    /// the rule is testable without touching real defaults. The radial menu
    /// keeps its summoner: a wheel button never doubles as a shortcut.
    static func firesShortcut(for button: Int64,
                              isAvailable: Bool,
                              isEnabled: Bool,
                              mappings: [Int64: GlobalShortcut],
                              claimedByWheel: (Int64) -> Bool) -> GlobalShortcut? {
        guard isAvailable, isEnabled, !claimedByWheel(button) else { return nil }
        return mappings[button]
    }

    /// Whether this feature currently owns the button, for either of the two
    /// jobs it can give one: pressing a shortcut, or driving the Spaces and
    /// Mission Control drag. Mouse navigation asks this from its own tap and
    /// lets an owned button through, the same contract it already keeps with
    /// the radial menu; pure defaults reads, so asking never wakes the
    /// service.
    static func claimsButton(_ button: Int64, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: AppFeature.mouseButtonShortcuts.availabilityKey),
              !RadialMenuSupport.claimsMouseButton(button, defaults: defaults) else { return false }
        // Runs inside a HID tap callback during side-button drags: look up
        // just this button's entry instead of decoding the whole dictionary.
        return hasActiveShortcut(button, defaults) || spacesGestureButton(defaults) == button
    }

    /// The button the Spaces and Mission Control drag is bound to right now,
    /// or nil when the gesture is off, unbound, or the button already belongs
    /// to a shortcut or to the radial menu. Defaults reads only, so both taps
    /// can ask on the hot path.
    static func spacesGestureButton(_ defaults: UserDefaults = .standard) -> Int64? {
        MouseSpacesGestureSupport.boundButton(
            isAvailable: defaults.bool(forKey: AppFeature.mouseButtonShortcuts.availabilityKey),
            isEnabled: defaults.bool(forKey: DefaultsKey.mouseSpacesGestureEnabled),
            button: Int64(defaults.integer(forKey: DefaultsKey.mouseSpacesGestureButton)),
            hasShortcut: { hasActiveShortcut($0, defaults) },
            claimedByWheel: { RadialMenuSupport.claimsMouseButton($0, defaults: defaults) })
    }

    /// A stored shortcut that would really fire. A mapping left behind while
    /// the shortcut switch is off is inert, so it holds no claim on a button.
    private static func hasActiveShortcut(_ button: Int64, _ defaults: UserDefaults) -> Bool {
        guard canMap(button), defaults.bool(forKey: DefaultsKey.mouseButtonShortcutsEnabled) else { return false }
        let raw = defaults.dictionary(forKey: DefaultsKey.mouseButtonShortcuts) as? [String: String]
        guard let stored = raw?[String(button)] else { return false }
        return GlobalShortcut(storageValue: stored) != nil
    }

    /// The rows in Settings sort by button number so the list never reorders
    /// itself between visits.
    static func sortedButtons(_ mappings: [Int64: GlobalShortcut]) -> [Int64] {
        mappings.keys.sorted()
    }

    /// What a button is called across the feature: the two standard side
    /// buttons by their job, anything above by the count printed on mouse
    /// software (button number 5 is the sixth button of the mouse).
    static func buttonName(for button: Int64, strings: MouseButtonFeatureStrings) -> String {
        switch button {
        case 2: return strings.middleButtonName
        case sideWheelLeftInput: return strings.sideWheelLeftName
        case sideWheelRightInput: return strings.sideWheelRightName
        case backButtonNumber: return strings.backButtonName
        case forwardButtonNumber: return strings.forwardButtonName
        default: return String(format: strings.otherButtonFormat, Int(button) + 1)
        }
    }
}
