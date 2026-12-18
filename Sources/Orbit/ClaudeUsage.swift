import SwiftUI

enum ClaudeUsage {
  enum Issue: Error { case missing, signedOut, unavailable, unsupported, loginFailed, planRequired, timedOut }
  static let eligibility = "Claude usage requires Pro or a higher eligible plan."
  static func freePlan(_ plan: String?) -> Bool {
    guard let value = plan?.lowercased() else { return false }
    return ["free", "claude_free", "claude.ai free", "individual_free"].contains(value)
  }

  struct Report {
    let plan: String?
    let windows: [(String, CodexLimits.Window)]
    let checked = Date()
  }

  static var executable: URL? {
    let home = FileManager.default.homeDirectoryForCurrentUser
    var candidates = [home.appendingPathComponent(".local/bin/claude"),
                      home.appendingPathComponent(".claude/local/claude"),
                      URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
                      URL(fileURLWithPath: "/usr/local/bin/claude")]
    if Bundle.main.bundleIdentifier == "com.yifan117.OrbitAIUsageTest" {
      candidates.append(home.appendingPathComponent(
        "Library/Application Support/Orbit AI Usage Test/claude-code/node_modules/@anthropic-ai/claude-code-darwin-arm64/claude"))
    }
    return candidates.first {
      FileManager.default.isExecutableFile(atPath: $0.path) &&
        (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }
  }

  static var environment: [String: String] {
    var env = ProcessInfo.processInfo.environment.filter {
      !$0.key.hasPrefix("ANTHROPIC_") && !$0.key.hasPrefix("CLAUDE_") && $0.key != "CLAUDECODE"
    }
    env["DISABLE_AUTOUPDATER"] = "1"
    env["DISABLE_TELEMETRY"] = "1"
    env["DISABLE_ERROR_REPORTING"] = "1"
    return env
  }

  // The unmodified CLI owns the browser flow, callback and credential storage.
  // No authorisation link, code or token passes through Orbit.
  static func login(_ executable: URL, timeout: Duration = .seconds(45)) async throws {
    let process = Process()
    process.executableURL = executable
    process.currentDirectoryURL = URL(fileURLWithPath: "/")
    process.environment = environment
    process.arguments = ["auth", "login", "--claudeai"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try Task.checkCancellation()
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    let deadline = ContinuousClock.now + timeout
    while process.isRunning && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(300))
    }
    guard !process.isRunning else { throw Issue.timedOut }
    guard process.terminationStatus == 0 else { throw Issue.loginFailed }
  }

  // Claude Code control messages only. No prompt, tools or model request.
  static func read(_ executable: URL) throws -> Report {
    let channel = UsagePipe()
    try channel.start(executable, arguments: [
      "--print", "--input-format", "stream-json", "--output-format", "stream-json",
      "--verbose", "--no-session-persistence", "--tools", "", "--strict-mcp-config",
      "--mcp-config", #"{"mcpServers":{}}"#, "--setting-sources", "",
      "--settings", #"{"disableAllHooks":true}"#,
    ], environment: environment)
    defer { channel.close() }
    let deadline = DispatchTime.now() + 15
    func ask(_ id: String, _ request: [String: Any]) throws -> [String: Any] {
      try channel.write(["type": "control_request", "request_id": id, "request": request])
      var reply: [String: Any] = [:]
      _ = try channel.receive(until: deadline) { data in
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          message["type"] as? String == "control_response",
          let response = message["response"] as? [String: Any],
          response["request_id"] as? String == id else { return false }
        reply = response
        return true
      }
      if let error = (reply["error"] as? String)?.lowercased() {
        if ["requires a pro", "free plan", "subscription required", "requires a paid"].contains(where: error.contains) {
          throw Issue.planRequired
        }
        if error.contains("login") || error.contains("sign in") { throw Issue.signedOut }
      }
      guard reply["subtype"] as? String == "success",
        let result = reply["response"] as? [String: Any] else { throw Issue.unsupported }
      return result
    }
    let initial = try ask("init", ["subtype": "initialize"])
    let identity = initial["account"] as? [String: Any]
    if freePlan((identity?["subscriptionType"] ?? identity?["subscription_type"]) as? String) {
      throw Issue.planRequired
    }
    let usage = try ask("usage", ["subtype": "get_usage", "skip_behaviors": true])
    return try parse(usage)
  }

  static func parse(_ usage: [String: Any], now: Date = Date()) throws -> Report {
    let plan = usage["subscription_type"] as? String
    if freePlan(plan) { throw Issue.planRequired }
    guard usage["rate_limits_available"] as? Bool == true,
      let limits = usage["rate_limits"] as? [String: Any] else {
      throw plan == nil ? Issue.signedOut : Issue.unavailable
    }
    var windows: [(String, CodexLimits.Window)] = []
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    for (key, label, minutes) in [("five_hour", "Claude", 300), ("seven_day", "Claude", 10080),
                                 ("seven_day_opus", "Opus", 10080), ("seven_day_sonnet", "Sonnet", 10080)] {
      guard let window = limits[key] as? [String: Any], let percent = window["utilization"] as? NSNumber,
        CFGetTypeID(percent) != CFBooleanGetTypeID(), (0...100).contains(percent.doubleValue)
      else { continue }
      var reset: Int?
      if let raw = window["resets_at"], !(raw is NSNull) {
        guard let value = raw as? String,
          let date = fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value),
          date > now else { continue }
        reset = Int(date.timeIntervalSince1970)
      }
      windows.append((label, .init(usedPercent: percent.doubleValue, windowDurationMins: minutes, resetsAt: reset)))
    }
    guard !windows.isEmpty else { throw Issue.unavailable }
    return Report(plan: plan, windows: windows)
  }
}

