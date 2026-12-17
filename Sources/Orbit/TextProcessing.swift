import CryptoKit
import Foundation

struct TransformError: Error, Equatable {
  let message: String
  init(_ message: String) { self.message = message }
}

enum TextStep: String, CaseIterable, Codable {
  case trim = "Trim lines"
  case spaces = "Collapse spaces"
  case blank = "Drop blank lines"
  case unique = "Remove duplicates"
  case ascending = "Sort A–Z"
  case descending = "Sort Z–A"
  case reverse = "Reverse lines"
  case number = "Number lines"
  case bullet = "Bullet list"
  case join = "Join with spaces"
  case comma = "Join with commas"
  case upper = "UPPERCASE"
  case lower = "lowercase"
  case title = "Title Case"
  case accents = "Remove accents"

  static let defaults: [TextStep] = [.trim, .blank, .unique]
  static let maxSteps = 12
  static func apply(_ steps: [TextStep], to input: String) throws -> String {
    guard input.utf8.count <= 65536, steps.count <= maxSteps else {
      throw TransformError("Use up to 64 KiB and 12 steps.")
    }
    if steps.isEmpty || input.isEmpty { return input }
    var lines = input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
    // Treat a terminal newline as a delimiter, not an extra list item.
    if lines.last == "" { lines.removeLast() }
    guard lines.count <= 5000 else { throw TransformError("Use up to 5,000 lines.") }
    for step in steps {
      try Task.checkCancellation()
      switch step {
      case .trim: lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }
      case .spaces: lines = lines.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
      case .blank: lines.removeAll { $0.allSatisfy(\.isWhitespace) }
      case .unique:
        var seen = Set<String>()
        lines = lines.filter { seen.insert($0).inserted }
      case .ascending: lines.sort { $0.localizedStandardCompare($1) == .orderedAscending }
      case .descending: lines.sort { $0.localizedStandardCompare($1) == .orderedDescending }
      case .reverse: lines.reverse()
      case .number: lines = lines.enumerated().map { "\($0.offset + 1). \($0.element)" }
      case .bullet: lines = lines.map { "• " + $0 }
      case .join: lines = [lines.joined(separator: " ")]
      case .comma: lines = [lines.joined(separator: ", ")]
      case .upper: lines = lines.map { $0.uppercased() }
      case .lower: lines = lines.map { $0.lowercased() }
      case .title: lines = lines.map { $0.capitalized }
      case .accents: lines = lines.map { $0.folding(options: .diacriticInsensitive, locale: .current) }
      }
      guard lines.reduce(0, { $0 + $1.utf8.count + 1 }) <= 131072 else {
        throw TransformError("Result exceeds 128 KiB.")
      }
    }
    return lines.joined(separator: "\n")
  }
}

struct TextRecipe: Codable, Equatable {
  let name: String
  let steps: [TextStep]
  static func decode(_ data: Data) -> [Self] {
    guard data.count < 65536, let values = try? JSONDecoder().decode([Self].self, from: data),
      values.count <= 20, Set(values.map(\.name)).count == values.count,
      values.allSatisfy({ !$0.name.isEmpty && $0.name.count <= 30 && !$0.steps.isEmpty && $0.steps.count <= TextStep.maxSteps })
    else { return [] }
    return values
  }
}

enum DeveloperAction: String, CaseIterable {
  case detect = "Auto detect"
  case pretty = "Format JSON"
  case compact = "Minify JSON"
  case unix = "Unix → date"
  case iso = "ISO date → Unix"
  case base64 = "Encode Base64"
  case unbase64 = "Decode Base64"
  case url = "Encode URL component"
  case unurl = "Decode URL component"
  case hash = "SHA-256"
  case hash512 = "SHA-512"
  case uuid = "Generate UUIDs"

  static func guess(_ value: String) -> Self? {
    if value.first == "{" || value.first == "[" { return .pretty }
    if [10, 13].contains(value.drop(while: { $0 == "-" }).count), Int64(value) != nil { return .unix }
    if value.contains("T"), parseDate(value) != nil { return .iso }
    if value.contains("%"), value.removingPercentEncoding != nil { return .unurl }
    if value.count >= 4, let data = Data(base64Encoded: value), data.base64EncodedString() == value,
      let decoded = String(data: data, encoding: .utf8), !decoded.contains(where: { $0.isNewline == false && $0.asciiValue.map { $0 < 32 } == true })
    { return .unbase64 }
    return nil
  }

