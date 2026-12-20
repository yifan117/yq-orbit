// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Represent a reversal as votes against the last accepted tick.
// Modified by YQ Software Solutions on 2026-12-20. Decode native volume phases and build both halves of a fine step together.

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
        let independent = NSEvent.ModifierFlags.deviceIndependentFlagsMask.rawValue
        let modifiers = UInt(flags.rawValue) & independent
        let fine = NSEvent.ModifierFlags(rawValue: modifiers).union([.option, .shift])
        var pair = [CGEvent]()
        for phase in [0x0a00, 0x0b00] {
            let word = Int(keyCode << 16) | phase
            guard let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero,
                modifierFlags: fine.union(.init(rawValue: UInt(phase))),
                timestamp: 0, windowNumber: 0, context: nil,
                subtype: 8, data1: word, data2: -1)?.cgEvent else { return [] }
            event.setIntegerValueField(.eventSourceUserData, value: postedMarker)
            pair.append(event)
        }
        return pair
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

enum NativeVolumePhase {
    case initial, repeating, release

    init?(word: Int) {
        switch word & 0xff01 {
        case 0x0a00: self = .initial
        case 0x0a01: self = .repeating
        case 0x0b00, 0x0b01: self = .release
        default: return nil
        }
    }
}
