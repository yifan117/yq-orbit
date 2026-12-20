// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Rebuilt tokenisation, expression parsing, evaluation and dimensional conversions.

import Foundation

/// The command bar calculator engine: tokenizes and evaluates arithmetic that
/// mixes numbers and units. A value is a quantity in SI base units plus the
/// dimensions it carries and the unit it displays in, so `5m + 4m` is `9 m`,
/// `5m * 4m` is `20 m²` and `100km / 2h` is `50 km/h` without a separate
/// conversion path.
///
/// Everything that is not a plain number or a unit is refused, because a
/// launcher that guesses at meaning turns sentences into wrong answers.
enum CommandBarExpressions {
    // MARK: - Values

    /// An evaluated quantity. `si` is the SI base value (Kelvin for the
    /// temperature scales); `unit` is the unit the answer shows in and is nil
    /// for a plain number.
    struct Value {
        var si: Double
        var dims: CommandBarUnitCatalog.Dimensions
        var unit: CommandBarUnitCatalog.Unit?
        /// Retained so `+` and `-` read a percentage relative to the left
        /// operand: 10kg + 20% is 12 kg, while `*` and `/` treat it as a plain
        /// fraction.
        var percentRaw: Double?
        /// Whether the value came from an explicit number rather than a bare
        /// unit. Decides the direction of "in": "cm in 5 inches" converts the
        /// numbered side, "5 inches in cm" converts the bare one.
        var hasNumber: Bool
    }

    /// A duration split into a whole larger unit and a remainder: "5 ft 3 in",
    /// "2 hr 25 min", "14 wk 2 d".
    struct Split {
        let larger: (value: Double, unit: CommandBarUnitCatalog.Unit)
        let smaller: (value: Double, unit: CommandBarUnitCatalog.Unit)
        /// The dimensions of the amount, for the answer's numeric value.
        let dims: CommandBarUnitCatalog.Dimensions
    }

    /// What a parse produced: a single value or a split amount.
    enum Outcome {
        case value(Value)
        case split(Split)
    }

    struct Parsed {
        let outcome: Outcome
        let closingBrackets: String
        /// True when the input carried mathematical intent: an operator, a
        /// function, a fraction, a conversion or a unit pair. A lone "5" or
        /// "5 kg" is a search, not an answer.
        let isCalculation: Bool
    }

    /// Words that mean "convert into", across the languages the app speaks.
    /// Shared with the color converter. "in" is on the list and is also the
    /// inch symbol; the calculator's tokenizer resolves that collision by
    /// reading "in" as inches only right after a number.
    static let conversionWords: Set<String> = [
        "to", "in", "into", "as", "em", "para", "pra", "en", "a", "nach", "zu",
        "à", "su", "->", ">", "→",
    ]

    // MARK: - Entry point

    static func parse(_ input: String,
                      decimalSeparator: String,
                      groupingSeparator: String) -> Parsed? {
        let characters = Array(input)
        let separators = Separators(decimalSeparator: decimalSeparator, groupingSeparator: groupingSeparator)
        for mode in CompactFeetReading.allCases {
            var scan = Scanner(chars: characters, separators: separators, mode: mode)
            if scan.scan(), let answer = scan.evaluate() { return answer }
            if !scan.retry { break }
        }
        return nil
    }

    // MARK: - Tokens

    private struct MeasuredFraction {
        let index: Int
        let numerator: Double
        let denominator: Double
    }

    private enum Token: Equatable {
        case number(Double, interesting: Bool)
        case unit(CommandBarUnitCatalog.Unit)
        case plus, minus, times, divide, power, percent, mod
        case left(Character)      // the closer this bracket needs
        case right(Character)
        case function(Function)
        case constant(Double)
        case to                      // to/into/as/->/→ conversion keyword
        case inKeyword               // "in" as a conversion word
        case ofWord, offWord, andWord, comma, baseWord, rootWord
        case squared, cubed, powerWord
        case scaleWord(Double)       // thousand/million/billion/trillion
        case timespan                // "timespan"/"duration" split target

        var startsImplicitProduct: Bool {
            switch self {
            case .constant, .function, .left: return true
            default: return false
            }
        }
    }

    /// Named functions the engine knows. Trig functions use radians; `log` is
    /// base 10 unless a second argument names the base.
    private enum Function: String {
        case sqrt, cbrt, abs, round, floor, ceil, min, max, log
        case sin, cos, tan, asin, acos, atan, ln, exp, log10
    }

    // MARK: - Folding and unit symbols

    private static func fold(_ word: String) -> String {
        CommandBarSearch.normalized(word)
    }

    private static func isUnitSymbol(_ c: Character) -> Bool {
        ["\"", "″", "”", "'", "′", "’", "°"].contains(c)
    }

    // MARK: - Tokenizer

    private enum CompactFeetReading: Int, CaseIterable {
        case cubicFeet, markedInches, impliedInches, fractionalInches
    }

    private struct Scanner {
        let chars: [Character]
        let separators: Separators
        let mode: CompactFeetReading
        var position = 0
        var tokens: [Token] = []
        var frames: [(close: Character, name: Function?)] = []
        var fractions: [MeasuredFraction] = []
        var retry = false
        var sawUnit = false

