import SwiftUI

@MainActor final class UsageValuation: ObservableObject {
  private static let historyKey = "usage.includeLocalHistory"
  private let defaults: UserDefaults
  @Published var includeLocal: Bool {
    didSet {
      defaults.set(includeLocal, forKey: Self.historyKey)
      if !includeLocal {
        history = nil
        reader = TokenHistoryReader()
      }
    }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    includeLocal = defaults.bool(forKey: Self.historyKey)
  }

  private(set) var reader = TokenHistoryReader()
  @Published var history: TokenHistory?
  @Published var openAI: TokenRate = .astra
  @Published var anthropic: TokenRate = .sonnet
}

struct UsageOverview: View {
  @ObservedObject var monitor: UsageMonitor
  @ObservedObject var claude: ClaudeMonitor
  @ObservedObject var value: UsageValuation
  let details: (UsageView.Section) -> Void
  @State private var showRates = false
  @State private var selectedProvider = UsageProvider.combined
  @State private var useAccountDays = false
  @AppStorage("usage.codexMix") private var preferredMix = CodexMix.local
  @AppStorage("usage.displayCurrency") private var currency = "AUD"
  @AppStorage("usage.exchangeRates") private var savedRates = Data()
  @State private var refreshingRates = false
  @State private var rateStatus = ""

  private var exchange: UsageExchange {
    guard let saved = try? JSONDecoder().decode(UsageExchange.self, from: savedRates),
      saved.date >= UsageExchange.snapshot.date, saved.perAUD["USD", default: 0] > 0,
      saved.perAUD[currency, default: 0] > 0 else { return .snapshot }
    return saved
  }