  static func identifiers(_ count: Int) -> String {
    (0..<min(100, max(1, count))).map { _ in UUID().uuidString.lowercased() }.joined(separator: "\n")
  }

  private static func parseDate(_ value: String) -> Date? {
    guard value.utf8.count <= 35,
      value.wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,3})?(Z|[+-][0-9]{2}:[0-9]{2})/#) != nil
    else { return nil }
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.isLenient = false
    parser.dateFormat = value.contains(".") ? "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX" : "yyyy-MM-dd'T'HH:mm:ssXXXXX"
    return parser.date(from: value)
  }

  func run(_ input: String) throws -> String {
    guard input.utf8.count <= 65536 else { throw TransformError("Use up to 64 KiB of text.") }
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    switch self {
    case .detect:
      guard let action = Self.guess(trimmed) else { throw TransformError("Choose a conversion above.") }
      return try action.run(input)
    case .pretty, .compact: return try Self.json(input, pretty: self == .pretty)
    case .unix:
      guard let timestamp = Int64(trimmed), let digits = [1...10, 13...13].first(where: {
        $0.contains(trimmed.hasPrefix("-") ? trimmed.count - 1 : trimmed.count)
      }) else { throw TransformError("Use Unix seconds or 13-digit milliseconds.") }
      let date = Date(timeIntervalSince1970: Double(timestamp) / (digits.lowerBound == 13 ? 1000 : 1))
      let utc = ISO8601DateFormatter()
      utc.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let local = DateFormatter()
      local.dateStyle = .medium
      local.timeStyle = .long
      return utc.string(from: date) + "\n" + local.string(from: date)
    case .iso:
      guard let date = Self.parseDate(trimmed) else { throw TransformError("Use ISO 8601, e.g. 2026-05-01T12:00:00Z.") }
      let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
      return ms % 1000 == 0 ? String(ms / 1000) : "\(ms) ms"
    case .base64: return Data(input.utf8).base64EncodedString()
    case .unbase64:
      let compact = trimmed.filter { !$0.isWhitespace }
      guard let data = Data(base64Encoded: compact), data.base64EncodedString() == compact,
        let text = String(data: data, encoding: .utf8) else { throw TransformError("Expected Base64 containing UTF-8 text.") }
      return text
    case .url:
      let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
      guard let encoded = input.addingPercentEncoding(withAllowedCharacters: safe) else { throw TransformError("Invalid text.") }
      return encoded
    case .unurl:
      guard let text = input.removingPercentEncoding else { throw TransformError("Invalid URL encoding.") }
      return text
    case .hash: return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    case .hash512: return SHA512.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    case .uuid: throw TransformError("Choose Generate to create UUIDs.")
    }
  }

  // Keep number tokens, duplicate keys, escapes and key order intact. Foundation is
  // only a validator. Never round-trip a large integer through NSNumber.
  private static func json(_ input: String, pretty: Bool) throws -> String {
    let invalid = TransformError("Invalid JSON. Check commas, quotes and brackets.")
    var output = [UInt8]()
    var quoted = false, escaped = false
    var depth = 0
    var last: UInt8?
    func newline() {
      guard pretty else { return }
      output.append(10)
      output.append(contentsOf: repeatElement(32, count: 2 * depth))
    }
    for c in input.utf8 {
      guard output.count < 262144 else { throw TransformError("Formatted JSON exceeds 256 KiB.") }
      if quoted {
        if escaped { escaped = false }
        else if c == 92 { escaped = true }
        else if c == 34 { quoted = false }
        output.append(c)
        continue
      }
      if [9, 10, 13, 32].contains(c) { continue }
      if c == 125 || c == 93 {
        depth -= 1
        guard depth >= 0, last != 44 else { throw invalid }
        if last != 123 && last != 91 { newline() }
      } else if last == 123 || last == 91 || last == 44 { newline() }
      if c == 91 || c == 123 {
        depth += 1
        guard depth <= 64 else { throw TransformError("JSON is more than 64 levels deep.") }
      }
      if c == 34 { quoted = true }
      output.append(c)
      if pretty && c == 58 { output.append(32) }
      last = c
    }
    guard !quoted, depth == 0, (try? JSONSerialization.jsonObject(with: Data(input.utf8), options: [.fragmentsAllowed])) != nil
    else { throw invalid }
    return String(decoding: output, as: UTF8.self)
  }
}