        // A bracket frame determines both the comma rules during scanning
        // and which virtual closers to supply at the end of an incomplete query.
        mutating func scan() -> Bool {
            while position < chars.count {
                let start = position
                let c = chars[start]
                position += 1
                if c.isWhitespace { continue }
                if argumentComma(start) {
                    tokens.append(.comma)
                } else if separators.isPart(ofNumber: c), !isUnitSymbol(c) {
                    guard let number = number(at: start) else { return false }
                    position = number.end
                    if at(position) == "-", integerUnit(position + 1) != nil { return false }
                    if let fraction = number.fraction { fractions.append(fraction) }
                    tokens.append(.number(number.value, interesting: number.marked))
                } else if c == "π" {
                    tokens.append(.constant(.pi))
                } else if c.isLetter || isUnitSymbol(c) {
                    guard word(start) else { return false }
                } else {
                    guard let token = punctuation(c, start) else { return false }
                    tokens.append(token)
                }
            }
            return !tokens.isEmpty
        }

        func evaluate() -> Parsed? {
            let missing = frames.reversed().map(\.close)
            func finish(_ stream: [Token]) -> Parsed? {
                var parser = Parser(tokens: stream + missing.map(Token.right))
                guard let answer = parser.parseWhole() else { return nil }
                return Parsed(outcome: answer.outcome, closingBrackets: String(missing),
                              isCalculation: answer.isCalculation)
            }
            // A measured fraction before a frequency target can also mean
            // division by a duration. Expand those fractions in input order.
            if !fractions.isEmpty, let boundary = tokens.firstIndex(where: { $0 == .to || $0 == .inKeyword }),
               case .unit(let destination)? = tokens.dropFirst(boundary + 1).first,
               destination.dimensions == Dimensions(time: -1),
               boundary + 2 == tokens.count || [.to, .inKeyword].contains(tokens[boundary + 2]) {
                var expanded = [Token]()
                var cursor = 0
                for fraction in fractions where fraction.index < boundary {
                    guard case .unit(let unit) = tokens[fraction.index + 1],
                          unit.dimensions == Dimensions(time: 1) else { continue }
                    expanded += tokens[cursor..<fraction.index]
                    expanded.append(.number(fraction.numerator, interesting: false))
                    expanded.append(.divide)
                    expanded.append(.number(fraction.denominator, interesting: false))
                    cursor = fraction.index + 1
                }
                if cursor > 0, let answer = finish(expanded + tokens[cursor...]) { return answer }
            }
            return finish(tokens)
        }

        private func at(_ index: Int) -> Character? {
            chars.indices.contains(index) ? chars[index] : nil
        }

        private func end(_ start: Int, while matches: (Character) -> Bool) -> Int {
            var next = start
            while next < chars.count && matches(chars[next]) { next += 1 }
            return next
        }

        private func skip(_ start: Int) -> Int { end(start, while: \.isWhitespace) }

        private func argumentComma(_ index: Int) -> Bool {
            guard at(index) == ",", let name = frames.last?.name,
                  [.log, .min, .max].contains(name) else { return false }
            return (name != .log && separators.decimal != ",")
                || at(index - 1)?.isWhitespace == true || at(index + 1)?.isWhitespace == true
        }

        private mutating func punctuation(_ c: Character, _ start: Int) -> Token? {
            switch c {
            case "(", "[":
                let close: Character = c == "(" ? ")" : "]"
                var name: Function?
                if case .function(let f)? = tokens.last { name = f }
                frames.append((close, name))
                return .left(close)
            case ")", "]": return frames.popLast()?.close == c ? .right(c) : nil
            case ",", ";": return .comma
            case ">", "→": return .to
            case "+": return .plus
            case "-", "−":
                if c == "-", at(position) == ">" {
                    position += 1
                    return .to
                }
                let digits = end(start) { $0 == "-" || $0 == "+" }
                if digits - start >= 2, integerUnit(digits) != nil { return nil }
                return negativeRemainder(start) ? nil : .minus
            case "*", "×", "·": return .times
            case "/", "÷": return .divide
            case "%": return .percent
            case "^": return .power
            default: return nil
            }
        }

        private func integerUnit(_ start: Int) -> Unit? {
            let stop = end(start, while: \.isNumber)
            return stop == start ? nil : singleUnit(skip(stop))
        }

        private func negativeRemainder(_ start: Int) -> Bool {
            guard at(start - 1)?.isWhitespace == true, at(position)?.isNumber == true,
                  case .unit(let major)? = tokens.last,
                  let pair = CommandBarUnitCatalog.mixedPairs[major.id] else { return false }
            let stop = end(position) { $0.isNumber || $0 == separators.decimal || $0 == separators.alternate }
            return singleUnit(skip(stop)) == pair.remainder
        }

        // MARK: Unit words

        private func unitWordEnd(_ start: Int) -> Int? {
            guard let first = at(start) else { return nil }
            if first.isLetter {
                let stop = end(start, while: \.isLetter)
                let suffix = end(stop, while: \.isNumber)
                if suffix > stop, CommandBarUnitCatalog.unit(named: fold(String(chars[start..<suffix]))) != nil {
                    return suffix
                }
                return stop
            }
            guard isUnitSymbol(first) else { return nil }
            if first == "°", let next = at(start + 1), ["c", "f"].contains(next.lowercased()) { return start + 2 }
            return start + 1
        }

