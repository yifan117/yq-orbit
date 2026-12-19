import Foundation

// Reference prices in USD per million tokens, standard tier, 18 Dec 2026.
// See the pricing links in the Rates panel. These are comparison scenarios.
enum TokenRate: String, CaseIterable {
  case astra = "GPT-6.3 Astra", sol = "GPT-6.2 Sol"
  case sonnet = "Sonnet 5.5", opus = "Opus 5.5"

  var prices: (input: Double, cached: Double, write: Double, output: Double) {
    switch self {
    case .astra: return (8, 0.40, 10, 40)
    case .sol: return (2, 0.10, 2.50, 10)
    case .sonnet: return (2, 0.10, 2.50, 10)
    case .opus: return (4, 0.20, 5, 20)
    }
  }

  func cost(_ counts: TokenMix) -> Double {
    let p = prices
    return (counts.input * p.input + counts.cached * p.cached + counts.write * p.write
            + counts.output * p.output) / 1_000_000
  }
}

struct TokenMix {
  var input = 0.0
  var cached = 0.0
  var write = 0.0
  var output = 0.0
  var total: Double { input + cached + write + output }

  mutating func add(_ other: Self) {
    input += other.input
    cached += other.cached
    write += other.write
    output += other.output
  }

  static func codex(_ counts: CodexSession.Counts) -> Self? {
    guard counts.valid, let input = counts.inputTokens, let cached = counts.cachedInputTokens,
      let output = counts.outputTokens, cached <= input, counts.totalTokens > 0,
      input == counts.totalTokens - output else { return nil }
    // Reasoning is part of output. Cached reads are already in input.
    return Self(input: Double(input - cached), cached: Double(cached), output: Double(output))
  }

  static func claude(_ counts: ClaudeResponse.Counts) -> Self? {
    guard counts.total != nil else { return nil }
    return Self(input: Double(counts.inputTokens), cached: Double(counts.cacheReadInputTokens ?? 0),
                write: Double(counts.cacheCreationInputTokens ?? 0), output: Double(counts.outputTokens))
  }
}

enum CodexMix: String {
  case assumed, local

  static let assumption = TokenMix(input: 9, cached: 90, output: 1)

  func usdPerMillion(_ rate: TokenRate, sample: TokenMix) -> Double {
    let mix = self == .local && sample.total > 0 ? sample : Self.assumption
    return rate.cost(mix) * 1_000_000 / mix.total
  }

  // Local dates have their own input/cache/output counts. Only the assumed
  // scenario replaces them with the same proportions for every day.
  func cost(_ counts: TokenMix, rate: TokenRate) -> Double {
    switch self {
    case .local: return rate.cost(counts)
    case .assumed: return counts.total / 1_000_000 * usdPerMillion(rate, sample: counts)
    }
  }
}

struct TokenHistory {
  var codex = TokenMix()
  var claude = TokenMix()
  var sessions = 0
  var messages = 0
  var incomplete = false
  var codexDays = [Date: TokenMix]()
  var claudeDays = [Date: TokenMix]()

  // Keep the token source independent of the pricing assumption.
  func estimate(lifetime: Int?, openAI: TokenRate, anthropic: TokenRate,
                mix: CodexMix = .local) -> Estimate {
    let account = lifetime.flatMap { $0 >= 0 ? Double($0) : nil }
    let tokens = account ?? (codex.total > 0 ? codex.total : nil)
    let basis: CodexMix = codex.total > 0 ? mix : .assumed
    let blended = basis.usdPerMillion(openAI, sample: codex)
    let value = tokens.map { $0 / 1_000_000 * blended }
    let claudeValue = messages > 0 ? anthropic.cost(claude) : nil
    return Estimate(mix: basis, codexCount: tokens, account: account != nil, usdPerMillion: blended,
                    codex: value, claude: claudeValue)
  }

  struct Estimate {
    let mix: CodexMix
    let codexCount: Double?
    let account: Bool
    let usdPerMillion: Double
    let codex: Double?
    let claude: Double?
    var sum: Double? {
      guard codex != nil || claude != nil else { return nil }
      return (codex ?? 0) + (claude ?? 0)
    }
  }
}

