import Foundation
import Testing

@testable import Orbit

struct DailyUsageChartTests {
  let calendar = UsagePeriod.calendar(zone: TimeZone(identifier: "Australia/Adelaide")!)
  let now = usageTimestamp("2026-12-18T09:00:00Z")!

  @MainActor @Test func localHistoryChoiceSurvivesReopeningAndCanBeRevoked() throws {
    let suite = "OrbitTests.history." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("local", forKey: "usage.codexMix")
    let first = UsageValuation(defaults: defaults)
    #expect(!first.includeLocal)
    first.includeLocal = true
    first.history = TokenHistory()

    let reopened = UsageValuation(defaults: defaults)
    #expect(reopened.includeLocal)
    #expect(reopened.history == nil)
    let reader = reopened.reader
    reopened.history = TokenHistory()
    reopened.includeLocal = false
    #expect(reopened.history == nil)
    #expect(reopened.reader !== reader)
    #expect(!UsageValuation(defaults: defaults).includeLocal)
    #expect(defaults.string(forKey: "usage.codexMix") == "local")
  }

  @Test func localChartMatchesCardsAndExcludesAccountTotals() throws {
    var history = TokenHistory()
    let today = calendar.startOfDay(for: now)
    let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
    history.codexDays[today] = TokenMix(input: 100_000, cached: 800_000, output: 100_000)
    history.claudeDays[today] = TokenMix(write: 100_000)
    history.claudeDays[yesterday] = TokenMix(output: 1_000_000)
    let days = [CodexActivity.Day(startDate: "2026-12-18", tokens: 2)]
    let chart = DailyUsageSeries(now: now, calendar: calendar, length: 7, page: 0, history: history,
                                 days: days, openAI: .astra, anthropic: .sonnet, blended: 1)
    let card = try #require(UsagePeriod.today.reading(at: now, calendar: calendar, history: history,
                                                    days: days, openAI: .astra, anthropic: .sonnet))
    #expect(chart.points.count == 7)
    #expect(chart.points.last?.reading?.tokens == card.tokens)
    #expect(chart.points.last?.reading?.usd == card.usd)
    #expect(card.tokens == 1_100_000)
    #expect(abs(card.usd - 5.37) < 0.000001)
    #expect(chart.points[5].reading?.usd == 10)
    #expect(chart.points[4].reading == nil)
    #expect(!chart.hasEarlier)
  }

  @Test func filtersPriceEachProviderBeforeCombiningAndMatchPeriods() throws {
    let today = calendar.startOfDay(for: now)
    let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
    let older = try #require(calendar.date(byAdding: .day, value: -9, to: today))
    var history = TokenHistory()
    history.codexDays[today] = TokenMix(input: 1_000_000, cached: 1_000_000)
    history.claudeDays[today] = TokenMix(write: 1_000_000, output: 2_000_000)
    history.claudeDays[yesterday] = TokenMix(cached: 1_000_000)
    history.codexDays[older] = TokenMix(output: 1_000_000)
    let report = [CodexActivity.Day(startDate: "2026-12-18", tokens: 99)]
    func chart(_ provider: UsageProvider) -> DailyUsageSeries {
      DailyUsageSeries(now: now, calendar: calendar, length: 7, page: 0, history: history,
                       days: report, openAI: .sol, anthropic: .opus, blended: 8, provider: provider)
    }
    let combined = chart(.combined), chatGPT = chart(.chatGPT), claude = chart(.claude)
    #expect(combined.hasEarlier && chatGPT.hasEarlier && !claude.hasEarlier)
    #expect(chatGPT.points[5].reading == nil)
    #expect(claude.points[5].reading?.usd == 0.2)
    #expect(combined.points[5].reading?.usd == 0.2)
    let day = try #require(combined.points.last?.breakdown)
    #expect(day.chatGPT?.usd == 2.1)
    #expect(day.claude?.usd == 45)
    #expect(day[.combined]?.tokens == 5_000_000)
    #expect(day[.combined]?.usd == 47.1)
    for provider in UsageProvider.allCases {
      let series = chart(provider)
      for period in UsagePeriod.allCases {
        let card = try #require(period.reading(at: now, calendar: calendar, history: history,
                                              days: report, openAI: .sol, anthropic: .opus, provider: provider))
        let full = DailyUsageSeries(now: now, calendar: calendar, length: 30, page: 0, history: history,
                                    days: report, openAI: .sol, anthropic: .opus, blended: 8, provider: provider)
        let readings = full.points.filter { $0.date >= period.start(at: now, in: calendar) }.compactMap(\.reading)
        #expect(card.tokens == readings.reduce(0) { $0 + $1.tokens })
        #expect(abs(card.usd - readings.reduce(0) { $0 + $1.usd }) < 0.000001)
      }
      #expect(series.points.last?.reading?.tokens == day[provider]?.tokens)
      #expect(series.points.last?.reading?.usd == day[provider]?.usd)
    }
  }

  @Test func missingClaudeNeverFallsBackToCodexOrZero() {
    let days = [CodexActivity.Day(startDate: "2026-12-18", tokens: 1_000_000)]
    var local = TokenHistory()
    local.codexDays[calendar.startOfDay(for: now)] = TokenMix(input: 1_000_000)
    for history: TokenHistory? in [nil, local] {
      let series = DailyUsageSeries(now: now, calendar: calendar, length: 14, page: 0, history: history,
                                    days: days, openAI: .astra, anthropic: .sonnet, blended: 1, provider: .claude)
      #expect(series.points.allSatisfy { $0.reading == nil })
      #expect(UsagePeriod.today.reading(at: now, calendar: calendar, history: history, days: days,
                                        openAI: .astra, anthropic: .sonnet, provider: .claude) == nil)
    }
  }

  @Test func codexMixAppliesToDailyAndPeriodValuesForEitherSource() throws {
    let today = calendar.startOfDay(for: now)
    let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: today))
    var history = TokenHistory(codex: TokenMix(input: 1_000_000, cached: 1_000_000), sessions: 2)
    history.codexDays[today] = TokenMix(cached: 1_000_000)
    history.codexDays[yesterday] = TokenMix(input: 1_000_000)
    history.claudeDays[today] = TokenMix(output: 1_000_000)
    let days = [CodexActivity.Day(startDate: "2026-12-18", tokens: 3_000_000)]
    for mix in [CodexMix.local, .assumed] {
      let rate = history.estimate(lifetime: 3_000_000, openAI: .astra, anthropic: .sonnet, mix: mix).usdPerMillion
      for source: TokenHistory? in [history, nil] {
        let chart = DailyUsageSeries(now: now, calendar: calendar, length: 7, page: 0, history: source,
                                     days: days, openAI: .astra, anthropic: .sonnet, blended: rate, mix: mix)
        let day = try #require(chart.points.last?.reading)
        let card = try #require(UsagePeriod.today.reading(at: now, calendar: calendar, history: source,
          days: days, openAI: .astra, anthropic: .sonnet, blended: rate, mix: mix))
        #expect(day.tokens == card.tokens && day.usd == card.usd)
        if source == nil {
          #expect(day.tokens == 3_000_000)
          #expect(abs(day.usd - (mix == .local ? 12.60 : 4.44)) < 0.000001)
        } else {
          #expect(day.tokens == 2_000_000)
          #expect(abs(day.usd - (mix == .local ? 10.40 : 11.48)) < 0.000001)
          #expect(chart.points.last?.breakdown?.claude?.usd == 10)
        }
      }
    }
  }

  @Test func providerGapsAndExplicitZerosRemainDistinct() throws {
    let days = [CodexActivity.Day(startDate: "2026-12-17", tokens: 3_000_000),
                CodexActivity.Day(startDate: "2026-12-15", tokens: 0),
                CodexActivity.Day(startDate: "2026-12-11", tokens: 125),
                CodexActivity.Day(startDate: "2026-11-31", tokens: 75),
                CodexActivity.Day(startDate: "2026-12-19", tokens: 999)]
    func page(_ offset: Int) -> DailyUsageSeries {
      DailyUsageSeries(now: now, calendar: calendar, length: 7, page: offset, history: nil,
                       days: days, openAI: .astra, anthropic: .sonnet, blended: 0.5)
    }
    let chart = page(0)
    #expect(chart.hasEarlier)
    #expect(chart.points[6].reading == nil)
    #expect(chart.points[5].reading?.usd == 1.5)
    #expect(chart.points[4].reading == nil)
    #expect(chart.points[3].reading?.tokens == 0)
    #expect(page(1).points.last?.reading?.tokens == 125)
    #expect(!page(1).hasEarlier)
  }

  @Test func calendarSlotsSurviveShortAndLongDays() throws {
    for (timestamp, hours) in [("2026-10-05T08:00:00Z", 23), ("2026-04-06T08:00:00Z", 25)] {
      let end = try #require(usageTimestamp(timestamp))
      let chart = DailyUsageSeries(now: end, calendar: calendar, length: 14, page: 0,
                                   history: nil, days: [], openAI: .sol, anthropic: .opus, blended: 1)
      #expect(chart.points.count == 14)
      #expect(chart.points[13].date.timeIntervalSince(chart.points[12].date) == Double(hours * 3600))
      #expect(Set(chart.points.map(\.date)).count == 14)
    }
  }
}
