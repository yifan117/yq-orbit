// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Separate held-key and release filtering from key history expiry.

import Foundation

struct KeyboardDebounceConfig: Equatable {
    var enabled: Bool
    var globalWindowMs: Int
    var keyWindows: [Int64: Int]

    func windowMs(for keyCode: Int64) -> Int {
        keyWindows[keyCode] ?? globalWindowMs
    }

    static func decodeKeyWindows(_ raw: String) -> [Int64: Int] {
        raw.split(separator: ",").reduce(into: [:]) { windows, pair in
            let fields = pair.split(separator: ":", maxSplits: 1)
            guard fields.count == 2, let code = Int64(fields[0]), let ms = Int(fields[1]) else { return }
            windows[code] = Defaults.sanitizedKeyboardDebounceWindow(ms)
        }
    }

    static func encodeKeyWindows(_ windows: [Int64: Int]) -> String {
        windows.sorted { $0.key < $1.key }.map { code, ms in
            "\(code):\(Defaults.sanitizedKeyboardDebounceWindow(ms))"
        }.joined(separator: ",")
    }
}

struct KeyboardDebounceState {
    enum EventKind {
        case keyDown
        case keyUp
    }

    private struct History {
        var seen: UInt64
        var held = false
        var press: UInt64?
        var release: UInt64?

        // A repeat can resume a hold even with no recorded press. Preserve
        // both anchors until a new physical press or release replaces one.
        mutating func accept(_ event: EventKind, repeating: Bool, window: UInt64,
                             followsSameKey: Bool) -> Bool {
            switch event {
            case .keyUp:
                if held { release = seen }
                held = false
            case .keyDown where repeating:
                held = true
            case .keyDown:
                if held, let press, seen - press < window { return false }
                if followsSameKey, let release, seen - release < window { return false }
                press = seen
                held = true
            }
            return true
        }
    }

    private var histories: [Int64: History] = [:]
    private var mostRecentPress: Int64?

    mutating func reset() {
        self = Self()
    }

    mutating func shouldSuppress(keyCode: Int64,
                                 isAutoRepeat: Bool,
                                 event: EventKind,
                                 time: TimeInterval,
                                 config: KeyboardDebounceConfig) -> Bool {
        let nanoseconds = max(0, (time * 1_000_000_000.0).rounded())
        return shouldSuppress(keyCode: keyCode,
                              isAutoRepeat: isAutoRepeat,
                              event: event,
                              timestampNanoseconds: UInt64(nanoseconds),
                              config: config)
    }

    mutating func shouldSuppress(keyCode: Int64,
                                 isAutoRepeat: Bool,
                                 event: EventKind,
                                 timestampNanoseconds: UInt64,
                                 config: KeyboardDebounceConfig) -> Bool {
        let now = timestampNanoseconds
        var history = histories[keyCode] ?? History(seen: now)
        if !config.enabled || now < history.seen || now - history.seen > 5_000_000_000 {
            if mostRecentPress == keyCode { mostRecentPress = nil }
            guard config.enabled else {
                histories[keyCode] = nil
                return false
            }
            history = History(seen: now)
        }
        history.seen = now
        let physicalPress = event == .keyDown && !isAutoRepeat
        let window = physicalPress ? UInt64(config.windowMs(for: keyCode)) * 1_000_000 : 0
        let accepted = history.accept(event, repeating: isAutoRepeat, window: window,
                                      followsSameKey: mostRecentPress == keyCode)
        histories[keyCode] = history
        if physicalPress && accepted { mostRecentPress = keyCode }
        return !accepted
    }
}

struct KeyboardDebounceKey: Identifiable, Hashable {
    let code: Int64
    let label: String

    var id: Int64 { code }
}

enum KeyboardDebounceKeyCatalog {
    static let common: [KeyboardDebounceKey] = [
        KeyboardDebounceKey(code: 0, label: "A"),
        KeyboardDebounceKey(code: 11, label: "B"),
        KeyboardDebounceKey(code: 8, label: "C"),
        KeyboardDebounceKey(code: 2, label: "D"),
        KeyboardDebounceKey(code: 14, label: "E"),
        KeyboardDebounceKey(code: 3, label: "F"),
        KeyboardDebounceKey(code: 5, label: "G"),
        KeyboardDebounceKey(code: 4, label: "H"),
        KeyboardDebounceKey(code: 34, label: "I"),
        KeyboardDebounceKey(code: 38, label: "J"),
        KeyboardDebounceKey(code: 40, label: "K"),
        KeyboardDebounceKey(code: 37, label: "L"),
        KeyboardDebounceKey(code: 46, label: "M"),
        KeyboardDebounceKey(code: 45, label: "N"),
        KeyboardDebounceKey(code: 31, label: "O"),
        KeyboardDebounceKey(code: 35, label: "P"),
        KeyboardDebounceKey(code: 12, label: "Q"),
        KeyboardDebounceKey(code: 15, label: "R"),
        KeyboardDebounceKey(code: 1, label: "S"),
        KeyboardDebounceKey(code: 17, label: "T"),
        KeyboardDebounceKey(code: 32, label: "U"),
        KeyboardDebounceKey(code: 9, label: "V"),
        KeyboardDebounceKey(code: 13, label: "W"),
        KeyboardDebounceKey(code: 7, label: "X"),
        KeyboardDebounceKey(code: 16, label: "Y"),
        KeyboardDebounceKey(code: 6, label: "Z"),
        KeyboardDebounceKey(code: 29, label: "0"),
        KeyboardDebounceKey(code: 18, label: "1"),
        KeyboardDebounceKey(code: 19, label: "2"),
        KeyboardDebounceKey(code: 20, label: "3"),
        KeyboardDebounceKey(code: 21, label: "4"),
        KeyboardDebounceKey(code: 23, label: "5"),
        KeyboardDebounceKey(code: 22, label: "6"),
        KeyboardDebounceKey(code: 26, label: "7"),
        KeyboardDebounceKey(code: 28, label: "8"),
        KeyboardDebounceKey(code: 25, label: "9"),
        KeyboardDebounceKey(code: 49, label: "Space"),
        KeyboardDebounceKey(code: 36, label: "Return"),
        KeyboardDebounceKey(code: 48, label: "Tab"),
        KeyboardDebounceKey(code: 51, label: "Delete"),
        KeyboardDebounceKey(code: 53, label: "Escape"),
        KeyboardDebounceKey(code: 43, label: ","),
        KeyboardDebounceKey(code: 47, label: "."),
        KeyboardDebounceKey(code: 44, label: "/"),
        KeyboardDebounceKey(code: 41, label: ";"),
        KeyboardDebounceKey(code: 39, label: "'"),
        KeyboardDebounceKey(code: 27, label: "-"),
        KeyboardDebounceKey(code: 24, label: "="),
        KeyboardDebounceKey(code: 33, label: "["),
        KeyboardDebounceKey(code: 30, label: "]"),
        KeyboardDebounceKey(code: 42, label: "\\"),
        KeyboardDebounceKey(code: 50, label: "`"),
    ]

    private static let labelsByCode = Dictionary(uniqueKeysWithValues: common.map { ($0.code, $0.label) })

    static func label(for keyCode: Int64) -> String {
        labelsByCode[keyCode] ?? "#\(keyCode)"
    }
}
