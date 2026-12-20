// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

/// A color read from text that is only a color value. The accepted forms are
/// the CSS ones designers copy and the ones the color picker writes: `#RGB`,
/// `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, `rgb()`, `rgba()`, `hsl()`, `hsla()` and
/// SwiftUI's `Color(red:green:blue:opacity:)`. The value must be the whole
/// entry; a color inside a longer text is not one, and a bare `RRGGBB` would
/// also match plain numbers and hashes.
struct ColorValue: Equatable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    /// Longer than any accepted form with generous spacing; the cap keeps a
    /// render from trimming or scanning a large entry.
    static let maxLength = 96

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init?(text: String) {
        guard text.utf8.count <= Self.maxLength else { return nil }
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if input.first == "#" {
            self.init(hex: input.dropFirst())
            return
        }
        guard input.last == ")", let open = input.firstIndex(of: "(") else { return nil }
        let body = input[input.index(after: open)...].dropLast()
        let name = input[..<open]
        if name == "color" {
            self.init(labeled: body)
            return
        }

        let fields = body.split { $0.isWhitespace || $0 == "," || $0 == "/" }
        guard fields.count == 3 || fields.count == 4,
              let opacity = Self.channel(fields.count == 4 ? fields[3] : "1", scale: 1) else { return nil }
        switch name {
        case "rgb", "rgba":
            guard let r = Self.channel(fields[0], scale: 255),
                  let g = Self.channel(fields[1], scale: 255),
                  let b = Self.channel(fields[2], scale: 255) else { return nil }
            self.init(red: r, green: g, blue: b, alpha: opacity)
        case "hsl", "hsla":
            let angle = fields[0]
            guard let degrees = Double(angle.hasSuffix("deg") ? angle.dropLast(3) : angle), degrees.isFinite,
                  fields[1].last == "%", fields[2].last == "%",
                  let saturation = Self.channel(fields[1], scale: 1),
                  let lightness = Self.channel(fields[2], scale: 1) else { return nil }
            self.init(degrees: degrees, saturation: saturation, lightness: lightness, alpha: opacity)
        default: return nil
        }
    }

    private static func channel(_ field: Substring, scale: Double) -> Double? {
        let percent = field.last == "%"
        let limit = percent ? 100 : scale
        guard let value = Double(percent ? field.dropLast() : field), (0...limit).contains(value)
        else { return nil }
        return value / limit
    }

    private init?(hex: Substring) {
        let bytes = hex.utf8
        let width: Int
        switch bytes.count {
        case 3, 4: width = 1
        case 6, 8: width = 2
        default: return nil
        }
        var rgba = [1.0, 1.0, 1.0, 1.0]
        var value = 0
        for (offset, byte) in bytes.enumerated() {
            value *= 16
            switch byte {
            case 48...57: value += Int(byte - 48)
            case 97...102: value += Int(byte - 87)
            default: return nil
            }
            if (offset + 1).isMultiple(of: width) {
                rgba[offset / width] = Double(value) / (width == 1 ? 15 : 255)
                value = 0
            }
        }
        self.init(red: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3])
    }

    private init?(labeled body: Substring) {
        let fields = body.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 3 || fields.count == 4 else { return nil }
        func read(_ index: Int, _ label: String) -> Double? {
            guard index < fields.count else { return 1 }
            let field = fields[index]
            guard let colon = field.firstIndex(of: ":"),
                  field[..<colon].trimmingCharacters(in: .whitespacesAndNewlines) == label else { return nil }
            let raw = field[field.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let number = Double(raw), (0...1).contains(number) else { return nil }
            return number
        }
        guard let r = read(0, "red"), let g = read(1, "green"),
              let b = read(2, "blue"), let a = read(3, "opacity") else { return nil }
        self.init(red: r, green: g, blue: b, alpha: a)
    }

    private init(degrees: Double, saturation: Double, lightness: Double, alpha: Double) {
        let remainder = degrees.truncatingRemainder(dividingBy: 360)
        let turn = (remainder + 360).truncatingRemainder(dividingBy: 360) / 360
        let amplitude = (1 - abs(2 * lightness - 1)) * saturation / 2
        // Each channel is a clipped triangular wave, four steps apart.
        func wave(_ shift: Double) -> Double {
            let phase = (12 * turn + shift).truncatingRemainder(dividingBy: 12)
            let slope = phase <= 6 ? phase - 3 : 9 - phase
            return lightness - amplitude * min(1, max(-1, slope))
        }
        self.init(red: wave(0), green: wave(8), blue: wave(4), alpha: alpha)
    }
}