@MainActor final class ClaudeMonitor: ObservableObject {
  @Published var report: ClaudeUsage.Report?
  @Published var issue: ClaudeUsage.Issue?
  @Published var busy = false
  @Published var signingIn = false
  private var worker: Task<Void, Never>?

  func refresh(signIn: Bool = false) {
    guard !busy else { return }
    guard let executable = ClaudeUsage.executable else { issue = .missing; return }
    busy = true
    signingIn = signIn
    issue = nil
    worker = Task {
      defer {
        if !Task.isCancelled { busy = false; signingIn = false; worker = nil }
      }
      do {
        if signIn { try await ClaudeUsage.login(executable); signingIn = false }
        try Task.checkCancellation()
        let check = Task.detached(priority: .utility) { try ClaudeUsage.read(executable) }
        let result = try await withTaskCancellationHandler {
          try await check.value
        } onCancel: { check.cancel() }
        try Task.checkCancellation()
        report = result
      } catch {
        guard !Task.isCancelled else { return }
        issue = (error as? CodexIssue) == .timeout ? .timedOut : (error as? ClaudeUsage.Issue ?? .unavailable)
        report = nil
      }
    }
  }

  func disconnect() {
    worker?.cancel()
    worker = nil
    report = nil
    issue = nil
    busy = false
    signingIn = false
  }
}

struct ClaudeUsageView: View {
  @ObservedObject var monitor: ClaudeMonitor
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(monitor.report?.plan?.capitalized ?? "Claude Code", systemImage: "chart.bar.fill").font(.headline)
        Spacer()
        if monitor.busy || monitor.report != nil {
          Button(monitor.busy ? "Cancel" : "Disconnect") { monitor.disconnect() }.foregroundStyle(peach)
        }
      }
      if monitor.busy {
        HStack {
          ProgressView().controlSize(.small)
          Text(monitor.signingIn ? "Finish sign-in in your browser within 45 seconds." : "Checking Claude usage…")
        }
        if monitor.signingIn { Text(ClaudeUsage.eligibility).foregroundStyle(secondaryInk) }
      }
      if let report = monitor.report {
        ForEach(Array(report.windows.enumerated()), id: \.offset) { _, item in
          UsageWindowBar(name: item.0, window: item.1)
        }
        HStack {
          Text("Checked \(report.checked.formatted(date: .omitted, time: .standard)) · Updates every minute")
          Spacer()
          Button("Refresh") { monitor.refresh() }.foregroundStyle(peach).disabled(monitor.busy)
        }.font(.caption).foregroundStyle(secondaryInk)
      } else if !monitor.busy {
        if monitor.issue == .missing || ClaudeUsage.executable == nil {
          Text("Install Claude Code to see plan usage here.")
          Link("Get Claude Code", destination: URL(string: "https://code.claude.com/docs/en/setup")!)
            .foregroundStyle(peach)
        } else {
          switch monitor.issue {
          case .signedOut, .loginFailed, .timedOut, .planRequired:
            ClaudePlanNotice(monitor: monitor)
          case .unsupported: Text("This Claude Code version couldn’t answer the usage check. Try updating it.")
          case .unavailable: Text("Claude Code didn’t return current limits. Check your connection and subscription.")
          default: Text("Check your five-hour and weekly limits, reset times and any model limits reported by Claude Code.")
          }
          Button(monitor.issue == nil ? "Check Claude usage" : "Check again") { monitor.refresh() }
            .buttonStyle(Chip(selected: monitor.issue == nil))
          Text("Claude Code handles sign-in and contacts Anthropic. Orbit sends no prompts. Disconnecting leaves Claude Code signed in.")
            .foregroundStyle(secondaryInk).font(.caption)
        }
      }
      Link("Open usage on claude.ai ↗", destination: URL(string: "https://claude.ai/settings/usage")!)
        .foregroundStyle(peach)
      Divider()
      Text("For token counts, choose This Mac → Claude Code.").font(.caption).foregroundStyle(secondaryInk)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 2)
      .task {
        while !Task.isCancelled {
          if let report = monitor.report, Date().timeIntervalSince(report.checked) >= 60 { monitor.refresh() }
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
      }
  }
}

struct ClaudePlanNotice: View {
  @ObservedObject var monitor: ClaudeMonitor
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(ClaudeUsage.eligibility).fixedSize(horizontal: false, vertical: true)
      if monitor.issue == .timedOut {
        Text("Timed out. Check again after signing in.").font(.caption).foregroundStyle(secondaryInk)
      } else if monitor.issue == .loginFailed {
        Text("Sign-in didn’t finish.").font(.caption).foregroundStyle(secondaryInk)
      }
      if monitor.issue != .planRequired {
        Button("Sign in with Claude Code") { monitor.refresh(signIn: true) }.foregroundStyle(peach)
      }
    }
  }
}
