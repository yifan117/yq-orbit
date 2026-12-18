import AppKit

struct CodexLimits: Decodable {
  struct Window: Decodable {
    let usedPercent: Double
    let windowDurationMins: Int?
    let resetsAt: Int?

    var title: String {
      guard let n = windowDurationMins, n > 0 else { return "Usage" }
      if n == 10_080 { return "Weekly" }
      if n.isMultiple(of: 1440) { return "\(n / 1440)-day" }
      if n.isMultiple(of: 60) { return "\(n / 60)-hour" }
      return "\(n)-minute"
    }
  }
  struct Bucket: Decodable {
    struct Credits: Decodable {
      let unlimited: Bool
      let balance: String?
    }
    let limitName: String?
    let primary: Window?
    let secondary: Window?
    let credits: Credits?
    var windows: [Window] {
      [primary, secondary].compactMap { $0 }.filter { (0...100).contains($0.usedPercent) }
    }
  }
  let rateLimits: Bucket
  let rateLimitsByLimitId: [String: Bucket]?
  let ordinaryUsageAllowed: Bool?

  // The legacy snapshot mirrors one of the named buckets.
  var buckets: [(name: String, value: Bucket)] {
    guard let named = rateLimitsByLimitId, !named.isEmpty else {
      return [(rateLimits.limitName ?? "Codex", rateLimits)]
    }
    return named.keys.sorted().compactMap { id in
      guard let bucket = named[id] else { return nil }
      return (bucket.limitName ?? (id == "codex" ? "Codex" : id), bucket)
    }
  }
}

struct CodexActivity: Decodable {
  struct Summary: Decodable {
    let lifetimeTokens: Int?
    let peakDailyTokens: Int?
    let currentStreakDays: Int?
    let longestStreakDays: Int?
  }
  struct Day: Decodable {
    let startDate: String
    let tokens: Int
  }
  let summary: Summary
  let dailyUsageBuckets: [Day]?

  var days: [Day] {
    (dailyUsageBuckets ?? []).filter { $0.tokens >= 0 }.sorted { $0.startDate > $1.startDate }
  }
}

struct CodexReport {
  let plan: String?
  let limits: CodexLimits?
  let activity: CodexActivity?
  let checked = Date()
}

enum CodexIssue: Error {
  case missingCLI, signedOut, otherProvider, failed, timeout, signInFailed, rejected
}

// One private stdio connection per refresh or browser login. No shell, socket,
// auth file access, transcript requests, or logging of raw protocol messages.
final class CodexUsageClient {
  private let channel = UsagePipe()
  private var sequence = 0
  private struct Reply<T: Decodable>: Decodable { let result: T }
  private struct Header: Decodable {
    let id: Int?
    let method: String?
  }
  private struct Ready: Decodable {}
  private struct Identity: Decodable {
    struct Account: Decodable {
      let type: String
      let planType: String?
    }
    let account: Account?
  }
  private struct Login: Decodable {
    let authUrl: String
    let loginId: String
  }
  private struct Completion: Decodable {
    struct Status: Decodable {
      let loginId: String?
      let success: Bool
    }
    let params: Status
  }

  static var executable: URL? {
    let fm = FileManager.default
    let local = fm.homeDirectoryForCurrentUser
    let apps = [URL(fileURLWithPath: "/Applications"), local.appendingPathComponent("Applications")]
    var candidates = [URL]()
    for root in apps {
      for name in ["ChatGPT.app", "Codex.app"] {
        let resources = root.appendingPathComponent(name + "/Contents/Resources")
        for path in ["codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex-cli/bin/codex", "codex"] {
          candidates.append(resources.appendingPathComponent(path))
        }
      }
    }
    candidates += [local.appendingPathComponent(".local/bin/codex"),
                   URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
                   URL(fileURLWithPath: "/usr/local/bin/codex")]
    return candidates.first {
      fm.isExecutableFile(atPath: $0.path) &&
        (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    }
  }

  static func loginURL(_ string: String) -> URL? {
    guard let url = URL(string: string), url.scheme == "https",
      ["auth.openai.com", "chatgpt.com"].contains(url.host),
      url.user == nil, url.password == nil, url.port == nil
    else { return nil }
    return url
  }

  func read(signIn: Bool, executable: URL? = CodexUsageClient.executable,
            open: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) throws -> CodexReport {
    try Task.checkCancellation()
    guard let executable else { throw CodexIssue.missingCLI }
    try channel.start(executable, arguments: ["app-server"])
    defer { channel.close() }
    let _: Ready = try request("initialize", ["clientInfo": [
      "name": "orbit_usage", "title": "Orbit", "version": "1.0",
    ]])
    try channel.write(["method": "initialized"])
    var identity: Identity = try request("account/read", ["refreshToken": false])
    if identity.account == nil && signIn {
      let login: Login = try request("account/login/start", ["type": "chatgpt"])
      try Task.checkCancellation()
      guard let url = Self.loginURL(login.authUrl), open(url) else { throw CodexIssue.signInFailed }
      let data = try receive(until: .now() + 180) { $0.method == "account/login/completed" }
      let status = try JSONDecoder().decode(Completion.self, from: data).params
      guard status.loginId == login.loginId, status.success else { throw CodexIssue.signInFailed }
      identity = try request("account/read", ["refreshToken": false])
    }
    guard let account = identity.account else { throw CodexIssue.signedOut }
    guard account.type == "chatgpt" else { throw CodexIssue.otherProvider }

    // Version-dependent capabilities. Either report is useful on its own.
    let limits = Result<CodexLimits, Error> {
      try request("account/rateLimits/read", ["excludeResetCreditDetails": true])
    }
    try Task.checkCancellation()
    let activity: CodexActivity? = try? request("account/usage/read", [:])
    try Task.checkCancellation()
    if activity == nil { _ = try limits.get() }
    return CodexReport(plan: account.planType, limits: try? limits.get(), activity: activity)
  }

  private func request<T: Decodable>(_ method: String, _ params: [String: Any]) throws -> T {
    sequence += 1
    try channel.write(["method": method, "params": params, "id": sequence])
    let data = try receive(until: .now() + 30) { $0.id == sequence && $0.method == nil }
    guard let response = try? JSONDecoder().decode(Reply<T>.self, from: data) else {
      throw CodexIssue.rejected
    }
    return response.result
  }

  private func receive(until deadline: DispatchTime, match: (Header) -> Bool) throws -> Data {
    try channel.receive(until: deadline) { line in
      guard let header = try? JSONDecoder().decode(Header.self, from: line) else { return false }
      return match(header)
    }
  }
}
