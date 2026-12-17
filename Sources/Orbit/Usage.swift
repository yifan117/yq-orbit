import SwiftUI

enum LimitedFile {
  static func read(_ url: URL, max: Int) throws -> Data {
    guard OrbitState.isLocalFile(url), max > 0, max <= 16_000_000 else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
    // Validate the descriptor we read. Do not follow a replaced final link
    // or block waiting for a writer to a named pipe.
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
      metadata.st_size >= 0, metadata.st_size <= max
    else { throw CocoaError(.fileReadTooLarge) }
    let data = try handle.read(upToCount: max + 1) ?? Data()
    guard data.count <= max else { throw CocoaError(.fileReadTooLarge) }
    return data
  }
}

enum Usage {
  static func tokens(_ data: Data) -> Int? {
    typealias Row = [String: Any]
    func number(_ any: Any?) -> Int? {
      guard let value = any as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
        let x = value as? Int, (0...1_000_000_000_000).contains(x)
      else { return nil }
      return x
    }
    var total = 0
    var cumulative = 0
    var found = false
    var byMessage = [String: Int]()
    func consume(_ obj: Row) {
      let payload = obj["payload"] as? Row
      if let info = payload?["info"] as? Row, let counts = info["total_token_usage"] as? Row,
        let n = number(counts["total_tokens"])
      {
        cumulative = max(cumulative, n)
        found = true
        return
      }
      let message = obj["message"] as? Row
      let usage = (message?["usage"] as? Row) ?? (obj["usage"] as? Row) ?? obj
      var count: Int?
      if let n = number(usage["total_tokens"] ?? usage["totalTokens"]) {
        count = n
      } else {
        // Providers use alternative names for the same input and output counts.
        let parts = [
          number(usage["input_tokens"] ?? usage["prompt_tokens"]),
          number(usage["output_tokens"] ?? usage["completion_tokens"]),
          number(usage["cache_creation_input_tokens"]), number(usage["cache_read_input_tokens"]),
        ].compactMap { $0 }
        if !parts.isEmpty { count = parts.reduce(0, +) }
      }
      guard let count else { return }
      if let id = message?["id"] as? String, !id.isEmpty {
        // Streaming exports can repeat a message with progressively fuller totals.
        let previous = byMessage[id] ?? 0
        byMessage[id] = max(previous, count)
        total += max(0, count - previous)
      } else {
        total += count
      }
      found = true
    }
    if let object = try? JSONSerialization.jsonObject(with: data) {
      if let rows = object as? [Row] {
        rows.forEach(consume)
      } else if let row = object as? Row {
        (row["data"] as? [Row] ?? [row]).forEach(consume)
      }
    } else {
      let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
      let header =
        lines.first?.split(separator: ",", omittingEmptySubsequences: false).map {
          $0.lowercased().filter(\.isLetter)
        } ?? []
      // A JSONL line such as {"total_tokens":4} also normalises to "totaltokens".
      let jsonLines = lines.first?.trimmingCharacters(in: .whitespaces).hasPrefix("{") == true
      let column = jsonLines ? nil : header.firstIndex(of: "totaltokens")
      for (index, line) in lines.enumerated() {
        if let column {
          if index == 0 { continue }
          let fields = line.split(separator: ",", omittingEmptySubsequences: false)
          guard fields.count == header.count,
            let n = number(
              Int(fields[column].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))))
          else {
            return nil
          }
          total += n
          found = true
        } else if !line.allSatisfy(\.isWhitespace) {
          guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Row else {
            return nil
          }
          consume(row)
        }
      }
    }
    return found ? total + cumulative : nil
  }
}

struct UsageView: View {
  @State var items = [String: Int]()
  @State private var importing: String?
  @State var message = "Choose a JSON, JSONL or simple CSV token export. No account connection."
  var body: some View {
    VStack {
      ForEach(["Codex", "Claude Code", "Cursor", "Copilot"], id: \.self) { name in
        HStack {
          Text(name).frame(width: 120, alignment: .leading)
          Text(items[name].map { $0.formatted() + " tokens" } ?? "—").monospacedDigit()
          Spacer()
          Button("Import…") {
            let panel = NSOpenPanel()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            items[name] = nil
            importing = name
            message = "Reading \(name) export…"
            Task {
              defer { importing = nil }
              let count = await Task.detached(priority: .utility) {
                (try? LimitedFile.read(url, max: 16_000_000)).flatMap(Usage.tokens)
              }.value
              if let count {
                items[name] = count
                message = "File totals only · import again to refresh"
              } else {
                message = "Couldn’t read \(name) totals. Check the format and 16 MB limit."
              }
            }
          }.foregroundStyle(peach).disabled(importing != nil)
        }.padding(6)
      }
      Text(message).font(.caption).foregroundStyle(secondaryInk)
    }
  }
}