actor TokenHistoryReader {
  private struct Message: Decodable {
    struct Body: Decodable {
      let id: String
      let model: String
      let usage: ClaudeResponse.Counts
    }
    let timestamp: String?
    let type: String
    let message: Body
  }

  private struct DatedUsage {
    let date: Date?
    let mix: TokenMix
  }

  private struct Record {
    let updated: Date
    let size: Int
    let identifier: AnyHashable?
    var ledger = CodexDailyLedger()
    var messages = [String: DatedUsage]()
    var partial = false
  }
  private var cache = [URL: Record]()
  private var zone: TimeZone?

  func scan(codex: URL = CodexSession.directory,
            claude: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")) throws -> TokenHistory {
    let calendar = UsagePeriod.calendar()
    if zone != calendar.timeZone { cache.removeAll(); zone = calendar.timeZone }
    var history = TokenHistory()
    var current = [URL: Record]()
    var unique = [String: DatedUsage]()
    let fm = FileManager.default
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey, .fileResourceIdentifierKey]
    for root in [codex, claude] {
      if !fm.fileExists(atPath: root.path) { continue }
      var skipped = false
      guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
        let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
          options: [.skipsHiddenFiles, .skipsPackageDescendants],
          errorHandler: { _, _ in skipped = true; return true })
      else { history.incomplete = true; continue }
      for case let url as URL in files {
        try Task.checkCancellation()
        guard url.pathExtension == "jsonl", root == claude || url.lastPathComponent.hasPrefix("rollout-") else { continue }
        guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
          info.isSymbolicLink == false, let date = info.contentModificationDate, let size = info.fileSize
        else { skipped = true; continue }
        let identifier = info.fileResourceIdentifier as? AnyHashable
        var entry = Record(updated: date, size: size, identifier: identifier)
        if let saved = cache[url], saved.identifier == identifier, saved.updated == date, saved.size == size {
          entry = saved
        } else if root == codex {
          if let saved = cache[url], saved.size < size, saved.identifier == identifier {
            entry.ledger = saved.ledger
          }
          do { try entry.ledger.update(url, calendar: calendar) }
          catch is CancellationError { throw CancellationError() }
          catch { skipped = true; continue }
          entry.partial = entry.ledger.partial
        } else {
          do { try readClaude(url, into: &entry) }
          catch is CancellationError { throw CancellationError() }
          catch { skipped = true; continue }
        }
        current[url] = entry
        if !entry.ledger.days.isEmpty {
          history.sessions += 1
          for (day, mix) in entry.ledger.days {
            history.codex.add(mix)
            history.codexDays[day, default: TokenMix()].add(mix)
          }
        }
        unique.merge(entry.messages) { $0.mix.total >= $1.mix.total ? $0 : $1 }
        if entry.partial { skipped = true }
      }
      if skipped { history.incomplete = true }
    }
    cache = current
    history.messages = unique.count
    for usage in unique.values {
      history.claude.add(usage.mix)
      if let date = usage.date {
        history.claudeDays[calendar.startOfDay(for: date), default: TokenMix()].add(usage.mix)
      }
    }
    return history
  }

  // Stream the file without retaining message text. Repeated/forked messages
  // share an ID and contribute only their fullest recorded counters.
  private func readClaude(_ url: URL, into record: inout Record) throws {
    guard OrbitState.isLocalFile(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var metadata = stat()
    guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG else {
      throw CocoaError(.fileReadUnknown)
    }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let marker = Data(#""usage""#.utf8)
    var line = Data()
    var oversized = false
    while let chunk = try file.read(upToCount: 128 * 1024), !chunk.isEmpty {
      try Task.checkCancellation()
      var start = chunk.startIndex
      while start < chunk.endIndex {
        let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
        if line.count + end - start > 2_097_152 { oversized = true; record.partial = true }
        if !oversized { line.append(chunk[start..<end]) }
        guard end < chunk.endIndex else { break }
        start = end + 1
        defer { line.removeAll(keepingCapacity: true); oversized = false }
        guard !oversized, line.range(of: marker) != nil else { continue }
        guard let event = try? decoder.decode(Message.self, from: line) else { record.partial = true; continue }
        let body = event.message
        guard event.type == "assistant", body.model != "<synthetic>" else { continue }
        guard !body.id.isEmpty, body.id.utf8.count <= 256, let mix = TokenMix.claude(body.usage)
        else { record.partial = true; continue }
        if record.messages[body.id].map({ $0.mix.total > mix.total }) != true {
          record.messages[body.id] = DatedUsage(date: event.timestamp.flatMap(usageTimestamp), mix: mix)
        }
      }
    }
    if !line.isEmpty { record.partial = true }
  }
}
