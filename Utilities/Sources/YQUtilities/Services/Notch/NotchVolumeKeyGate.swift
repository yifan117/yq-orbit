// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Separate press ownership from the selected volume action.

import Foundation

struct NotchVolumeKeyGate {
    enum Action: Equatable {
        case passThrough, consume, toggleMute
        case step(Int)
    }

    private var held = Set<Int32>()

    mutating func handle(keyCode: Int32, state: Int, isRepeat: Bool,
                         enabled: Bool, acceptsNewPress: Bool, hasVolume: Bool, hasMute: Bool,
                         option: Bool, shift: Bool, commandOrControl: Bool) -> Action {
        guard let key = PreciseVolumeMediaKey(rawValue: keyCode), key != .play else { return .passThrough }
        switch state {
        case 0x0b: return held.remove(keyCode) == nil ? .passThrough : .consume
        case 0x0a: break
        default: return .passThrough
        }
        let owned = held.contains(keyCode)
        let fallback: Action = owned ? .consume : .passThrough
        guard isRepeat ? owned : acceptsNewPress,
              enabled, !commandOrControl, shift || !option else { return fallback }
        let action: Action
        switch key {
        case .mute where hasMute: action = isRepeat ? .consume : .toggleMute
        case .volumeUp where hasVolume: action = .step(1)
        case .volumeDown where hasVolume: action = .step(-1)
        default: return fallback
        }
        held.insert(keyCode)
        return action
    }

    /// Matches macOS: Shift inverts "Play feedback when volume is changed",
    /// except with Option, where Option-Shift only selects fine steps.
    static func playsFeedback(setting: Bool, option: Bool, shift: Bool) -> Bool {
        shift && !option ? !setting : setting
    }
}