        private func singleUnit(_ start: Int) -> Unit? {
            guard let stop = unitWordEnd(start) else { return nil }
            let spelling = String(chars[start..<stop])
            return CommandBarUnitCatalog.unit(named: fold(spelling), exact: spelling)
        }

        private struct Match {
            let unit: Unit
            let raw: String
            let end: Int
        }

        private func match(_ start: Int) -> Match? {
            guard let first = unitWordEnd(start) else { return nil }
            // Scaled ratios such as L/100km have their own catalogue entry.
            if at(first) == "/", at(first + 1)?.isNumber == true {
                let stop = end(first + 1) { $0.isNumber || $0.isLetter }
                let whole = String(chars[start..<stop])
                if let ratio = CommandBarUnitCatalog.unit(named: fold(whole), exact: whole) {
                    return Match(unit: ratio, raw: whole, end: stop)
                }
            }
            let raw = String(chars[start..<first])
            var phrase = fold(raw)
            var result: Match?
            var stop = first
            repeat {
                if let unit = CommandBarUnitCatalog.unit(named: phrase, exact: stop == first ? raw : nil) {
                    result = Match(unit: unit, raw: raw, end: stop)
                }
                let next = skip(stop)
                guard next != stop, let after = unitWordEnd(next) else { break }
                phrase += " " + fold(String(chars[next..<after]))
                stop = after
            } while true
            return result
        }

        // Adjacent ambiguous connectors alternate between unit and keyword
        // when read from the right. Keep the lookahead iterative.
        private func unitAhead(_ start: Int, target: Bool = false) -> Bool {
            var cursor = start
            var inverted = false
            while let item = match(skip(cursor)) {
                if !target || !conversionWords.contains(fold(item.raw)) { return !inverted }
                inverted.toggle()
                cursor = item.end
            }
            return inverted
        }

        private mutating func word(_ start: Int) -> Bool {
            let stop = end(start, while: \.isLetter)
            let raw = String(chars[start..<stop])
            let key = fold(raw)
            if (key == "a" || key == "an"), raw != "A", tokens.isEmpty || tokens.last == .inKeyword,
               unitAhead(stop) {
                position = stop
                tokens.append(.number(1, interesting: false))
                return true
            }
            if let hit = match(start) {
                position = hit.end
                guard let token = classify(hit, start) else { return false }
                if case .unit = token { sawUnit = true }
                tokens.append(token)
                return true
            }
            guard stop > start else { return false }
            position = stop
            if Self.filler.contains(key) { return true }
            guard let token = keyword(key) else { return false }
            if case .function = token, at(position)?.isNumber == true { return false }
            tokens.append(token)
            return true
        }

        private mutating func classify(_ hit: Match, _ start: Int) -> Token? {
            let word = fold(hit.raw)
            let spaced = at(start - 1)?.isWhitespace == true
            let numbered: Bool
            if case .number? = tokens.last { numbered = true } else { numbered = false }
            switch hit.unit.id {
            case "ft3" where numbered && hit.raw.last == "3":
                if let needed = inchesMode(position - 1) {
                    if mode.rawValue >= needed.rawValue, let feet = CommandBarUnitCatalog.unit(byID: "ft") {
                        position -= 1
                        return .unit(feet)
                    }
                    retry = true
                }
            case "min" where word == "min":
                if let next = at(skip(position)), next == "(" || next == "[" { return .function(.min) }
            case "a" where word == "a":
                if case .unit? = tokens.last, unitAhead(position) { return .to }
                if spaced, numbered, case .unit(let previous)? = tokens.dropLast().last,
                   CommandBarUnitCatalog.mixedPairs[previous.id] != nil, unitAhead(position) { return .to }
            case "in" where word == "in":
                if numbered {
                    if spaced && sawUnit && unitAhead(position, target: true) { return .inKeyword }
                } else if tokens.last != .to && tokens.last != .inKeyword { return .inKeyword }
            default: break
            }
            if hit.raw.count == 1, let mark = hit.raw.first, "'′’\"″”".contains(mark),
               at(start - 1)?.isNumber == true, end(position, while: \.isNumber) - position >= 3 {
                return nil
            }
            return .unit(hit.unit)
        }

        // Only revisit a compact "ft3" if an inch reading could follow.
        private func inchesMode(_ start: Int) -> CompactFeetReading? {
            guard let reading = number(at: start) else { return nil }
            let next = skip(reading.end)
            let marked: Bool
            if let hit = match(next), hit.unit.id == "in",
               fold(hit.raw) != "in" || !unitAhead(hit.end, target: true) {
                marked = true
            } else {
                let stop = at(next)?.isLetter == true ? end(next, while: \.isLetter) : end(next) { "->→".contains($0) }
                guard conversionWords.contains(fold(String(chars[next..<stop]))) else { return nil }
                marked = false
            }
            if reading.fraction != nil { return .fractionalInches }
            return marked ? .markedInches : .impliedInches
        }

        private static let filler: Set<String> = [
            "what", "is", "are", "how", "many", "much", "the", "calculate", "compute", "convert"
        ]

