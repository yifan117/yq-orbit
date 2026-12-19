import SwiftUI

// Calendar slots keep gaps visible, including days the account hasn't reported yet.
struct DailyUsageSeries {
  struct Day: Identifiable {
    let date: Date
    let breakdown: UsageBreakdown?
    let provider: UsageProvider
    var reading: UsagePeriod.Reading? { breakdown?[provider] }
    var id: Date { date }
  }

  let points: [Day]
  let hasEarlier: Bool

  init(now: Date, calendar: Calendar, length: Int, page: Int, history: TokenHistory?,
       days: [CodexActivity.Day], openAI: TokenRate, anthropic: TokenRate, blended: Double,
       provider: UsageProvider = .combined, mix: CodexMix = .local) {
    let today = calendar.startOfDay(for: now)
    let count = max(1, min(length, 90))
    let offset = count * min(10_000, max(0, page))
    let first = calendar.date(byAdding: .day, value: 1 - count - offset, to: today) ?? today

    var readings = [Date: UsageBreakdown]()
    if let history {
      for date in Set(history.codexDays.keys).union(history.claudeDays.keys) {
        readings[date] = .init(codex: history.codexDays[date], claude: history.claudeDays[date],
                               openAI: openAI, anthropic: anthropic, mix: mix)
      }
    } else {
      // The provider supplies dates, not UTC instants. Preserve the date label.
      for day in days where day.tokens >= 0 {
        let parts = day.startDate.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
          let year = Int(parts[0]), let month = Int(parts[1]), let number = Int(parts[2]) else { continue }
        let components = DateComponents(year: year, month: month, day: number)
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { continue }
        readings[calendar.startOfDay(for: date)] = .init(accountTokens: Double(day.tokens), blended: blended)
      }
    }
    hasEarlier = readings.contains { $0.key < first && $0.value[provider] != nil }
    points = (0..<count).compactMap { index in
      guard let date = calendar.date(byAdding: .day, value: index, to: first) else { return nil }
      return Day(date: date, breakdown: readings[date], provider: provider)
    }
  }
}

struct DailyUsageChart: View {
  let now: Date
  let calendar: Calendar
  let history: TokenHistory?
  let days: [CodexActivity.Day]
  let openAI: TokenRate
  let anthropic: TokenRate
  let blended: Double
  let exchange: UsageExchange
  let currency: String
  let mix: CodexMix
  let provider: UsageProvider

  @State private var length = 14
  @State private var page = 0
  @State private var hover: Date?
  @State private var pinned: Date?
  private let mint = Color(red: 0.43, green: 0.88, blue: 0.76)
  private let lavender = Color(red: 0.75, green: 0.67, blue: 1)
  private var tokenColor: Color { provider == .claude ? lavender : mint }
  private let plotHeight: CGFloat = 55
  private let gap: CGFloat = 16

