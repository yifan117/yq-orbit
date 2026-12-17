import SwiftUI

/// A deliberately small grammar. No user input reaches an evaluator, script or predicate.
enum PadMath {
  struct Answer: Equatable {
    let line: Int
    let text: String
    let error: Bool
  }
  struct Problem: Error {
    let message: String
    init(_ message: String) { self.message = message }
  }
  static let maxBytes = 8192
  static let units: [String: (family: String, scale: Decimal)] = [
    "mm": ("length", 0.001), "cm": ("length", 0.01), "m": ("length", 1),
    "km": ("length", 1000), "mi": ("length", 1609.344), "ft": ("length", 0.3048),
    "in": ("length", 0.0254), "yd": ("length", 0.9144),
    "g": ("mass", 1), "kg": ("mass", 1000), "lb": ("mass", 453.59237),
    "oz": ("mass", 28.349523125), "ms": ("time", 0.001), "s": ("time", 1),
    "min": ("time", 60), "h": ("time", 3600), "day": ("time", 86400),
    "ml": ("volume", 1), "l": ("volume", 1000)
  ]
  static func format(_ number: Decimal) -> String {
    var value = number
    var rounded = Decimal()
    NSDecimalRound(&rounded, &value, 10, .plain)
    return NSDecimalNumber(decimal: rounded == 0 ? number : rounded).stringValue
  }
  static func lines(_ text: String) -> [Answer] {
    guard text.utf8.count <= maxBytes else { return [Answer(line: 1, text: "Limit 8 KiB", error: true)] }
    let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    guard rows.count <= 100 else { return [Answer(line: 1, text: "Limit 100 lines", error: true)] }
    var values = [String: Decimal]()
    var output = [Answer]()
    for (i, row) in rows.enumerated() {
      let line = i + 1
      let source = (row.prefix { $0 != "#" }).trimmingCharacters(in: .whitespaces).lowercased()
      if source.isEmpty { continue }
      do {
        guard source.utf8.count <= 512 else { throw Problem("Line too long") }
        let pieces = source.components(separatedBy: "=")
        guard pieces.count <= 2 else { throw Problem("Use one =") }
        var name: String?
        if pieces.count == 2 {
          let key = pieces[0].trimmingCharacters(in: .whitespaces)
          guard key.first?.isLetter == true, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
            !key.hasPrefix("line"), !["ans","of","to"].contains(key) else { throw Problem("Invalid name") }
          name = key
          values[key] = nil
        }
        var parser = Parser(chars: Array(pieces.last ?? ""), values: values)
        var value = try parser.sum(0)
        var suffix = ""
        if !parser.atEnd {
          let from = parser.word()
          let operation = parser.word()
          let to = parser.word()
          guard ["in", "to"].contains(operation), parser.atEnd,
            let a = units[from], let b = units[to], a.family == b.family
          else { throw Problem("Check expression") }
          value = value * a.scale / b.scale
          suffix = " " + to
        }
        guard !value.isNaN else { throw Problem("Out of range") }
        values["line\(line)"] = value
        values["ans"] = value
        if let name { values[name] = value }
        output.append(Answer(line: line, text: format(value) + suffix, error: false))
      } catch {
        values["ans"] = nil
        output.append(Answer(line: line, text: (error as? Problem)?.message ?? "Invalid", error: true))
      }
    }
    return output
  }