        private static let words: [String: Token] = [
            "x": .times, "plus": .plus, "minus": .minus, "times": .times, "mod": .mod, "per": .divide,
            "percent": .percent, "percentage": .percent, "squared": .squared, "cubed": .cubed,
            "and": .andWord, "off": .offWord, "base": .baseWord, "root": .rootWord, "exponent": .powerWord,
            "thousand": .scaleWord(1e3), "million": .scaleWord(1e6), "billion": .scaleWord(1e9),
            "trillion": .scaleWord(1e12), "quadrillion": .scaleWord(1e15),
            "duration": .timespan, "timespan": .timespan, "logarithm": .function(.log),
            "pi": .constant(.pi), "π": .constant(.pi), "e": .constant(Foundation.exp(1))
        ]

        private mutating func consume(_ expected: String) -> Bool {
            let start = skip(position)
            let stop = end(start, while: \.isLetter)
            guard fold(String(chars[start..<stop])) == expected else { return false }
            position = stop
            return true
        }

        private mutating func keyword(_ key: String) -> Token? {
            if let token = Self.words[key] { return token }
            switch key {
            case "of", "de", "da", "do", "von", "di", "del", "dal": return .ofWord
            case "in": return .inKeyword
            case "to":
                guard consume("the") else { return .to }
                if consume("power") { _ = consume("of") }
                return .powerWord
            case "raised": return consume("to") ? .powerWord : nil
            case "divided": return consume("by") ? .divide : nil
            case "multiplied": return consume("by") ? .times : nil
            case "square": return consume("root") ? .rootWord : nil
            case "log":
                let stop = end(position, while: \.isNumber)
                if stop == position { return .function(.log) }
                guard String(chars[position..<stop]) == "10" else { return nil }
                position = stop
                return .function(.log10)
            default:
                if conversionWords.contains(key) { return .to }
                return Function(rawValue: key).map(Token.function)
            }
        }

        // MARK: Numeric literals

        private struct NumberMatch {
            var value: Double
            var end: Int
            var marked: Bool
            var fraction: MeasuredFraction?
        }

        private func number(at start: Int) -> NumberMatch? {
            var stop = start
            while let c = at(stop), !argumentComma(stop) {
                let group = separators.groupingOnly
                var triplet = false
                if (c == "'" || (c == "’" && group == c)), stop > start, chars[stop - 1].isNumber {
                    triplet = end(stop + 1, while: \.isNumber) == stop + 4
                    if c == group && !triplet { break }
                }
                guard triplet || separators.isPart(ofNumber: c) else { break }
                if c == group && at(stop + 1)?.isNumber != true { break }
                stop += 1
            }
            guard stop > start, let mantissa = normalize(chars[start..<stop]) else { return nil }
            var suffix = ""
            if at(stop) == "E" || at(stop) == "e" {
                let sign = at(stop + 1)
                let digits = stop + (sign == "+" || sign == "-" ? 2 : 1)
                let after = end(digits, while: \.isNumber)
                if after > digits {
                    suffix = String(chars[stop..<after])
                    stop = after
                }
            }
            guard let base = Double(mantissa + suffix), base.isFinite else { return nil }
            var result = NumberMatch(value: base, end: stop, marked: !suffix.isEmpty)
            if suffix.isEmpty && !mantissa.contains(".") { qualify(&result) }
            if at(result.end) == "k", thousands(result.end + 1) {
                result.value *= 1000
                result.end += 1
                result.marked = true
            }
            return result
        }

        // Grouping-only characters are legal exclusively in the integer
        // part. With both punctuation marks the last one is the decimal.
        private func normalize(_ written: ArraySlice<Character>) -> String? {
            let decimal = separators.decimal
            let alternate = separators.alternate
            let split = written.firstIndex { $0 == decimal || $0 == alternate } ?? written.endIndex
            var raw = String(written)
            for mark in Set([separators.groupingOnly, "'"].compactMap { $0 }) where written.contains(mark) {
                guard grouped(written[..<split], by: mark), !written[split...].contains(mark) else { return nil }
                raw.removeAll { $0 == mark }
            }
            let a = raw.lastIndex(of: decimal)
            let b = raw.lastIndex(of: alternate)
            let point: Character
            switch (a, b) {
            case (nil, nil): return raw
            case (let i?, let j?): point = i > j ? decimal : alternate
            case (nil, _?):
                if grouped(raw, by: alternate) { return raw.filter { $0 != alternate } }
                point = alternate
            case (_?, nil): point = decimal
            }
            let grouping = point == decimal ? alternate : decimal
            let digits = raw.filter { $0 != grouping }
            return digits.replacingOccurrences(of: String(point), with: ".")
        }

        private func grouped<C: Collection>(_ input: C, by separator: Character) -> Bool where C.Element == Character {
            let groups = input.split(separator: separator, omittingEmptySubsequences: false)
            guard groups.count > 1, let prefix = groups.first,
                  (1...3).contains(prefix.count), prefix.first != "0" else { return false }
            return groups.dropFirst().allSatisfy { $0.count == 3 }
        }