  var body: some View {
    let series = DailyUsageSeries(now: now, calendar: calendar, length: length, page: page,
      history: history, days: days, openAI: openAI, anthropic: anthropic, blended: blended, provider: provider, mix: mix)
    let points = series.points
    let latest = points.last { $0.reading != nil }
    let active = points.first { $0.date == (pinned ?? hover) } ?? latest ?? points.last
    let peakTokens = points.compactMap { $0.reading?.tokens }.max() ?? 0
    let peakUSD = points.compactMap { $0.reading?.usd }.max() ?? 0
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text("Daily usage · \(provider.rawValue)").font(.system(size: 13, weight: .semibold))
          .lineLimit(1).minimumScaleFactor(0.75)
        Spacer(minLength: 0)
        Button { move(to: page + 1) } label: {
          Image(systemName: "chevron.left").frame(width: 18, height: 20)
        }.disabled(!series.hasEarlier).accessibilityLabel("Earlier days")
        Picker("Chart range", selection: $length) {
          ForEach([7, 14, 30, 90], id: \.self) { count in Text("\(count)D").tag(count) }
        }.labelsHidden().pickerStyle(.segmented).frame(width: 178)
          .onChange(of: length) { _, _ in move(to: 0) }
        Button { move(to: page - 1) } label: {
          Image(systemName: "chevron.right").frame(width: 18, height: 20)
        }.disabled(page == 0).accessibilityLabel("Later days")
      }
      if latest == nil {
        VStack(spacing: 6) {
          Text(emptyMessage).foregroundStyle(secondaryInk)
          if let pinned {
            HStack {
              Text(dateText(pinned))
              Button("Unpin") { self.pinned = nil }.foregroundStyle(peach)
            }
          } else if let first = points.first, let last = points.last {
            Text(dateText(first.date) + " – " + dateText(last.date)).font(.caption).foregroundStyle(secondaryInk)
          }
        }.frame(maxWidth: .infinity, minHeight: 126)
          .background(.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
      } else if let active {
        HStack(spacing: 8) {
          Text(dateText(active.date)).fontWeight(.medium)
          if let reading = active.reading {
            Text(tokens(reading) + " tokens").foregroundStyle(tokenColor)
            Text("≈ " + money(reading.usd)).foregroundStyle(peach)
          } else {
            Text("No record").foregroundStyle(secondaryInk)
          }
          Spacer(minLength: 0)
          if pinned != nil {
            Button("Unpin") { pinned = nil }.foregroundStyle(secondaryInk)
          }
        }.lineLimit(1).minimumScaleFactor(0.75)
        HStack(alignment: .top, spacing: 9) {
          VStack(spacing: gap) {
            axis("Tokens", maximum: peakTokens, color: tokenColor)
            axis("Est. " + currency, maximum: peakUSD * exchange.multiplier(currency), color: peach)
          }.frame(width: 68)
          VStack(spacing: 5) {
            plot(points, active: active.date, tokenPeak: peakTokens, usdPeak: peakUSD)
            HStack(spacing: 0) {
              ForEach(points.indices, id: \.self) { index in
                let show = [0, (length - 1) / 2, length - 1].contains(index)
                Color.clear.frame(maxWidth: .infinity, minHeight: 13, maxHeight: 13)
                  .overlay(alignment: index == 0 ? .leading : index == length - 1 ? .trailing : .center) {
                    if show {
                      Text(dateText(points[index].date, short: true))
                        .font(.caption2).fixedSize().foregroundStyle(secondaryInk)
                    }
                  }
              }
            }
          }
        }
        if provider == .combined {
          HStack(spacing: 12) {
            detail("ChatGPT", color: mint, reading: active.breakdown?.chatGPT)
            detail("Claude", color: lavender, reading: active.breakdown?.claude)
          }
        }
      }
    }.monospacedDigit().padding(.vertical, 2)
  }

  private var emptyMessage: String {
    if provider == .claude, history?.claudeDays.isEmpty == true {
      return "No Claude Code token records found on this Mac."
    }
    if provider == .chatGPT, history?.codexDays.isEmpty == true {
      return "No Codex token records found on this Mac."
    }
    return "No records for these dates."
  }

  private func detail(_ name: String, color: Color, reading: UsagePeriod.Reading?) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 5) {
        Circle().fill(color).frame(width: 7, height: 7)
        Text(name).fontWeight(.medium)
        Spacer(minLength: 0)
        if let reading { Text("≈ " + money(reading.usd)).foregroundStyle(peach) }
      }
      Text(reading.map { tokens($0) + " tokens" } ?? "No record for this day")
        .foregroundStyle(secondaryInk).font(.caption)
    }.lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, alignment: .leading)
      .padding(8).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
  }

  private func move(to newPage: Int) {
    page = max(0, newPage)
    pinned = nil
    hover = nil
  }

  private func dateText(_ date: Date, short: Bool = false) -> String {
    var style = Date.FormatStyle.dateTime.day().month(.abbreviated)
    if !short { style = style.weekday(.abbreviated).year() }
    style.timeZone = calendar.timeZone
    return date.formatted(style)
  }

  private func tokens(_ reading: UsagePeriod.Reading) -> String {
    reading.tokens.formatted(.number.precision(.fractionLength(0)))
  }

  private func money(_ usd: Double) -> String {
    exchange.money(usd, currency: currency)
  }

  private func axis(_ title: String, maximum: Double, color: Color) -> some View {
    VStack(alignment: .trailing, spacing: 0) {
      Text(maximum.formatted(.number.notation(.compactName).precision(.significantDigits(1...3))))
      Spacer()
      Text(title).foregroundStyle(color).fontWeight(.medium)
      Spacer()
      Text("0")
    }.frame(maxWidth: .infinity, alignment: .trailing).frame(height: plotHeight)
      .font(.caption).foregroundStyle(secondaryInk).lineLimit(1).minimumScaleFactor(0.7)
  }

  private func plot(_ points: [DailyUsageSeries.Day], active: Date, tokenPeak: Double, usdPeak: Double) -> some View {
    ZStack {
      Canvas { ctx, size in
        let step = size.width / CGFloat(points.count)
        for bottom in [plotHeight, size.height] {
          for fraction in [0.0, 0.5, 1.0] {
            let y = bottom - plotHeight * fraction
            var grid = Path()
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
            ctx.stroke(grid, with: .color(.white.opacity(fraction == 0 ? 0.19 : 0.095)), lineWidth: 0.75)
          }
        }
        var previous: CGPoint?
        for (i, day) in points.enumerated() {
          let selected = day.date == active
          let x = (CGFloat(i) + 0.5) * step
          if selected {
            let highlight = CGRect(x: x - step / 2, y: 0, width: step, height: size.height)
            ctx.fill(Path(roundedRect: highlight, cornerRadius: 3), with: .color(.white.opacity(0.085)))
          }
          guard let reading = day.reading else {
            previous = nil
            continue
          }
          let height = tokenPeak > 0 ? plotHeight * reading.tokens / tokenPeak : 0
          let barWidth = min(36, step * 0.68)
          let rect = CGRect(x: x - barWidth / 2, y: plotHeight - max(1, height),
                            width: barWidth, height: max(1, height))
          let bar = Path(roundedRect: rect, cornerRadius: min(3, barWidth / 3))
          let opacity = selected ? 1.0 : 0.64
          if provider == .combined, let claude = day.breakdown?.claude, reading.tokens > 0 {
            var stack = ctx
            stack.clip(to: bar)
            let split = rect.minY + rect.height * claude.tokens / reading.tokens
            stack.fill(Path(CGRect(x: rect.minX, y: rect.minY, width: barWidth, height: split - rect.minY)),
                       with: .color(lavender.opacity(opacity)))
            stack.fill(Path(CGRect(x: rect.minX, y: split, width: barWidth, height: rect.maxY - split)),
                       with: .color(mint.opacity(opacity)))
          } else {
            ctx.fill(bar, with: .color(tokenColor.opacity(opacity)))
          }
          let point = CGPoint(x: x, y: size.height - (usdPeak > 0 ? plotHeight * reading.usd / usdPeak : 0))
          if let previous {
            var path = Path()
            path.move(to: previous)
            path.addLine(to: point)
            ctx.stroke(path, with: .color(peach), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
          }
          let radius: CGFloat = selected ? 4 : step > 10 ? 2.4 : 1.4
          ctx.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                         width: 2 * radius, height: 2 * radius)), with: .color(peach))
          previous = point
        }
      }.accessibilityHidden(true)
      HStack(spacing: 0) {
        ForEach(points) { day in
          Button { pinned = pinned == day.date ? nil : day.date } label: {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .onHover { inside in
              if inside { hover = day.date } else if hover == day.date { hover = nil }
            }
            .accessibilityLabel(dateText(day.date))
            .accessibilityValue(day.reading.map { tokens($0) + " tokens, estimated " + money($0.usd) } ?? "No record")
            .accessibilityAddTraits(pinned == day.date ? .isSelected : [])
        }
      }
    }.frame(height: 2 * plotHeight + gap)
  }
}
