import Foundation

// Local rollouts are independent of the signed-in account. Never combine them
// with the account report, or sum repeated cumulative events within a file.
struct CodexSession: Identifiable {
  struct Counts: Decodable {
    let inputTokens: Int?
    let cachedInputTokens: Int?
    let outputTokens: Int?
    let reasoningOutputTokens: Int?
    let totalTokens: Int
    var valid: Bool {
      [inputTokens, cachedInputTokens, outputTokens, reasoningOutputTokens, totalTokens]
        .compactMap { $0 }.allSatisfy { $0 >= 0 }
    }
  }
  struct Event: Decodable {
    struct Payload: Decodable {
      struct Info: Decodable {
        let totalTokenUsage: Counts?
        let lastTokenUsage: Counts?
      }
      let type: String
      let info: Info?
    }
    let type: String
    let timestamp: String
    let payload: Payload
  }

  private struct Header: Decodable {
    struct Metadata: Decodable { let cwd: String }
    let type: String
    let payload: Metadata
  }

  let id: String
  let project: String?
  let date: Date
  let counts: Counts
  let last: Counts?

  static var directory: URL {
    let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap {
      $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
    } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    return home.appendingPathComponent("sessions")
  }

  static func read(_ url: URL) throws -> CodexSession? {
    guard OrbitState.isLocalFile(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else {
      throw CocoaError(.fileReadUnknown)
    }
    // Only decode the working directory from the header. Keep its final component.
    var project: String?
    if let head = try file.read(upToCount: 65_536), let end = head.firstIndex(of: 10),
       let header = try? JSONDecoder().decode(Header.self, from: head[..<end]),
       header.type == "session_meta", header.payload.cwd.hasPrefix("/") {
      project = (header.payload.cwd as NSString).lastPathComponent
    }
    // Sessions can exceed a gigabyte. Only scan complete, small counter lines
    // in the final MiB, skipping a partial write and any truncated first line.
    let limit = 1 << 20
    let offset = max(0, metadata.st_size - off_t(limit))
    try file.seek(toOffset: UInt64(offset))
    guard let tail = try file.read(upToCount: limit) else { return nil }
    let lines = tail.split(separator: 10, omittingEmptySubsequences: false)
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let timestamp = ISO8601DateFormatter()
    timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let marker = Data(#""token_count""#.utf8)
    for line in lines.dropFirst(offset > 0 ? 1 : 0).dropLast().reversed() {
      guard line.count < 65_536, line.range(of: marker) != nil,
        let event = try? decoder.decode(Event.self, from: line),
        event.type == "event_msg", event.payload.type == "token_count",
        let info = event.payload.info, let counts = info.totalTokenUsage, counts.valid,
        let date = timestamp.date(from: event.timestamp) ?? ISO8601DateFormatter().date(from: event.timestamp)
      else { continue }
      let last = info.lastTokenUsage
      return CodexSession(id: url.deletingPathExtension().lastPathComponent,
                          project: project, date: date, counts: counts, last: last?.valid == true ? last : nil)
    }
    return nil
  }
}

// Keep only decoded counters for unchanged files, scoped to one watch.
actor CodexSessionReader {
  private struct Entry {
    let modified: Date
    let session: CodexSession
  }
  private var entries = [URL: Entry]()

  func recent(in directory: URL = CodexSession.directory) throws -> [CodexSession] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
    let manager = FileManager.default
    guard (try directory.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false,
      let files = manager.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants])
    else { throw CocoaError(.fileReadUnknown) }
    var recent = [(url: URL, date: Date)]()
    for case let url as URL in files {
      try Task.checkCancellation()
      if files.level > 4 { files.skipDescendants(); continue }
      guard url.lastPathComponent.hasPrefix("rollout-"), url.pathExtension == "jsonl",
        let metadata = try? url.resourceValues(forKeys: keys), metadata.isRegularFile == true,
        metadata.isSymbolicLink == false, let date = metadata.contentModificationDate
      else { continue }
      recent.append((url, date))
    }
    var current = [URL: Entry]()
    for item in recent.sorted(by: { $0.date > $1.date }).prefix(8) {
      try Task.checkCancellation()
      if let cached = entries[item.url], cached.modified == item.date {
        current[item.url] = cached
      } else if let session = try? CodexSession.read(item.url) {
        current[item.url] = Entry(modified: item.date, session: session)
      }
    }
    entries = current
    return current.values.map(\.session).sorted { $0.date > $1.date }
  }
}