  private func money(_ usd: Double) -> String {
    exchange.money(usd, currency: currency)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        provider("ChatGPT", plan: monitor.report?.plan, checked: monitor.report?.checked,
                 busy: monitor.busy, tint: Color(red: 0.43, green: 0.88, blue: 0.76), tab: .account) {
          if let report = monitor.report {
            if report.limits?.ordinaryUsageAllowed == false {
              Text("Included usage unavailable").foregroundStyle(peach)
            }
            let entries = report.limits?.buckets.flatMap { bucket in
              bucket.value.windows.map { (bucket.name, $0) }
            } ?? []
            windows(entries, primary: "Codex")
            if monitor.issue != nil { Text("Last check failed · retrying").foregroundStyle(peach) }
          } else if monitor.busy {
            Text(monitor.signingIn ? "Finish sign-in in your browser." : "Checking via Codex…")
          } else if monitor.issue == .signedOut || monitor.issue == .signInFailed {
            Button("Sign in with ChatGPT") { monitor.refresh(signIn: true) }.buttonStyle(Chip())
          } else if monitor.issue != nil {
            Button("Review connection →") { details(.account) }.foregroundStyle(peach)
          } else {
            Button("Connect via Codex") { monitor.refresh() }.buttonStyle(Chip())
          }
        }
        provider("Claude", plan: claude.report?.plan, checked: claude.report?.checked,
                 busy: claude.busy, tint: peach, tab: .claude) {
          if let report = claude.report {
            windows(report.windows, primary: "Claude")
          } else if claude.busy {
            if claude.signingIn {
              Text(ClaudeUsage.eligibility).fixedSize(horizontal: false, vertical: true)
              Text("Finish in your browser within 45 seconds.").font(.caption).foregroundStyle(secondaryInk)
            } else {
              Text("Checking Claude Code…")
            }
            Button("Cancel") { claude.disconnect() }.foregroundStyle(peach)
          } else if let issue = claude.issue, [.signedOut, .loginFailed, .timedOut, .planRequired].contains(issue) {
            ClaudePlanNotice(monitor: claude)
            if issue != .signedOut { Button("Check again") { claude.refresh() }.foregroundStyle(peach) }
          } else if claude.issue != nil {
            Button("Review connection →") { details(.claude) }.foregroundStyle(peach)
          } else {
            Button("Check Claude usage") { claude.refresh() }.buttonStyle(Chip())
          }
        }
      }
      if monitor.report == nil && claude.report == nil && !monitor.busy && !claude.busy {
        Text("Checks use the accounts signed in to Codex and Claude Code on this Mac.")
          .font(.caption).foregroundStyle(secondaryInk)
      }
      estimatePanel
    }.padding(.horizontal, 1)
      .task {
        while !Task.isCancelled {
          monitor.refreshIfDue()
          if let report = claude.report, Date().timeIntervalSince(report.checked) >= 60 { claude.refresh() }
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
      }
      .task(id: value.includeLocal) {
        guard value.includeLocal else { value.history = nil; return }
        let reader = value.reader
        while !Task.isCancelled {
          do {
            let history = try await reader.scan()
            try Task.checkCancellation()
            guard value.includeLocal, reader === value.reader else { return }
            value.history = history
            try await Task.sleep(for: .seconds(15))
          } catch { return }
        }
      }
  }

  private func provider<Content: View>(_ name: String, plan: String?, checked: Date?,
      busy: Bool, tint: Color, tab: UsageView.Section, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 5) {
        Button { details(tab) } label: {
          HStack(spacing: 5) {
            Text(name).font(.system(size: 14, weight: .semibold))
            if let plan { Text(plan.capitalized).font(.caption).foregroundStyle(secondaryInk).lineLimit(1) }
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(secondaryInk)
          }
        }.accessibilityLabel("\(name) details")
        Spacer(minLength: 0)
        if busy {
          ProgressView().controlSize(.mini)
        } else if let checked {
          Button {
            if tab == .account { monitor.refresh() } else { claude.refresh() }
          } label: {
            HStack(spacing: 4) {
              Text(checked.formatted(date: .omitted, time: .shortened))
              Image(systemName: "arrow.clockwise")
            }.font(.caption).foregroundStyle(secondaryInk)
          }.accessibilityLabel("Refresh \(name)").help("Last checked \(checked.formatted())")
        }
      }
      content()
    }.font(.system(size: 12)).environment(\.usageAccent, tint)
      .frame(maxWidth: .infinity, alignment: .topLeading).padding(10)
      .background(tint.opacity(0.085), in: RoundedRectangle(cornerRadius: 12))
  }

  @ViewBuilder private func windows(_ entries: [(String, CodexLimits.Window)], primary: String) -> some View {
    if entries.isEmpty {
      Text("No limits reported").foregroundStyle(secondaryInk)
    }
    ForEach(Array(entries.enumerated()), id: \.offset) { _, item in
      UsageWindowBar(name: item.0 == primary ? "" : item.0, window: item.1, compact: true)
    }
  }

  private var estimatePanel: some View {
    let history = value.history ?? TokenHistory()
    let estimate = history.estimate(lifetime: monitor.report?.activity?.summary.lifetimeTokens,
                                    openAI: value.openAI, anthropic: value.anthropic, mix: preferredMix)
    let days = monitor.report?.activity?.days ?? []
    let local = value.history.map { !$0.codexDays.isEmpty || !$0.claudeDays.isEmpty } ?? false
    let fromMac = local && (!useAccountDays || days.isEmpty)
    let provider: UsageProvider = fromMac ? selectedProvider : .chatGPT
    let calendar = UsagePeriod.calendar()
    let now = Date()
    return VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 10) {
        Text("Usage & estimated value").font(.system(size: 13, weight: .semibold))
        Spacer()
        Picker("Display currency", selection: $currency) {
          ForEach(UsageExchange.codes, id: \.self) { code in Text(code).tag(code) }
        }.labelsHidden().frame(width: 82).accessibilityLabel("Display currency")
        Button("Rates & assumptions") { showRates = true }
          .foregroundStyle(peach).popover(isPresented: $showRates) {
            rates(history, estimate).frame(width: 394).padding(16).preferredColorScheme(.dark)
          }
      }
      codexPricing(history)
      if fromMac {
        Picker("Usage provider", selection: $selectedProvider) {
          ForEach(UsageProvider.allCases, id: \.self) { source in
            Text(source.rawValue).tag(source)
          }
        }.labelsHidden().pickerStyle(.segmented)
          .help("Filter the period totals and daily chart on this Mac")
      }
      HStack(spacing: 8) {
        ForEach(UsagePeriod.allCases, id: \.self) { period in
          let reading = period.reading(at: now, calendar: calendar, history: fromMac ? history : nil,
                                       days: days, openAI: value.openAI, anthropic: value.anthropic,
                                       blended: estimate.usdPerMillion, provider: provider, mix: estimate.mix)
          VStack(alignment: .leading, spacing: 5) {
            Text(period.rawValue).fontWeight(.medium)
            Text(reading.map { money($0.usd) } ?? "—")
              .font(.system(size: 18, weight: .semibold)).foregroundStyle(peach)
              .lineLimit(1).minimumScaleFactor(0.68)
            Text(reading.map { $0.tokens.formatted(.number.precision(.fractionLength(0))) + " tokens" }
              ?? (fromMac || days.isEmpty ? "No records" : "Not reported"))
              .foregroundStyle(secondaryInk).lineLimit(1).minimumScaleFactor(0.75)
          }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(9).background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
        }
      }
      HStack {
        if fromMac {
          Text("This Mac · Local time · Week starts Monday")
        } else if let latest = days.first {
          Text("Codex report through \(latest.startDate) · Monday start")
        } else {
          Text("Connect Codex or use local history for period estimates.")
        }
        Spacer(minLength: 0)
        if local && !days.isEmpty {
          Button(fromMac ? "Show Codex report" : "Show this Mac") { useAccountDays.toggle() }
            .foregroundStyle(peach)
        }
      }.foregroundStyle(secondaryInk).font(.caption)
      if fromMac || !days.isEmpty {
        Divider()
        DailyUsageChart(now: now, calendar: calendar, history: fromMac ? history : nil, days: days,
                        openAI: value.openAI, anthropic: value.anthropic, blended: estimate.usdPerMillion,
                        exchange: exchange, currency: currency, mix: estimate.mix, provider: provider)
          .id(fromMac)
      }
      if let sum = estimate.sum {
        Divider()
        HStack {
          Text("All available usage").fontWeight(.medium)
          Spacer()
          Text("≈ " + money(sum)).font(.system(size: 15, weight: .semibold)).foregroundStyle(peach)
        }
        if let count = estimate.codexCount, let cost = estimate.codex {
          amount(estimate.account ? "Codex lifetime" : "Codex on this Mac", count, cost)
        }
        if let cost = estimate.claude {
          amount("Claude Code on this Mac", history.claude.total, cost)
        } else if value.history != nil {
          Text("Claude excluded · No local token records found.").foregroundStyle(secondaryInk)
        }
        if history.incomplete { Text("Some records were skipped. Local figures are partial.").foregroundStyle(peach) }
        let basis = estimate.mix == .assumed ? "assumed mix" : "local mix"
        Text("\(currency) API estimate only. " + (estimate.codex != nil
          ? "\(value.openAI.rawValue) ≈ \(exchange.money(estimate.usdPerMillion, currency: currency, precision: 3))/1M (\(basis)). " : "")
          + "Actual charges vary.")
          .font(.caption).foregroundStyle(secondaryInk)
      }
    }.font(.system(size: 12)).monospacedDigit().padding(10)
      .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
  }

  private func codexPricing(_ history: TokenHistory) -> some View {
    let sample = history.codex
    func price(_ mix: CodexMix) -> String {
      exchange.money(mix.usdPerMillion(value.openAI, sample: sample), currency: currency, precision: 3)
    }
    return VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 10) {
        Text("Codex per 1M tokens").fontWeight(.medium)
        if sample.total > 0 {
          Picker("Codex token mix", selection: $preferredMix) {
            Text("Assumed · " + price(.assumed)).tag(CodexMix.assumed)
            Text("Local mix · " + price(.local)).tag(CodexMix.local)
          }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
        } else {
          Text("Assumed · " + price(.assumed)).foregroundStyle(peach)
        }
      }
      if sample.total > 0 {
        let cached = (sample.cached / sample.total).formatted(.percent.precision(.fractionLength(1)))
        Text("Cached input costs less than fresh input or output. Orbit assumes 90% cached. This Mac recorded \(cached). Switching changes only the Codex estimate.")
          .foregroundStyle(secondaryInk).font(.caption).fixedSize(horizontal: false, vertical: true)
      } else if !value.includeLocal {
        Button("Use local history for live periods & Claude Code →") {
          useAccountDays = false
          value.includeLocal = true
        }.foregroundStyle(peach)
        Text("Orbit remembers this choice and reads Codex and Claude Code logs across accounts on this Mac. Data stays local. Turn off in Rates & assumptions.")
          .foregroundStyle(secondaryInk).font(.caption).fixedSize(horizontal: false, vertical: true)
      } else if value.history == nil {
        HStack { ProgressView().controlSize(.mini); Text("Reading local history…") }
      } else {
        Text("No local Codex counts yet. Using the assumed mix.").foregroundStyle(secondaryInk).font(.caption)
      }
    }
  }

  private func amount(_ label: String, _ count: Double, _ cost: Double) -> some View {
    HStack {
      Text(label)
      Spacer()
      Text(count.formatted(.number.precision(.fractionLength(0))) + " tokens").foregroundStyle(secondaryInk)
      Text(money(cost)).frame(minWidth: 84, alignment: .trailing)
    }
  }

  private func usd(_ value: Double, digits: Int = 2) -> String {
    value.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")).precision(.fractionLength(digits)))
  }

  private func rates(_ history: TokenHistory, _ estimate: TokenHistory.Estimate) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text("API comparison · USD per 1M tokens").font(.headline)
        Spacer()
        Button("Done") { showRates = false }.foregroundStyle(peach)
      }
      Text("Reference models at standard rates on 18 Dec 2026. This estimates equivalent API value only. Subscriptions, actual models, long contexts, tools and discounts can differ.")
      if currency != "USD" {
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text("US$1 ≈ \(exchange.multiplier(currency).formatted(.number.precision(.fractionLength(4)))) \(currency)")
            Spacer()
            Button(refreshingRates ? "Updating…" : "Refresh rates") {
              refreshingRates = true
              Task {
                defer { refreshingRates = false }
                do {
                  let latest = try await UsageExchange.refresh()
                  guard latest.date >= exchange.date else { throw URLError(.badServerResponse) }
                  savedRates = try JSONEncoder().encode(latest)
                  rateStatus = "Updated"
                } catch { rateStatus = "Refresh failed · using saved rates" }
              }
            }.disabled(refreshingRates).foregroundStyle(peach)
          }
          Link("Reserve Bank of Australia · \(exchange.date) ↗", destination: UsageExchange.endpoint)
            .foregroundStyle(peach)
          if !rateStatus.isEmpty { Text(rateStatus).foregroundStyle(secondaryInk) }
          Text("One exchange rate applies to all periods.").foregroundStyle(secondaryInk)
        }
      }
      Text("This Mac uses timestamped local counts. The Codex report uses the daily totals supplied by the account and can lag. Periods overlap.")
      ratePicker("Codex", $value.openAI, [.astra, .sol], "https://developers.openai.com/api/docs/pricing/")
      if estimate.mix == .local {
        let mix = history.codex
        Text("Mix from \(history.sessions) local sessions · \(share(mix.input, mix)) fresh, \(share(mix.cached, mix)) cached, \(share(mix.output, mix)) output.")
      } else {
        Text("Assumed mix · 9% fresh input, 90% cached and 1% output for all Codex estimates.")
      }
      Text(estimate.mix == .local
        ? "Account totals use the overall local mix. Local dates use their recorded counts. Output includes reasoning."
        : "The mix changes the estimated value only. Recorded token counts and plan limits stay the same.")
      Divider()
      ratePicker("Claude", $value.anthropic, [.sonnet, .opus], "https://platform.claude.com/docs/en/about-claude/pricing")
      Text("Claude uses recorded counts from \(history.messages) local messages, including 5-minute cache writes. Chat history on the web and manual imports are excluded.")
      if value.includeLocal {
        Button("Clear local estimates and stop reading logs") {
          value.includeLocal = false
          showRates = false
        }.foregroundStyle(peach)
      }
    }.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
  }

  private func ratePicker(_ title: String, _ rate: Binding<TokenRate>, _ options: [TokenRate], _ link: String) -> some View {
    let p = rate.wrappedValue.prices
    return VStack(alignment: .leading, spacing: 4) {
      HStack {
        Picker(title, selection: rate) {
          ForEach(options, id: \.self) { item in Text(item.rawValue).tag(item) }
        }.frame(maxWidth: 238)
        Spacer()
        Link("Price list ↗", destination: URL(string: link)!).foregroundStyle(peach)
      }
      Text("Input \(usd(p.input)) · Cached \(usd(p.cached)) · Output \(usd(p.output))" +
        (title == "Claude" ? " · Write \(usd(p.write))" : "")).foregroundStyle(secondaryInk)
    }
  }

  private func share(_ count: Double, _ mix: TokenMix) -> String {
    (count / mix.total).formatted(.percent.precision(.fractionLength(2)))
  }
}

private struct UsageAccent: EnvironmentKey { static let defaultValue = brandPeach }
extension EnvironmentValues {
  var usageAccent: Color {
    get { self[UsageAccent.self] }
    set { self[UsageAccent.self] = newValue }
  }
}