        // A spaced denominator followed by a unit qualifies the numerator.
        // A second integer immediately before the slash makes a mixed number.
        private func qualify(_ number: inout NumberMatch) {
            let next = skip(number.end)
            let mixed = at(next) != "/"
            let numerator: Double
            let start: Int
            if mixed {
                let slash = end(next, while: \.isNumber)
                guard next > number.end, at(slash) == "/",
                      let n = Double(String(chars[next..<slash])) else { return }
                numerator = n
                start = slash + 1
            } else {
                numerator = number.value
                start = skip(next + 1)
            }
            let stop = end(start, while: \.isNumber)
            guard stop > start, let divisor = Double(String(chars[start..<stop])), divisor != 0 else { return }
            if mixed {
                number.value += numerator / divisor
            } else {
                guard let c = at(stop), c.isWhitespace || isUnitSymbol(c), unitAhead(stop) else { return }
                number.fraction = MeasuredFraction(index: tokens.count, numerator: numerator, denominator: divisor)
                number.value /= divisor
            }
            number.end = stop
            number.marked = true
        }

        private func thousands(_ after: Int) -> Bool {
            if at(after)?.isLetter == true { return false }
            let next = skip(after)
            if at(next) == ">" || at(next) == "→" || (at(next) == "-" && at(next + 1) == ">") { return false }
            let word = String(chars[next...].prefix(while: \.isLetter)).lowercased()
            return !conversionWords.contains(word)
        }
    }

    /// How this Mac writes numbers, plus the one other separator people type.
    private struct Separators {
        let decimal: Character
        let alternate: Character
        let groupingOnly: Character?

        init(decimalSeparator: String, groupingSeparator: String) {
            let decimal = Character(decimalSeparator.first.map(String.init) ?? ".")
            let grouping = Character(groupingSeparator.first.map(String.init) ?? ",")
            let groupingIsPunctuation = grouping == "." || grouping == ","
            self.decimal = decimal
            if groupingIsPunctuation, grouping != decimal {
                alternate = grouping
                groupingOnly = nil
            } else {
                alternate = decimal == "," ? "." : ","
                groupingOnly = grouping == decimal ? nil : grouping
            }
        }

        func isPart(ofNumber character: Character) -> Bool {
            character.isNumber || character == decimal || character == alternate
                || character == groupingOnly
        }
    }

    // MARK: - Parser

    private typealias Unit = CommandBarUnitCatalog.Unit
    private typealias Dimensions = CommandBarUnitCatalog.Dimensions

    private static func scalar(_ x: Double) -> Value {
        Value(si: x, dims: .none, unit: nil, percentRaw: nil, hasNumber: true)
    }

    private static func quantity(_ si: Double, _ unit: Unit?, numbered: Bool = true) -> Value {
        Value(si: si, dims: unit?.dimensions ?? .none, unit: unit, percentRaw: nil, hasNumber: numbered)
    }

    // The input has already been balanced. Consume a slice, keeping a single
    // cursor for nested calls, grouping and the outer conversion chain.
    private struct Parser {
        var rest: ArraySlice<Token>
        var depth = 0
        var isCalculation = false

        init(tokens: [Token]) { rest = tokens[...] }

        @discardableResult
        private mutating func take(_ token: Token) -> Bool {
            guard rest.first == token else { return false }
            rest.removeFirst()
            return true
        }

        mutating func parseWhole() -> (outcome: Outcome, isCalculation: Bool)? {
            guard var source = expression() else { return nil }
            while let connector = rest.popFirst() {
                guard connector == .to || connector == .inKeyword else { return nil }
                isCalculation = true
                if !source.hasNumber {
                    // The numbered side of "feet in a mile" is on the right.
                    guard connector == .inKeyword, let destination = source.unit,
                          let amount = expression(), amount.hasNumber,
                          let result = convert(amount, into: destination) else { return nil }
                    source = result
                    continue
                }
                if take(.timespan) {
                    guard rest.isEmpty, let parts = duration(source) else { return nil }
                    return (.split(parts), true)
                }
                guard let destination = target() else { return nil }
                let joined = take(.andWord)
                if case .unit(let minor)? = rest.first {
                    let key = destination.id + "|" + minor.id
                    guard rest.count == 1, CommandBarUnitCatalog.splitPairs.contains(key),
                          let parts = split(source, destination, minor) else { return nil }
                    return (.split(parts), true)
                }
                guard !joined, let result = convert(source, into: destination) else { return nil }
                source = result
            }
            return (.value(source), isCalculation)
        }

        private mutating func target() -> Unit? {
            guard case .unit(let top)? = rest.popFirst() else { return nil }
            if !take(.divide) { return top }
            var multiplier: Double?
            if case .number(let n, _)? = rest.first {
                guard n > 0 else { return nil }
                multiplier = n
                rest.removeFirst()
            }
            guard case .unit(let bottom)? = rest.popFirst(),
                  top.dimensions.temperature == 0, bottom.dimensions.temperature == 0 else { return nil }
            guard let factor = multiplier else { return compound(numerator: top, denominator: bottom) }
            let ratio = top.scale / bottom.scale / factor
            guard ratio > 0, ratio.isFinite else { return nil }
            let number = String(factor)
            let digits = number.hasSuffix(".0") ? String(number.dropLast(2)) : number
            return resolve(dims: top.dimensions / bottom.dimensions, scale: ratio,
                           symbol: "\(top.symbol)/(\(digits) \(bottom.symbol))")
        }

