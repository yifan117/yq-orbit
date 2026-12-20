// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Represent a reversal as votes against the last accepted tick.

import AppKit

enum PreciseVolumeRollerDirection: Equatable {
    case up, down
}

/// The disposition of one physical press on an output that uses native keys.
enum NativeVolumeKeyPress: Equatable {
    case unchanged, fine, suppressed
}

struct PreciseVolumeRollerGate {
    var minimumSpacing: TimeInterval = 0.03
    var reversalWindow: TimeInterval = 0.30
    var reversalConfirmations = 2

    private var tick: (time: TimeInterval, direction: PreciseVolumeRollerDirection)?
    private var votes = 0

    mutating func reset() {
        tick = nil
        votes = 0
    }

    mutating func accepts(_ direction: PreciseVolumeRollerDirection,
                          at time: TimeInterval) -> Bool {
        if let tick {
            let age = time - tick.time
            if age <= minimumSpacing { return false }
            // There are only two directions. Every reversal before the
            // next accepted tick therefore votes for the same direction.
            if age < reversalWindow && direction != tick.direction {
                votes += 1
                if votes <= reversalConfirmations { return false }
            }
        }
        tick = (time, direction)
        votes = 0
        return true
    }
}

struct PreciseVolumeKeyOwnership {
    private var intercepted = Set<Int32>()

    mutating func leavesToSystem(keyCode: Int32, isDown: Bool, isRepeat: Bool,
                                 option: Bool, commandOrControl: Bool) -> Bool {
        if !isDown { return intercepted.remove(keyCode) == nil }
        if !isRepeat {
            if option || commandOrControl { intercepted.remove(keyCode) }
            else { intercepted.insert(keyCode) }
        }
        return !intercepted.contains(keyCode)
    }
}

enum PreciseVolumeKeyEvents {
    static let postedMarker: Int64 = 0x564F4C4E

    static func isPosted(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == postedMarker
    }

    static func fineStep(_ keyCode: Int32, preserving flags: CGEventFlags = []) -> [CGEvent] {
        let modifiers = UInt(flags.union([.maskAlternate, .maskShift]).rawValue)
            & NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue
        func event(state: Int) -> CGEvent? {
            let event = NSEvent.otherEvent(with: .systemDefined,
                                           location: .zero,
                                           modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8) | modifiers),
                                           timestamp: 0,
                                           windowNumber: 0,
                                           context: nil,
                                           subtype: 8,
                                           data1: Int((keyCode << 16) | Int32(state << 8)),
                                           data2: -1)?.cgEvent
            event?.setIntegerValueField(.eventSourceUserData, value: postedMarker)
            return event
        }
        guard let down = event(state: 0x0a), let up = event(state: 0x0b) else { return [] }
        return [down, up]
    }
}

enum PreciseVolumeMediaKey: Int32 {
    case volumeUp = 0
    case volumeDown = 1
    case mute = 7
    case play = 16

    var rollerDirection: PreciseVolumeRollerDirection? {
        switch self {
        case .volumeUp: return .up
        case .volumeDown: return .down
        case .mute, .play: return nil
        }
    }
}
