import Foundation
import Testing

@testable import Orbit

struct UsagePeriodTests {
  let calendar = UsagePeriod.calendar(zone: TimeZone(identifier: "Australia/Sydney")!)
  let now = usageTimestamp("2026-12-18T06:00:00Z")!

  @Test func sydneyWindowsUseLocalMidnightMondayAndMonthStart() {
    #expect(UsagePeriod.today.start(at: now, in: calendar) == usageTimestamp("2026-12-17T13:00:00Z"))
    #expect(UsagePeriod.week.start(at: now, in: calendar) == usageTimestamp("2026-12-13T13:00:00Z"))
    #expect(UsagePeriod.month.start(at: now, in: calendar) == usageTimestamp("2026-11-30T13:00:00Z"))
    let spring = usageTimestamp("2026-10-04T08:00:00Z")!
    #expect(UsagePeriod.today.start(at: spring, in: calendar) == usageTimestamp("2026-10-03T14:00:00Z"))
  }

  @Test func periodsUseBothLocalProvidersWithoutAddingOverlappingAccountData() throws {
    var history = TokenHistory()
    history.codexDays[UsagePeriod.month.start(at: now, in: calendar)] = TokenMix(input: 1_000_000)
    history.codexDays[UsagePeriod.week.start(at: now, in: calendar)] = TokenMix(cached: 1_000_000)
    history.claudeDays[UsagePeriod.today.start(at: now, in: calendar)] = TokenMix(output: 1_000_000)
    let days = [CodexActivity.Day(startDate: "2026-12-17", tokens: 400)]
    let results = UsagePeriod.allCases.compactMap {
      $0.reading(at: now, calendar: calendar, history: history, days: days, openAI: .astra, anthropic: .sonnet)
    }
    #expect(results.map(\.tokens) == [1_000_000, 2_000_000, 3_000_000])
    #expect(results.map(\.usd) == [10, 10.4, 18.4])
    #expect(UsagePeriod.today.reading(at: now, calendar: calendar, history: nil, days: days,
                                      openAI: .astra, anthropic: .sonnet) == nil)
    let reported = UsagePeriod.week.reading(at: now, calendar: calendar, history: nil, days: days,
                                            openAI: .astra, anthropic: .sonnet, blended: 2)
    #expect(reported?.tokens == 400)
    #expect(reported?.usd == 0.0008)
  }

  @Test func cumulativeSessionCrossesMidnightAndPartialAppend() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    func row(_ date: String, _ total: Int) -> String {
      """
      {"timestamp":"\(date)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(total - 10),"cached_input_tokens":4,"output_tokens":10,"total_tokens":\(total)}}}}
      """ + "\n"
    }
    var ledger = CodexDailyLedger()
    let day = calendar.startOfDay(for: now)
    let initial = row("2026-12-17T12:59:59Z", 60)
    let next = row("2026-12-17T13:00:00.000Z", 75)
    try (initial + initial + next.prefix(15)).write(to: file, atomically: true, encoding: .utf8)
    try ledger.update(file, calendar: calendar)
    #expect(ledger.days[day] == nil)
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data((next.dropFirst(15) + next).utf8))
    try handle.close()
    try ledger.update(file, calendar: calendar)
    #expect(ledger.days[day]?.total == 15)
    #expect(ledger.previous.total == 75)
    #expect(ledger.days.count == 2)
  }

  @Test func exchangeRateDirectionAndFeedValidation() throws {
    let rates = UsageExchange.snapshot
    #expect(abs(rates.multiplier("AUD") * 0.6466 - 1) < 0.000001)
    #expect(rates.multiplier("USD") == 1)
    #expect(abs(rates.multiplier("CNY") * 0.6466 - 4.3361) < 0.000001)
    let xml = rates.perAUD.map { code, rate in
      """
      <cb:exchangeRate test="1"><cb:baseCurrency>AUD</cb:baseCurrency><cb:targetCurrency>\(code)</cb:targetCurrency><cb:value>\(rate)</cb:value><cb:period>2026-12-18</cb:period></cb:exchangeRate>
      """
    }.joined()
    #expect(try UsageExchange.parse(Data(xml.utf8)) == rates)
    #expect(throws: (any Error).self) { try UsageExchange.parse(Data(xml.replacingOccurrences(of: "0.6466", with: "0").utf8)) }
  }

  @Test func freePlanAndUnavailablePlanAreDistinct() {
    #expect(throws: ClaudeUsage.Issue.planRequired) {
      try ClaudeUsage.parse(["subscription_type": "free", "rate_limits_available": false])
    }
    #expect(throws: ClaudeUsage.Issue.unavailable) {
      try ClaudeUsage.parse(["subscription_type": "max", "rate_limits_available": false])
    }
    #expect(throws: ClaudeUsage.Issue.signedOut) {
      try ClaudeUsage.parse(["rate_limits_available": false])
    }
  }

  @Test func hangingClaudeLoginTimesOutAndCanBeCancelled() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try "#!/bin/sh\nexec /bin/sleep 15\n".write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    await #expect(throws: ClaudeUsage.Issue.timedOut) {
      try await ClaudeUsage.login(file, timeout: .milliseconds(30))
    }
    let login = Task { try await ClaudeUsage.login(file) }
    try await Task.sleep(for: .milliseconds(100))
    login.cancel()
    await #expect(throws: CancellationError.self) { try await login.value }
  }
}