        // Precedence climbing. Juxtaposition binds like multiplication, and
        // only powers take a right operand at their own precedence.
        private mutating func expression(_ minimum: Int = 1) -> Value? {
            guard depth < 32 else { return nil }
            var signs = 0
            var negatives = 0
            while rest.first == .plus || rest.first == .minus {
                if rest.removeFirst() == .minus { negatives += 1 }
                signs += 1
            }
            guard var left = primary()?.finiteValue else { return nil }
            if let op = rest.first, [.power, .powerWord, .squared, .cubed].contains(op) {
                rest.removeFirst()
                let exponent: Value
                switch op {
                case .squared: exponent = scalar(2)
                case .cubed: exponent = scalar(3)
                default:
                    guard let rhs = expression(3) else { return nil }
                    exponent = rhs
                }
                guard let raised = power(left, exponent) else { return nil }
                left = raised
                isCalculation = true
            }
            if signs > 0 && left.unit == nil { isCalculation = true }
            for _ in 0..<negatives {
                // A leading minus reflects the reading about its scale's zero.
                left.si = -left.si
                if let offset = left.unit?.offset, offset != 0 { left.si += 2 * offset }
                left.percentRaw = left.percentRaw.map { -$0 }
            }
            while let token = rest.first {
                let rank: Int
                switch token {
                case .plus, .minus: rank = 1
                case .times, .divide, .mod, .offWord, .ofWord, .constant, .function, .left: rank = 2
                default: return left
                }
                guard rank >= minimum else { return left }
                let implied = token.startsImplicitProduct
                if !implied { rest.removeFirst() }
                guard let rhs = expression(rank + 1),
                      let result = combine(left, implied ? .times : token, rhs)?.finiteValue else { return nil }
                left = result
                isCalculation = true
            }
            return left
        }

        private mutating func primary() -> Value? {
            guard let token = rest.popFirst() else { return nil }
            var value: Value
            switch token {
            case .constant(let x): value = scalar(x)
            case .number(let x, let marked):
                if marked { isCalculation = true }
                value = scalar(x)
            case .unit(let unit):
                value = quantity(unit.siValue(displayValue: 1), unit, numbered: false)
            case .left(let close):
                guard var grouped = arguments(close, single: true)?.first else { return nil }
                grouped.percentRaw = nil
                value = grouped
            case .function(let name):
                guard let result = call(name) else { return nil }
                value = result
                isCalculation = true
            case .rootWord:
                var degree = 2.0
                if case .number(let n, _)? = rest.first {
                    rest.removeFirst()
                    degree = n
                }
                guard let answer = radical(degree) else { return nil }
                value = answer
            default: return nil
            }

            if value.hasNumber, value.unit == nil, take(.rootWord) {
                guard let answer = radical(value.si) else { return nil }
                value = answer
            }
            if value.unit == nil, case .unit(let unit)? = rest.first {
                rest.removeFirst()
                let reading = value.si
                let extra = remainder(after: reading, in: unit)
                value = quantity(unit.siValue(displayValue: reading), unit, numbered: value.hasNumber)
                if let extra { value.si += extra }
            }
            if take(.percent) {
                guard value.unit == nil else { return nil }
                value.percentRaw = value.si
                value.si /= 100
            } else if case .scaleWord(let scale)? = rest.first {
                guard !value.isTemperature else { return nil }
                rest.removeFirst()
                value.si *= scale
                isCalculation = true
            }
            return value
        }

        private mutating func remainder(after whole: Double, in large: Unit) -> Double? {
            guard case .number(let small, _)? = rest.first,
                  let pair = CommandBarUnitCatalog.mixedPairs[large.id],
                  whole >= 0, whole.rounded() == whole, (0..<pair.ratio).contains(small) else { return nil }
            switch rest.dropFirst().first {
            case .unit(let unit)? where unit == pair.remainder: rest.removeFirst(2)
            case .to?, .inKeyword?: rest.removeFirst()
            default: return nil
            }
            return small * pair.remainder.scale
        }

        private mutating func radical(_ degree: Double) -> Value? {
            guard take(.ofWord), let radicand = expression(3) else { return nil }
            isCalculation = true
            return root(radicand, degree: degree)
        }

        private mutating func arguments(_ closer: Character, single: Bool) -> [Value]? {
            depth += 1
            defer { depth -= 1 }
            var values: [Value] = []
            repeat {
                guard let argument = expression() else { return nil }
                values.append(argument)
            } while !single && take(.comma)
            return take(.right(closer)) ? values : nil
        }

        private mutating func call(_ name: Function) -> Value? {
            if case .left(let close)? = rest.first {
                rest.removeFirst()
                guard let args = arguments(close, single: false) else { return nil }
                return apply(name, args)
            }
            guard name == .log, let x = expression(3) else { return nil }
            if !take(.baseWord) { return apply(.log, [x]) }
            guard let base = expression(3) else { return nil }
            return apply(.log, [x, base])
        }

