// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation

/// Color conversion for the command bar: "#a2b3b4 to rgb". Strict like
/// the calculator: anything else is left to the search.
enum CommandBarColors {
    struct Result: Equatable {
        let color: ColorValue
        let formatted: String
    }

    /// The `a` forms always write alpha; the others only for a translucent color.
    private static let targets: [String: (format: ColorCopyFormat, alwaysAlpha: Bool)] = [
        "hex": (.hex, false),
        "rgb": (.rgb, false), "rgba": (.rgb, true),
        "hsl": (.hsl, false), "hsla": (.hsl, true),
        "swift": (.swiftui, false), "swiftui": (.swiftui, false),
    ]

    /// The conversion for `input`, or nil when it is not one.
    static func convert(_ input: String) -> Result? {
        guard input.utf8.count <= ColorValue.maxLength + 16 else { return nil }
        var components = input.split(whereSeparator: \.isWhitespace)[...]
        guard let destination = components.popLast(), let target = targets[destination.lowercased()],
              let connector = components.popLast(),
              CommandBarExpressions.conversionWords.contains(connector.lowercased()),
              !components.isEmpty,
              let color = ColorValue(text: components.joined(separator: " ")) else { return nil }
        let alpha = target.alwaysAlpha || color.alpha < 1 ? color.alpha : nil
        return Result(color: color,
                      formatted: ColorValue.string(red: color.red, green: color.green, blue: color.blue,
                                                   alpha: alpha, format: target.format))
    }
}