  private struct Parser {
    let chars: [Character]
    let values: [String: Decimal]
    var i = 0
    var current: Character? { i < chars.count ? chars[i] : nil }
    var atEnd: Bool { mutating get { skip(); return current == nil } }
    mutating func skip() { while current?.isWhitespace == true { i += 1 } }
    mutating func eat(_ token: Character) -> Bool {
      skip()
      if current == token { i += 1; return true }
      return false
    }
    mutating func word() -> String {
      skip()
      let start = i
      while let c = current, c.isLetter || c.isNumber || c == "_" { i += 1 }
      return String(chars[start..<i])
    }
    mutating func sum(_ depth: Int) throws -> Decimal {
      guard depth < 32 else { throw Problem("Too many brackets") }
      var value = try product(depth).number
      while true {
        let plus = eat("+")
        guard plus || eat("-") || eat("−") else { return value }
        let rhs = try product(depth)
        let amount = rhs.percent ? value * rhs.number : rhs.number
        value = plus ? value + amount : value - amount
      }
    }
    mutating func product(_ depth: Int) throws -> (number: Decimal, percent: Bool) {
      var (number, percent) = try atom(depth)
      while true {
        let divide = eat("/") || eat("÷")
        if !divide && !eat("*") && !eat("×") {
          let before = i
          if !percent || word() != "of" { i = before; break }
        }
        let rhs = try atom(depth).0
        guard !divide || rhs != 0 else { throw Problem("Division by zero") }
        number = divide ? number / rhs : number * rhs
        percent = false
      }
      return (number, percent)
    }
    mutating func atom(_ depth: Int) throws -> (Decimal, Bool) {
      let negative = eat("-") || eat("−")
      if !negative { _ = eat("+") }
      var result: Decimal
      if eat("(") {
        result = try sum(depth + 1)
        guard eat(")") else { throw Problem("Missing )") }
      } else if current?.isLetter == true {
        guard let value = values[word()] else { throw Problem("Unknown name") }
        result = value
      } else {
        let start = i
        var dots = 0
        while let c = current, (c.isASCII && c.isNumber) || c == "." {
          if c == "." { dots += 1 }
          i += 1
        }
        guard dots <= 1, i - start > dots, i - start - dots <= 38,
          let value = Decimal(string: String(chars[start..<i]), locale: Locale(identifier: "en_US_POSIX"))
        else { throw Problem("Check number") }
        result = value
        if current == "k", i + 1 == chars.count || !chars[i+1].isLetter { result *= 1000; i += 1 }
      }
      if negative { result = -result }
      let percent = eat("%")
      return (percent ? result / 100 : result, percent)
    }
  }
}

@MainActor final class MathDraft: ObservableObject {
  @Published var text = "" { didSet { answers = PadMath.lines(text) } }
  private(set) var answers = [PadMath.Answer]()
}

struct MathPad: View {
  @ObservedObject var draft: MathDraft
  var body: some View {
    VStack(spacing: 9) {
      HStack {
        Text("One calculation per line").foregroundStyle(secondaryInk)
        Spacer()
        Menu("Examples") {
          Button("Percentages") { append("base = 120\nbase + 15%\nbase / 2") }
          Button("Unit conversions") { append("10 km to mi\n90 min in h\n2 lb to g") }
          Button("Variables") { append("price = 12.50\ncount = 6\nprice * count\n10% of ans") }
        }.menuStyle(.borderlessButton).fixedSize()
        Button("Clear") { draft.text = "" }.disabled(draft.text.isEmpty)
      }
      HStack(spacing: 8) {
        LocalEditor(text: $draft.text, hint: "hours = 8\nrate = 55\nhours × rate\nans + 10%", label: "Calculations")
        ScrollView {
          VStack(spacing: 5) {
            if draft.answers.isEmpty {
              Text("Results appear here.\nClick one to copy it.").foregroundStyle(secondaryInk).padding(.top, 12)
            }
            ForEach(draft.answers, id: \.line) { answer in
              Button { ClipboardStore.copy(answer.text) } label: {
                HStack {
                  Text("\(answer.line)").font(.caption).foregroundStyle(secondaryInk)
                  Spacer(minLength: 4)
                  Text(answer.text).monospacedDigit().foregroundStyle(answer.error ? Color.red : peach)
                    .multilineTextAlignment(.trailing).textSelection(.disabled)
                }.padding(7).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
              }.disabled(answer.error).help(answer.error ? answer.text : "Copy result from line \(answer.line)")
            }
          }.frame(maxWidth: .infinity)
        }.frame(width: 184)
      }
      HStack {
        Text("Use ans or line2 for earlier results.  # adds a note.").foregroundStyle(secondaryInk)
        Spacer()
        Button("Copy results") {
          ClipboardStore.copy(draft.answers.map(\.text).joined(separator: "\n"))
        }.foregroundStyle(peach).disabled(draft.answers.isEmpty || draft.answers.contains(where: \.error))
      }.font(.caption)
    }
  }
  private func append(_ example: String) {
    draft.text += (draft.text.isEmpty ? "" : "\n") + example
  }
}
