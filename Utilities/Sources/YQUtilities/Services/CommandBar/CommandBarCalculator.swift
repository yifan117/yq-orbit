// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rebuilt input filtering, answer formatting and expression reuse.

import Foundation

/// The command bar calculator: the facade the catalog and the service call. It
/// runs `CommandBarExpressions` and writes the answer the way this Mac writes
/// numbers — grouped thousands, a scientific exponent for very large or small
/// values, and a localized unit from Foundation when one exists.
enum CommandBarCalculator {
    struct Result: Equatable {
        /// The answer, written the way this Mac writes numbers.
        let formatted: String
        /// The numeric value shown, or nil when the answer is a split amount
        /// whose parts do not combine into one number.
        let value: Double?
        /// Closing brackets supplied virtually while an expression was
        /// unfinished: "([2+3" reports "])".
        let closingBrackets: String
        /// A round-trippable form to put back in the field: the number for a
        /// plain result, "value symbol" for a unit result, nil for a split.
        let reusableExpression: String?
    }

    static func evaluate(_ input: String,
                         locale: Locale = .current,
                         decimalSeparator: String = Locale.current.decimalSeparator ?? ".",
                         groupingSeparator: String = Locale.current.groupingSeparator ?? ",") -> Result? {
        let request = Request(locale: locale, decimal: decimalSeparator, grouping: groupingSeparator)
        let text = CommandBarSearch.strippingInvisibles(input)
            .folding(options: .widthInsensitive, locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let source = text.last == "="
            ? String(text.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            : text
        guard !source.contains("="), !looksLikeDateOrTime(source),
              let answer = request.parse(source) else { return nil }
        return request.result(answer)
    }

    static func looksLikeDateOrTime(_ input: String) -> Bool {
        guard let delimiter = input.first(where: { "-/:".contains($0) }) else { return false }
        let fields = input.split(separator: delimiter, omittingEmptySubsequences: false)
        let clock = delimiter == ":"
        guard fields.count == 3 || (clock && fields.count == 2) else { return false }
        return fields.allSatisfy { field in
            let digits = clock ? field.trimmingCharacters(in: .whitespaces) : String(field)
            return (1...4).contains(digits.count) && digits.allSatisfy(\.isNumber)
        }
    }

    static func significantRounded(_ value: Double) -> Double {
        guard value.isFinite, value != 0 else { return value }
        // Prefer ten significant figures. Preserve hundredths for large
        // integers until that would require more than fifteen figures.
        let order = floor(log10(value.magnitude))
        let places = min(14 - order, max(2, 9 - order))
        let scale = pow(10.0, abs(places))
        guard scale.isFinite else { return value }
        let rounded = places < 0
            ? (value / scale).rounded() * scale
            : (value * scale).rounded() / scale
        return rounded.isFinite ? rounded : value
    }

    static func format(_ value: Double, locale: Locale = .current) -> String? {
        let number = significantRounded(value)
        guard number.isFinite else { return nil }
        let scientific = number != 0 && !(1e-6..<1e12).contains(abs(number))
        let writer = NumberFormatter()
        writer.locale = locale
        writer.minimumFractionDigits = 0
        writer.numberStyle = scientific ? .scientific : .decimal
        if scientific {
            writer.exponentSymbol = "e"
            writer.usesSignificantDigits = true
            writer.maximumSignificantDigits = 8
        } else {
            writer.usesGroupingSeparator = true
            writer.maximumFractionDigits = 8
        }
        return writer.string(from: NSNumber(value: number == 0 ? 0 : number))
    }

    private typealias Unit = CommandBarUnitCatalog.Unit

    // Input separators are independent of the locale used to display answers.
    private struct Request {
        let locale: Locale
        let decimal: String
        let grouping: String

        func parse(_ source: String) -> CommandBarExpressions.Parsed? {
            func read(_ text: String) -> CommandBarExpressions.Parsed? {
                guard (1...120).contains(text.count) else { return nil }
                return CommandBarExpressions.parse(text, decimalSeparator: decimal, groupingSeparator: grouping)
            }
            guard let parsed = read(source) else { return nil }
            if parsed.isCalculation { return parsed }
            guard case .value(let amount) = parsed.outcome, amount.hasNumber else { return nil }
            // Only these two bare measurements have default conversions.
            switch amount.unit?.id {
            case "h": return read(source + " to minutes")
            case "m": return read(source + " to feet and inches")
            default: return nil
            }
        }

        func result(_ parsed: CommandBarExpressions.Parsed) -> Result? {
            let closers = parsed.closingBrackets
            switch parsed.outcome {
            case .split(let pair):
                let whole = significantRounded(pair.larger.value)
                let rest = significantRounded(pair.smaller.value)
                guard whole.isFinite, rest.isFinite else { return nil }
                let label = parts(whole, pair.larger.unit, rest, pair.smaller.unit, precise: true)
                return Result(formatted: label, value: nil, closingBrackets: closers, reusableExpression: nil)
            case .value(let quantity):
                let display = significantRounded(quantity.unit?.displayValue(siValue: quantity.si) ?? quantity.si)
                guard display.isFinite else { return nil }
                let label: String
                let reuse: String?
                if let unit = quantity.unit {
                    label = measurement(display, unit)
                    reuse = expression(display, unit, si: quantity.si)
                } else {
                    guard let number = format(display, locale: locale) else { return nil }
                    label = number
                    reuse = literal(display)
                }
                return Result(formatted: label, value: display, closingBrackets: closers, reusableExpression: reuse)
            }
        }

        private func places(_ number: Double) -> Int {
            switch abs(number) {
            case 0: return 0
            case ..<1: return 4
            case ..<100: return 2
            default: return 1
            }
        }

        private func measurement(_ amount: Double, _ unit: Unit) -> String {
            // A fractional foot gets a compact display without affecting
            // its numeric value or the expression reused with Tab.
            let whole = amount.rounded(.down)
            guard unit.id == "ft", whole >= 1, amount != whole,
                  let inches = CommandBarUnitCatalog.unit(byID: "in") else {
                return label(amount, unit, precise: false)
            }
            let remainder = (amount - whole) * 12
            let scale = pow(10.0, Double(places(remainder)))
            return parts(whole, unit, (remainder * scale).rounded() / scale, inches, precise: false)
        }

        // Carry at display precision, including negative explicit splits.
        private func parts(_ whole: Double, _ major: Unit, _ rest: Double, _ minor: Unit,
                           precise: Bool) -> String {
            let limit = significantRounded(major.scale / minor.scale)
            if abs(rest) >= limit {
                return label(whole + (rest < 0 ? -1 : 1), major, precise: precise)
            }
            let first = label(whole, major, precise: precise)
            return rest == 0 ? first : first + " " + label(rest, minor, precise: precise)
        }

        private func label(_ value: Double, _ unit: Unit, precise: Bool) -> String {
            let number = NumberFormatter()
            number.locale = locale
            number.minimumFractionDigits = 0
            number.usesGroupingSeparator = true
            number.numberStyle = .decimal
            if !precise && value != 0 && abs(value) < 0.001 && unit.dimensions.temperature != 1 {
                number.usesSignificantDigits = true
                number.maximumSignificantDigits = 4
            } else {
                number.maximumFractionDigits = precise ? 15 : places(value)
            }

            let amount = value == 0 ? 0 : value
            if let dimension = unit.foundation {
                let writer = MeasurementFormatter()
                writer.locale = locale
                writer.unitOptions = .providedUnit
                writer.unitStyle = .medium
                writer.numberFormatter = number
                return writer.string(from: Measurement(value: amount, unit: dimension))
            }
            return (number.string(from: NSNumber(value: amount)) ?? String(value)) + " " + unit.symbol
        }

        private func literal(_ value: Double) -> String {
            let raw = String(value == 0 ? 0 : value)
            let trimmed = raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
            let text = trimmed.replacingOccurrences(of: ".", with: decimal.isEmpty ? "." : decimal)
            return value < 0 ? "(\(text))" : text
        }

        private func expression(_ amount: Double, _ unit: Unit, si: Double) -> String? {
            let symbol = unit.reuseSymbol
            let text = (amount < 0 ? "-" : "") + literal(abs(amount)) + " " + symbol
            if unit.id != "composite" {
                let group = amount < 0 || symbol.contains(where: { "/·*".contains($0) })
                return group ? "(\(text))" : text
            }

            // Prefer the displayed symbol only when parsing it recovers
            // the exact scale and the rounded reading.
            if text.count <= 118,
               case .value(let check)? = CommandBarExpressions.parse(text, decimalSeparator: decimal,
                                                                    groupingSeparator: grouping)?.outcome,
               let parsed = check.unit, check.dims == unit.dimensions, parsed.scale == unit.scale,
               significantRounded(parsed.displayValue(siValue: check.si)) == amount {
                return "(\(text))"
            }
            let d = unit.dimensions
            let axes = [("m", d.length), ("kg", d.mass), ("s", d.time), ("kelvin", d.temperature),
                        ("bit", d.data), ("rad", d.angle), ("amp", d.current)]
            var expanded = literal(si)
            for (name, power) in axes where power != 0 {
                let factor = (power < 0 ? " / " : " * ") + "(1 \(name))"
                guard power.magnitude <= (118 - expanded.count) / factor.count else { return nil }
                expanded += String(repeating: factor, count: abs(power))
            }
            return expanded.count <= 118 ? "(\(expanded))" : nil
        }
    }
}
