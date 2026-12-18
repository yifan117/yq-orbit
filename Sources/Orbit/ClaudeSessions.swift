import SwiftUI

// Each Claude Code assistant message has its own usage. Only show the latest
// response in each file, avoiding double-counting repeated streaming rows.
struct ClaudeResponse: Identifiable {
  struct Event: Decodable {
    struct Message: Decodable {
      let model: String
      let usage: Counts
    }
    let type: String
    let timestamp: String
    let cwd: String?
    let message: Message
  }
  struct Counts: Decodable {
    let inputTokens: Int
    let outputTokens: Int
    let cacheCreationInputTokens: Int?
    let cacheReadInputTokens: Int?
    private var parts: [Int] {
      [inputTokens, outputTokens, cacheCreationInputTokens ?? 0, cacheReadInputTokens ?? 0]
    }
    var total: Int? {
      guard parts.allSatisfy({ (0...1_000_000_000_000).contains($0) }) else { return nil }
      return parts.reduce(0, +)
    }
  }
  let id: String
  let project: String?
  let date: Date
  let model: String
  let usage: Counts
  let total: Int

  static func read(_ url: URL) throws -> ClaudeResponse? {
    guard OrbitState.isLocalFile(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else {
      throw CocoaError(.fileReadUnknown)
    }
    let limit = 1 << 20
    let start = max(0, metadata.st_size - off_t(limit))
    try file.seek(toOffset: UInt64(start))
    guard let data = try file.read(upToCount: limit) else { return nil }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let lines = data.split(separator: 10, omittingEmptySubsequences: false)
    for line in lines.dropFirst(start == 0 ? 0 : 1).dropLast().reversed() {
      guard line.range(of: Data(#""usage""#.utf8)) != nil,
        let event = try? decoder.decode(Event.self, from: line),
        event.type == "assistant", event.message.model != "<synthetic>",
        let total = event.message.usage.total,
        let date = formatter.date(from: event.timestamp) ?? ISO8601DateFormatter().date(from: event.timestamp)
      else { continue }
      return ClaudeResponse(id: url.deletingPathExtension().lastPathComponent,
                            project: event.cwd.map { ($0 as NSString).lastPathComponent },
                            date: date, model: event.message.model, usage: event.message.usage, total: total)
    }
    return nil
  }
}

actor ClaudeSessionReader {
  private var cache = [URL: (Date, ClaudeResponse)]()
  func recent() throws -> [ClaudeResponse] {
    let fm = FileManager.default
    let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
    guard fm.fileExists(atPath: root.path) else { return [] }
    guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
      let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                options: [.skipsHiddenFiles, .skipsPackageDescendants])
    else { throw CocoaError(.fileReadUnknown) }
    var candidates = [(URL, Date)]()
    for case let url as URL in files {
      try Task.checkCancellation()
      if files.level >= 2 { files.skipDescendants() }
      guard url.pathExtension == "jsonl", let info = try? url.resourceValues(forKeys: keys),
        info.isRegularFile == true, info.isSymbolicLink == false, let date = info.contentModificationDate
      else { continue }
      candidates.append((url, date))
    }
    var current = [URL: (Date, ClaudeResponse)]()
    for (url, date) in candidates.sorted(by: { $0.1 > $1.1 }).prefix(8) {
      try Task.checkCancellation()
      if let hit = cache[url], hit.0 == date { current[url] = hit }
      else if let value = try? ClaudeResponse.read(url) { current[url] = (date, value) }
    }
    cache = current
    return current.values.map { $0.1 }.sorted { $0.date > $1.date }
  }
}

struct ClaudeLocalView: View {
  @State private var watching = false
  @State private var responses = [ClaudeResponse]()
  @State private var status = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if watching {
        HStack {
          Text(status).foregroundStyle(secondaryInk)
          Spacer()
          Button("Stop") { watching = false; responses = [] }.foregroundStyle(peach)
        }
        ForEach(responses) { response in
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(response.project ?? "Session").lineLimit(1).truncationMode(.middle)
              Text(response.model).foregroundStyle(secondaryInk).lineLimit(1)
              Spacer()
              Text("\(response.total.formatted()) tokens").foregroundStyle(peach)
            }
            let usage = response.usage
            Text("Input \(usage.inputTokens.formatted()) · Output \(usage.outputTokens.formatted()) · Cache write \(usage.cacheCreationInputTokens?.formatted() ?? "—") · Cache read \(usage.cacheReadInputTokens?.formatted() ?? "—")")
            Text("Last response · \(response.date.formatted()) · #\(response.id.suffix(6))")
              .foregroundStyle(secondaryInk)
          }.font(.system(size: 12)).padding(8).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        }
      } else {
        Text("Recent Claude Code responses").font(.headline)
        Text("Check the latest response from each of eight recent sessions every five seconds. See model, input, output and cache usage.")
        Text("Local logs may contain chats across accounts. Orbit keeps only usage and session details in memory and sends nothing.")
          .foregroundStyle(secondaryInk)
        Button("Watch Claude Code sessions") { status = "Checking…"; watching = true }.buttonStyle(Chip(selected: true))
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .task(id: watching) {
        let reader = ClaudeSessionReader()
        while watching && !Task.isCancelled {
          do {
            let result = try await reader.recent()
            guard !Task.isCancelled else { return }
            responses = result
            status = result.isEmpty ? "No Claude Code responses found on this Mac." : "Latest response per session · Every 5s"
          } catch {
            guard !Task.isCancelled else { return }
            responses = []
            status = "Couldn’t read Claude Code logs."
          }
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
      }
  }
}