        private func combine(_ a: Value, _ op: Token, _ b: Value) -> Value? {
            guard !a.isTemperature, !b.isTemperature else { return nil }
            let numbered = a.hasNumber || b.hasNumber
            switch op {
            case .plus, .minus:
                guard b.percentRaw != nil || a.dims == b.dims else { return nil }
                let delta = b.percentRaw.map { a.si * ($0 / 100) } ?? b.si
                return quantity(op == .plus ? a.si + delta : a.si - delta, b.unit ?? a.unit, numbered: numbered)
            case .offWord:
                guard a.unit == nil, let percent = a.percentRaw else { return nil }
                return quantity(b.si * (1 - percent / 100), b.unit)
            case .mod:
                guard a.unit == nil, b.unit == nil, b.si != 0 else { return nil }
                return scalar(a.si.truncatingRemainder(dividingBy: b.si))
            case .times, .divide, .ofWord:
                let dividing = op == .divide
                guard !dividing || b.si != 0, op != .ofWord || a.percentRaw != nil else { return nil }
                let si = dividing ? a.si / b.si : a.si * b.si
                let dims = dividing ? a.dims / b.dims : a.dims * b.dims
                var unit: Unit?
                if !dims.isNone {
                    switch (a.unit, b.unit) {
                    case (let x, nil): unit = x
                    case (nil, let y?): unit = dividing ? reciprocal(y) : y
                    case (let x?, let y?):
                        unit = dividing ? compound(numerator: x, denominator: y) : productUnit(x, y)
                    }
                }
                return Value(si: si, dims: dims, unit: unit, percentRaw: nil, hasNumber: numbered)
            default: return nil
            }
        }

        private func power(_ base: Value, _ exponent: Value) -> Value? {
            guard !base.isTemperature, exponent.dims.isNone, exponent.unit == nil else { return nil }
            let x = pow(base.si, exponent.si)
            guard x.isFinite else { return nil }
            guard let name = base.unit?.id else { return scalar(x) }
            let partner: Unit?
            switch exponent.si {
            case 2: partner = CommandBarUnitCatalog.squaredPartners[name]
            case 3: partner = CommandBarUnitCatalog.cubedPartners[name]
            default: return nil
            }
            guard let partner else { return nil }
            return quantity(x, partner)
        }

        // Snap only when the integral reading maps back to exactly the
        // same stored amount. This protects floor/ceil and split boundaries.
        private func reading(_ si: Double, _ unit: Unit?) -> Double {
            guard let unit else { return si }
            let x = unit.displayValue(siValue: si)
            let candidate = x.rounded()
            return unit.siValue(displayValue: candidate) == si ? candidate : x
        }

        private func convert(_ amount: Value, into target: Unit) -> Value? {
            let from = amount.dims
            let to = target.dimensions
            var si = amount.si
            if from != to {
                let reciprocalKinds = [Dimensions(length: 1, time: -1), Dimensions(length: -2)]
                guard from == to.negated(), si != 0,
                      reciprocalKinds.contains(from) || reciprocalKinds.contains(to) else { return nil }
                si = 1 / si
            }
            return quantity(si, target, numbered: amount.hasNumber).finiteValue
        }

        private func split(_ amount: Value, _ major: Unit, _ minor: Unit) -> Split? {
            guard amount.dims == major.dimensions, amount.dims == minor.dimensions else { return nil }
            let total = reading(amount.si, major)
            let count = total.rounded(.towardZero)
            let tail = (total - count) * major.scale / minor.scale
            guard count.isFinite && tail.isFinite else { return nil }
            return Split(larger: (count, major), smaller: (tail, minor), dims: amount.dims)
        }

        private func duration(_ amount: Value) -> Split? {
            guard amount.dims == Dimensions(time: 1) else { return nil }
            let units = ["wk", "d", "h", "min", "s"].compactMap { CommandBarUnitCatalog.unit(byID: $0) }
            for (major, minor) in zip(units, units.dropFirst()) {
                if major.id == "min" || abs(major.displayValue(siValue: amount.si)) >= 1 {
                    return split(amount, major, minor)
                }
            }
            return nil
        }

        private func apply(_ name: Function, _ args: [Value]) -> Value? {
            guard let first = args.first else { return nil }
            let x = first.si
            switch name {
            case .min, .max:
                var choice = x
                for candidate in args.dropFirst() {
                    guard candidate.dims == first.dims else { return nil }
                    choice = name == .min ? min(choice, candidate.si) : max(choice, candidate.si)
                }
                return quantity(choice, first.unit)
            case .log:
                guard args.count <= 2, args.allSatisfy({ $0.unit == nil }), x > 0 else { return nil }
                let base = args.dropFirst().first?.si ?? 10
                guard base > 0, base != 1 else { return nil }
                return scalar(base == 10 ? log10(x) : log(x) / log(base))
            default: guard args.count == 1 else { return nil }
            }

            switch name {
            case .sqrt, .cbrt: return root(first, degree: name == .sqrt ? 2 : 3)
            case .abs, .round, .floor, .ceil:
                var shown = reading(x, first.unit)
                switch name {
                case .abs: shown = abs(shown)
                case .floor: shown.round(.down)
                case .ceil: shown.round(.up)
                default: shown.round()
                }
                return quantity(first.unit?.siValue(displayValue: shown) ?? shown, first.unit)
            case .sin, .cos, .tan:
                guard first.unit == nil || first.dims == Dimensions(angle: 1) else { return nil }
                return scalar(name == .sin ? sin(x) : name == .cos ? cos(x) : tan(x)).finiteValue
            default:
                guard first.unit == nil else { return nil }
                switch name {
                case .asin: return scalar(asin(x)).finiteValue
                case .acos: return scalar(acos(x)).finiteValue
                case .atan: return scalar(atan(x)).finiteValue
                case .exp: return scalar(exp(x))
                case .log10: return x > 0 ? scalar(log10(x)) : nil
                case .ln: return x > 0 ? scalar(log(x)) : nil
                default: return nil
                }
            }
        }
    }
}