/// How a color is written out.
enum ColorCopyFormat: String, CaseIterable, Identifiable {
    case hex
    case rgb
    case hsl
    case swiftui

    var id: String { rawValue }

    /// Short technical label; intentionally not localized.
    var label: String {
        switch self {
        case .hex: return "HEX"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .swiftui: return "SwiftUI"
        }
    }

    static func sanitized(_ raw: String) -> ColorCopyFormat {
        ColorCopyFormat(rawValue: raw) ?? .hex
    }
}

extension ColorValue {
    /// Formats sRGB components (0...1) in the chosen copy format. Components
    /// out of range are clamped so extended-gamut samples never produce
    /// invalid strings. `bareHex` drops the leading # (issue #168: some design
    /// tools reject pasted values that carry it); it only affects `.hex`.
    /// A non-nil `alpha` writes the alpha form.
    static func string(red: Double,
                       green: Double,
                       blue: Double,
                       alpha: Double? = nil,
                       format: ColorCopyFormat,
                       bareHex: Bool = false) -> String {
        func clamp(_ channel: Double) -> Double { min(max(channel, 0), 1) }
        func byte(_ channel: Double) -> Int { Int((channel * 255).rounded()) }
        let rgb = [red, green, blue].map(clamp)
        let opacity = alpha.map(clamp)
        let components = rgb + (opacity.map { [$0] } ?? [])
        let posix = Locale(identifier: "en_US_POSIX")
        switch format {
        case .hex:
            let digits = components.map { String(format: "%02X", byte($0)) }.joined()
            return bareHex ? digits : "#" + digits
        case .swiftui:
            let labels = ["red", "green", "blue", "opacity"]
            let parameters = zip(labels, components).map { label, number in
                label + ": " + String(format: "%.3f", locale: posix, number)
            }
            return "Color(" + parameters.joined(separator: ", ") + ")"
        case .rgb, .hsl:
            var fields: [String]
            if format == .rgb {
                fields = rgb.map { String(byte($0)) }
            } else {
                let (h, s, l) = hsl(red: rgb[0], green: rgb[1], blue: rgb[2])
                fields = [String(Int(h.rounded())), "\(Int((100 * s).rounded()))%", "\(Int((100 * l).rounded()))%"]
            }
            if let opacity {
                // Preserve all eight bits when the CSS value is pasted back.
                fields.append(String(format: "%g", locale: posix, (1000 * opacity).rounded() / 1000))
            }
            let function = format.rawValue + (opacity == nil ? "" : "a")
            return function + "(" + fields.joined(separator: ", ") + ")"
        }
    }

    static func hsl(red: Double, green: Double, blue: Double) -> (hue: Double, saturation: Double, lightness: Double) {
        let peak = max(red, green, blue)
        let floor = min(red, green, blue)
        let lightness = (peak + floor) / 2
        let chroma = peak - floor
        guard chroma > 0.000001 else { return (0, 0, lightness) }

        // Each primary starts two sectors after the previous one. The other
        // two channels give a signed offset of at most one sector.
        let sector: (origin: Double, offset: Double)
        switch peak {
        case red: sector = (0, green - blue)
        case green: sector = (2, blue - red)
        default: sector = (4, red - green)
        }
        let degrees = 60 * (sector.origin + sector.offset / chroma)
        let capacity = 1 - abs(2 * lightness - 1)
        return (degrees < 0 ? degrees + 360 : degrees, min(max(chroma / capacity, 0), 1), lightness)
    }
}
