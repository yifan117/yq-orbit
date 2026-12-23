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

private struct ImportUsageView: View {
  @Binding var items: [String: Int]
  @State private var importing: String?
  @State var message = "Choose a JSON, JSONL or simple CSV token export up to 16 MB."
  var body: some View {
    VStack {
      ForEach(["Codex", "Claude Code", "Cursor", "Copilot"], id: \.self) { name in
        HStack {
          Text(name).frame(width: 120, alignment: .leading)
          Text(items[name].map { $0.formatted() + " tokens" } ?? "—").monospacedDigit()
          Spacer()
          Button("Import…") {
            let panel = NSOpenPanel()
            OrbitFilePanels.shared.present(panel, message: "Import \(name) token usage") { panel in
              guard let url = panel.url else { return }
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
            }
          }.foregroundStyle(peach).disabled(importing != nil)
        }.padding(6)
      }
      Text(message).font(.caption).foregroundStyle(secondaryInk)
    }
  }
}

@MainActor final class UsageMonitor: ObservableObject {
  let claude = ClaudeMonitor()
  @Published private(set) var report: CodexReport?
  @Published private(set) var issue: CodexIssue?
  @Published private(set) var busy = false
  @Published private(set) var connected = false
  @Published private(set) var signingIn = false
  private var worker: Task<CodexReport, Error>?
  private(set) var nextCheck: Date?
  private var failures = 0
  private let read: @Sendable (Bool) throws -> CodexReport

  init(read: @escaping @Sendable (Bool) throws -> CodexReport = { try CodexUsageClient().read(signIn: $0) }) {
    self.read = read
  }

  func refreshIfDue(now: Date = Date()) {
    if let nextCheck, now >= nextCheck { refresh() }
  }

  func refresh(signIn: Bool = false) {
    guard !busy else { return }
    connected = true
    busy = true
    signingIn = signIn
    issue = nil
    nextCheck = nil
    let job = Task.detached(priority: .utility) { [read] in try read(signIn) }
    worker = job
    Task {
      let result = await job.result
      guard !job.isCancelled else { return }
      worker = nil
      busy = false
      signingIn = false
      switch result {
      case .success(let value):
        report = value
        failures = 0
        nextCheck = Date().addingTimeInterval(60)
      case .failure(let error):
        let reason = (error as? CodexIssue) ?? .failed
        issue = reason
        switch reason {
        case .failed, .timeout, .rejected:
          if signIn { issue = .signInFailed; report = nil; return }
          failures += 1
          nextCheck = Date().addingTimeInterval(failures == 1 ? 5 : 60)
        default:
          report = nil
          failures = 0
        }
      }
    }
  }

  func disconnect() {
    nextCheck = nil
    failures = 0
    worker?.cancel()
    worker = nil
    busy = false
    connected = false
    signingIn = false
    report = nil
    issue = nil
  }
}

struct UsageView: View {
  enum Section: String, CaseIterable { case overview = "Overview", account = "ChatGPT", claude = "Claude", local = "This Mac", files = "Import" }
  @ObservedObject var monitor: UsageMonitor
  @State private var section = Section.overview
  @StateObject private var valuation = UsageValuation()
  @State private var imports = [String: Int]()