// MARK: - Value helpers

extension CommandBarExpressions.Value {
    var isTemperature: Bool { dims.temperature != 0 }

    /// Refuse overflow at the step that produced it, before a later operation
    /// could turn it into a plausible answer (for example, zero divided by infinity).
    var finiteValue: Self? {
        guard si.isFinite else { return nil }
        if let unit, !unit.scale.isFinite || unit.scale <= 0 { return nil }
        return self
    }
}

// MARK: - Unit composition

extension CommandBarExpressions {
    static func root(_ operand: Value, degree: Double) -> Value? {
        guard degree.isFinite, degree != 0, !operand.isTemperature else { return nil }
        let integer = Int(exactly: degree)
        let negative = operand.si < 0
        if negative && integer?.isMultiple(of: 2) != false { return nil }
        let magnitude = pow(negative ? -operand.si : operand.si, 1 / degree)
        guard magnitude.isFinite else { return nil }
        let answer = negative ? -magnitude : magnitude
        if let unit = operand.unit {
            guard let n = integer, n > 1, operand.dims.allDivisible(by: n) else { return nil }
            return quantity(answer, rootUnit(unit, degree: n))
        }
        return scalar(answer)
    }

    /// Builds a compound unit from a numerator and denominator, preferring an
    /// existing catalog unit whose dimensions and scale match.
    static func compound(numerator: CommandBarUnitCatalog.Unit,
                         denominator: CommandBarUnitCatalog.Unit) -> CommandBarUnitCatalog.Unit {
        let dims = numerator.dimensions / denominator.dimensions
        let scale = numerator.scale / denominator.scale
        return resolve(dims: dims, scale: scale, symbol: "\(numerator.symbol)/\(denominatorSymbol(denominator))")
    }

    static func reciprocal(_ unit: CommandBarUnitCatalog.Unit) -> CommandBarUnitCatalog.Unit {
        resolve(dims: unit.dimensions.negated(), scale: 1 / unit.scale,
                symbol: "1/\(denominatorSymbol(unit))")
    }

    private static func denominatorSymbol(_ unit: CommandBarUnitCatalog.Unit) -> String {
        let symbol = unit.symbol
        return symbol.contains("/") || symbol.contains("·") ? "(\(symbol))" : symbol
    }

    static func productUnit(_ left: CommandBarUnitCatalog.Unit,
                            _ right: CommandBarUnitCatalog.Unit) -> CommandBarUnitCatalog.Unit {
        if left.id == right.id, let square = CommandBarUnitCatalog.squaredPartners[left.id] {
            return square
        }
        let dims = left.dimensions * right.dimensions
        let scale = left.scale * right.scale
        return resolve(dims: dims, scale: scale, symbol: "\(left.symbol)·\(right.symbol)")
    }

    static func rootUnit(_ unit: CommandBarUnitCatalog.Unit,
                         degree: Int) -> CommandBarUnitCatalog.Unit {
        let dims = unit.dimensions.dividedExponents(by: degree)
        if let rooted = CommandBarUnitCatalog.rootedPartners[unit.id], rooted.dimensions == dims {
            return rooted
        }
        // A hectare, for example, has no named square-root unit. Report the
        // resulting length in meters instead of labeling it as an area.
        if let base = CommandBarUnitCatalog.linearUnits(for: dims).first(where: { $0.scale == 1 }) {
            return base
        }
        let radical = degree == 2 ? "√" : degree == 3 ? "∛" : "root \(degree) of "
        return resolve(dims: dims, scale: pow(unit.scale, 1 / Double(degree)),
                       symbol: "\(radical)(\(unit.symbol))")
    }

    /// Finds a catalog unit matching the dimensions and scale, or synthesizes
    /// one carrying the composed symbol when no catalog unit fits.
    static func resolve(dims: CommandBarUnitCatalog.Dimensions,
                        scale: Double,
                        symbol: String) -> CommandBarUnitCatalog.Unit {
        let options = CommandBarUnitCatalog.linearUnits(for: dims)
        return options.first { scalesMatch($0.scale, scale) }
            ?? Unit("composite", dims, scale: scale, symbol: symbol, names: [])
    }

    static func scalesMatch(_ a: Double, _ b: Double) -> Bool {
        guard a.isFinite, b.isFinite else { return false }
        if a == b { return true }
        let magnitude = max(abs(a), abs(b))
        return magnitude == 0 ? true : abs(a - b) <= magnitude * 1e-9
    }
}
