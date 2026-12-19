import Foundation

enum UsageProvider: String, CaseIterable {
  case combined = "Combined", chatGPT = "ChatGPT", claude = "Claude"
}

// Missing provider data stays absent. Each provider is priced before adding the totals.
struct UsageBreakdown {
  let chatGPT: UsagePeriod.Reading?
  let claude: UsagePeriod.Reading?

  init(codex: TokenMix?, claude: TokenMix?, openAI: TokenRate, anthropic: TokenRate, mix: CodexMix) {
    chatGPT = codex.map { .init(tokens: $0.total, usd: mix.cost($0, rate: openAI)) }
    self.claude = claude.map { .init(tokens: $0.total, usd: anthropic.cost($0)) }
  }

  init(accountTokens: Double, blended: Double) {
    chatGPT = .init(tokens: accountTokens, usd: accountTokens / 1_000_000 * blended)
    claude = nil
  }

  subscript(provider: UsageProvider) -> UsagePeriod.Reading? {
    switch provider {
    case .chatGPT: return chatGPT
    case .claude: return claude
    case .combined:
      guard let chatGPT, let claude else { return chatGPT ?? claude }
      return .init(tokens: chatGPT.tokens + claude.tokens, usd: chatGPT.usd + claude.usd)
    }
  }
}

enum UsagePeriod: String, CaseIterable {
  case today = "Today", week = "This week", month = "This month"

  static func calendar(zone: TimeZone = .current) -> Calendar {
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = zone
    return calendar
  }

  func start(at date: Date, in calendar: Calendar) -> Date {
    let component: Calendar.Component
    switch self {
    case .today: component = .day
    case .week: component = .weekOfYear
    case .month: component = .month
    }
    return calendar.dateInterval(of: component, for: date)?.start ?? calendar.startOfDay(for: date)
  }

  struct Reading {
    let tokens: Double
    let usd: Double
  }

  func reading(at now: Date, calendar: Calendar, history: TokenHistory?, days: [CodexActivity.Day],
               openAI: TokenRate, anthropic: TokenRate, blended: Double? = nil,
               provider: UsageProvider = .combined, mix: CodexMix = .local) -> Reading? {
    let beginning = start(at: now, in: calendar)
    if let history, !history.codexDays.isEmpty || !history.claudeDays.isEmpty {
      func sum(_ daily: [Date: TokenMix]) -> TokenMix? {
        var total = TokenMix()
        var found = false
        for (day, mix) in daily where day >= beginning && day <= now {
          total.add(mix)
          found = true
        }
        return found ? total : nil
      }
      let values = UsageBreakdown(codex: sum(history.codexDays), claude: sum(history.claudeDays),
                                  openAI: openAI, anthropic: anthropic, mix: mix)
      return values[provider]
    }
    // Account buckets have date labels only. Never combine them with local
    // activity for the same period or turn an absent day into zero.
    func key(_ date: Date) -> String {
      let parts = calendar.dateComponents([.year, .month, .day], from: date)
      return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    let first = key(beginning), last = key(now)
    let rows = days.filter { $0.startDate >= first && $0.startDate <= last && $0.tokens >= 0 }
    guard !rows.isEmpty else { return nil }
    let count = rows.reduce(0.0) { $0 + Double($1.tokens) }
    let value = blended ?? mix.usdPerMillion(openAI, sample: history?.codex ?? TokenMix())
    return UsageBreakdown(accountTokens: count, blended: value)[provider]
  }
}

// One cursor per session. Only keep a cumulative baseline and daily totals.
// Appending to a long-running session reads just the bytes since its last newline.
struct CodexDailyLedger {
  var offset: off_t = 0
  var previous = TokenMix()
  var days = [Date: TokenMix]()
  var partial = false

  mutating func update(_ url: URL, calendar: Calendar) throws {
    guard OrbitState.isLocalFile(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, let file = fdopen(fd, "r")
    else { Darwin.close(fd); throw CocoaError(.fileReadUnknown) }
    defer { fclose(file) }
    guard fseeko(file, offset, SEEK_SET) == 0 else { throw CocoaError(.fileReadUnknown) }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let capacity = 65_536
    let buf = UnsafeMutablePointer<CChar>.allocate(capacity: capacity)
    defer { buf.deallocate() }
    var continuing = false
    var cursor = offset
    while cursor < info.st_size, fgets(buf, Int32(capacity), file) != nil {
      try Task.checkCancellation()
      let length = strlen(buf)
      guard length > 0 else { throw CocoaError(.fileReadCorruptFile) }
      cursor += off_t(length)
      if buf[length - 1] != 10 { continuing = true; continue }
      offset = cursor
      if continuing { continuing = false; continue }
      guard strstr(buf, #""token_count""#) != nil else { continue }
      let data = Data(bytes: buf, count: length)
      guard let event = try? decoder.decode(CodexSession.Event.self, from: data),
        event.type == "event_msg", event.payload.type == "token_count",
        let counts = event.payload.info?.totalTokenUsage, let mix = TokenMix.codex(counts)
      else { continue }
      guard let date = usageTimestamp(event.timestamp) else { partial = true; continue }
      if mix.total == previous.total { continue }
      let reset = mix.total < previous.total
      let base = reset ? TokenMix() : previous
      let delta = TokenMix(input: mix.input - base.input, cached: mix.cached - base.cached,
                           output: mix.output - base.output)
      previous = mix
      guard min(delta.input, delta.cached, delta.output) >= 0 else { partial = true; continue }
      days[calendar.startOfDay(for: date), default: TokenMix()].add(delta)
    }
    if ferror(file) != 0 { throw CocoaError(.fileReadUnknown) }
  }
}

func usageTimestamp(_ timestamp: String) -> Date? {
  (try? Date(timestamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
    ?? (try? Date(timestamp, strategy: Date.ISO8601FormatStyle()))
}