  var body: some View {
    VStack(spacing: 10) {
      HStack(spacing: 6) {
        ForEach(Section.allCases, id: \.self) { tab in
          Button(tab.rawValue) { section = tab }.buttonStyle(Chip(selected: tab == section))
            .accessibilityAddTraits(tab == section ? .isSelected : [])
        }
      }
      ScrollView {
        switch section {
        case .overview:
          UsageOverview(monitor: monitor, claude: monitor.claude, value: valuation) { section = $0 }
        case .account: account
        case .claude: ClaudeUsageView(monitor: monitor.claude)
        case .local: LocalUsagePicker()
        case .files: ImportUsageView(items: $imports)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.font(.system(size: 13)).tint(peach)
  }

  private var account: some View {
    VStack(alignment: .leading, spacing: 9) {
      if !monitor.connected {
        Label("ChatGPT usage via Codex", systemImage: "chart.bar.fill").font(.headline)
        Text("See plan limits, reset times and token history. Orbit checks your existing Codex sign-in or offers browser sign-in if needed.")
        Text("Codex contacts OpenAI. Orbit keeps the report in memory and refreshes every minute while this tab is open.")
          .foregroundStyle(secondaryInk)
        Button("Connect ChatGPT via Codex") { monitor.refresh() }
          .buttonStyle(Chip(selected: true))
      } else {
        HStack {
          Text(monitor.report?.plan?.capitalized ?? "ChatGPT").fontWeight(.semibold)
          if monitor.busy {
            ProgressView().controlSize(.small)
            Text(monitor.signingIn ? "Finish sign-in in your browser…" : "Checking usage…")
          } else if let report = monitor.report {
            Text("Checked \(report.checked.formatted(date: .omitted, time: .standard))")
              .foregroundStyle(secondaryInk)
            Button { monitor.refresh() } label: { Image(systemName: "arrow.clockwise") }
              .accessibilityLabel("Refresh usage").foregroundStyle(peach)
          }
          Spacer()
          Button(monitor.busy ? "Cancel" : "Disconnect") { monitor.disconnect() }
            .foregroundStyle(peach).help("Stop checking and clear Orbit’s report. Codex stays signed in.")
        }.font(.system(size: 12))
        if let issue = monitor.issue {
          switch issue {
          case .signedOut, .signInFailed:
            Text(issue == .signedOut ? "Codex is signed out." : "Sign-in didn’t finish.")
            Text("This signs Codex in on this Mac. Disconnecting Orbit leaves Codex signed in.")
              .foregroundStyle(secondaryInk)
            Button("Sign in with ChatGPT") { monitor.refresh(signIn: true) }
              .buttonStyle(Chip(selected: true))
          case .otherProvider:
            Text("Codex is using a different provider or an API key. Switch to ChatGPT in Codex to see plan usage.")
          case .missingCLI:
            Text("Install the Codex CLI or ChatGPT desktop app to connect. You can still import a file.")
            Link("Get Codex", destination: URL(string: "https://developers.openai.com/codex/cli/")!)
              .foregroundStyle(peach)
          default:
            let reason = issue == .timeout ? "Codex timed out." : "Codex couldn’t refresh usage."
            let previous = monitor.report == nil ? "" : " Showing the last successful check."
            Text(reason + previous + " Retrying automatically while open.").foregroundStyle(secondaryInk)
          }
          Button("Check again") { monitor.refresh() }.foregroundStyle(peach)
        }
        if let report = monitor.report {
          AccountUsageView(report: report)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 2)
      .task {
        while !Task.isCancelled {
          monitor.refreshIfDue()
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
      }
  }
}

struct AccountUsageView: View {
  let report: CodexReport
  @State private var showHistory = false
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      if let limits = report.limits {
        if limits.ordinaryUsageAllowed == false {
          Text("Included usage is currently unavailable.").foregroundStyle(peach)
        }
        ForEach(Array(limits.buckets.enumerated()), id: \.offset) { _, bucket in
          VStack(alignment: .leading, spacing: 7) {
            if bucket.value.windows.isEmpty {
              Text("\(bucket.name) · No usage windows reported").foregroundStyle(secondaryInk)
            }
            ForEach(Array(bucket.value.windows.enumerated()), id: \.offset) { _, window in
              UsageWindowBar(name: bucket.name, window: window)
            }
          }
        }
        if let credits = limits.rateLimits.credits, credits.unlimited || credits.balance != nil {
          Text(credits.unlimited ? "Unlimited credits" : "Credit balance · \(credits.balance ?? "—")")
        }
      } else {
        Text("Plan limits unavailable").foregroundStyle(secondaryInk)
      }
      Divider()
      if let activity = report.activity {
        let summary = activity.summary
        let days = activity.days
        HStack {
          metric("Lifetime tokens", summary.lifetimeTokens)
          metric("Peak day", summary.peakDailyTokens)
          metric("Streak (days)", summary.currentStreakDays)
          metric("Best streak", summary.longestStreakDays)
        }
        if let latest = days.first {
          Button { showHistory.toggle() } label: {
            HStack {
              Text("Daily tokens").fontWeight(.medium)
              Spacer()
              Text("\(latest.startDate)  ·  \(latest.tokens.formatted())")
              Image(systemName: showHistory ? "chevron.up" : "chevron.down")
            }.foregroundStyle(peach).contentShape(Rectangle())
          }
          if !showHistory {
            let recent = days.prefix(14).reversed()
            let peak = max(1, recent.map(\.tokens).max() ?? 1)
            HStack(alignment: .bottom, spacing: 4) {
              ForEach(Array(recent.enumerated()), id: \.offset) { index, day in
                RoundedRectangle(cornerRadius: 3)
                  .fill(peach.opacity(index == recent.count - 1 ? 1 : 0.5))
                  .frame(height: max(1, 26 * CGFloat(day.tokens) / CGFloat(peak)))
                  .opacity(day.tokens == 0 ? 0 : 1)
                  .help("\(day.startDate) · \(day.tokens.formatted()) tokens")
                  .accessibilityLabel("\(day.startDate), \(day.tokens.formatted()) tokens")
              }
            }.frame(height: 26)
          }
          if showHistory {
            let maximum = max(1, days.map(\.tokens).max() ?? 1)
            ForEach(Array(days.enumerated()), id: \.offset) { _, day in
              HStack {
                Text(day.startDate)
                ProgressView(value: Double(day.tokens), total: Double(maximum))
                Text(day.tokens.formatted()).frame(minWidth: 100, alignment: .trailing)
              }.font(.caption)
            }
          }
        } else { Text("Daily history unavailable").foregroundStyle(secondaryInk) }
      } else {
        Text("Token history unavailable with this account or Codex version.").foregroundStyle(secondaryInk)
      }
      Text("Codex limits may be shared with ChatGPT. Daily totals can lag.")
        .font(.caption).foregroundStyle(secondaryInk)
    }.monospacedDigit()
  }

  private func metric(_ name: String, _ number: Int?) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(name).font(.caption).foregroundStyle(secondaryInk)
      Text(number?.formatted() ?? "—").fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.75)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct LocalUsagePicker: View {
  @State private var claude = false
  var body: some View {
    VStack(spacing: 12) {
      Picker("Local provider", selection: $claude) {
        Text("Codex").tag(false)
        Text("Claude Code").tag(true)
      }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
      if claude { ClaudeLocalView() } else { LocalUsageView() }
    }
  }
}

private struct LocalUsageView: View {
  @State private var watching = false
  @State private var sessions = [CodexSession]()
  @State private var status = "Checking sessions…"
  @State private var expanded: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if watching {
        HStack {
          Text(status).font(.caption).foregroundStyle(secondaryInk)
          Spacer()
          Button("Stop") { watching = false; sessions = []; expanded = nil }.foregroundStyle(peach)
        }
        ForEach(sessions) { session in
          VStack(alignment: .leading, spacing: 6) {
            Button {
              expanded = expanded == session.id ? nil : session.id
            } label: {
              HStack {
                Image(systemName: expanded == session.id ? "chevron.down" : "chevron.right")
                  .foregroundStyle(peach).frame(width: 12)
                Text(session.project ?? "Session").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text("#\(session.id.suffix(6))").font(.caption).foregroundStyle(secondaryInk)
                Text(session.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(secondaryInk)
                Spacer()
                Text("\(session.counts.totalTokens.formatted()) tokens").foregroundStyle(peach)
              }.contentShape(Rectangle())
            }
            if expanded == session.id {
              Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                  Text("Tokens").gridColumnAlignment(.leading)
                  Text("Session")
                  Text("Last response")
                }.foregroundStyle(secondaryInk)
                row("Input", session, \.inputTokens)
                row("↳ Cached", session, \.cachedInputTokens)
                row("Output", session, \.outputTokens)
                row("↳ Reasoning", session, \.reasoningOutputTokens)
                row("Total", session, { $0.totalTokens })
              }.font(.system(size: 12)).padding(.leading, 20)
            }
          }.padding(8).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        }
        Text("Session totals can include earlier days and other accounts. Cached and reasoning tokens are subsets. Only recent files with readable counters appear.")
          .font(.caption).foregroundStyle(secondaryInk)
      } else {
        Label("Recent Codex sessions", systemImage: "desktopcomputer").font(.headline)
        Text("Inspect input, cached, output and reasoning tokens for up to eight recent sessions, across accounts on this Mac.")
        Text("Orbit checks the ends of local Codex logs every 5 seconds while this tab is open. Logs may contain chats. Orbit keeps only folder names, session IDs and usage details in memory and sends nothing.")
          .foregroundStyle(secondaryInk)
        Button("Watch local sessions") { status = "Checking sessions…"; watching = true }
          .buttonStyle(Chip(selected: true))
      }
    }.frame(maxWidth: .infinity, alignment: .leading).monospacedDigit()
      .task(id: watching) {
        let reader = CodexSessionReader()
        while watching && !Task.isCancelled {
          do {
            let values = try await reader.recent()
            guard !Task.isCancelled else { return }
            sessions = values
            status = values.isEmpty ? "No recent counters found" : "Updated \(Date().formatted(date: .omitted, time: .standard)) · Every 5s"
          } catch {
            guard !Task.isCancelled else { return }
            sessions = []
            status = "Couldn’t read local Codex logs"
          }
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
      }
  }

  private func row(_ label: String, _ session: CodexSession, _ count: (CodexSession.Counts) -> Int?) -> some View {
    GridRow {
      Text(label)
      Text(count(session.counts)?.formatted() ?? "—")
      Text(session.last.flatMap(count)?.formatted() ?? "—")
    }
  }
}


struct UsageWindowBar: View {
  let name: String
  let window: CodexLimits.Window
  var compact = false
  @Environment(\.usageAccent) private var accent

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let reset = window.resetsAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
      let expired = reset.map { $0 <= context.date } ?? false
      let remaining = max(0, min(100, 100 - window.usedPercent))
      let label = name.isEmpty ? window.title : "\(name) · \(window.title)"
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(label).fontWeight(.medium)
          if compact { Spacer(minLength: 3) }
          Text(expired ? "Awaiting update" : "\(remaining.formatted(.number.precision(.fractionLength(0...2))))% left")
            .foregroundStyle(accent).fontWeight(.semibold)
          if !compact { Spacer(); resetLabel(reset, expired) }
        }
        GeometryReader { proxy in
          Capsule().fill(.white.opacity(0.12))
            .overlay(alignment: .leading) {
              Capsule().fill(accent).frame(width: expired ? 0 : proxy.size.width * remaining / 100)
            }
        }.frame(height: 5).accessibilityHidden(true)
        if compact { resetLabel(reset, expired) }
      }.monospacedDigit()
    }
  }

  private func resetLabel(_ reset: Date?, _ expired: Bool) -> some View {
    let date = reset?.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    return Text(expired ? "Reset time passed" : date.map { "Resets " + $0 } ?? "Reset time unavailable")
      .font(.caption).foregroundStyle(secondaryInk)
  }
}
