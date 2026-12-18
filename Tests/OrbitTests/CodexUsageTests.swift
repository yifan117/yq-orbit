import Foundation
import Testing

@testable import Orbit

struct CodexUsageTests {
  @Test func limitsUseNamedBucketsWithoutCountingLegacyTwice() throws {
    let data = Data("""
      {"rateLimits":{"primary":{"usedPercent":25}},
       "rateLimitsByLimitId":{
         "codex":{"primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1700000000},
                  "secondary":{"usedPercent":0,"windowDurationMins":10080}},
         "extra":{"limitName":"Extra","primary":{"usedPercent":101}}},
       "ordinaryUsageAllowed":false}
      """.utf8)
    let limits = try JSONDecoder().decode(CodexLimits.self, from: data)
    #expect(limits.buckets.map(\.name) == ["Codex", "Extra"])
    let windows = limits.buckets.flatMap { $0.value.windows }
    #expect(windows.map(\.title) == ["5-hour", "Weekly"])
    #expect(windows.map(\.usedPercent) == [25, 0])
    #expect(windows.first?.resetsAt == 1_700_000_000)
    #expect(limits.ordinaryUsageAllowed == false)
  }

  @Test func historyPreservesGapsAndUnknowns() throws {
    let data = Data("""
      {"summary":{"lifetimeTokens":5000000000},"dailyUsageBuckets":[
        {"startDate":"2026-12-10","tokens":0},{"startDate":"2026-12-15","tokens":52},
        {"startDate":"2026-12-16","tokens":-1}]}
      """.utf8)
    let report = try JSONDecoder().decode(CodexActivity.self, from: data)
    #expect(report.days.map(\.tokens) == [52, 0])
    #expect(report.summary.lifetimeTokens == 5_000_000_000)
    #expect(report.summary.currentStreakDays == nil)
  }

  @Test func loginOnlyOpensKnownHTTPSHosts() {
    #expect(CodexUsageClient.loginURL("https://auth.openai.com/oauth/authorize?state=abc") != nil)
    #expect(CodexUsageClient.loginURL("https://chatgpt.com/login") != nil)
    for url in ["file:///tmp/a", "http://auth.openai.com", "https://chatgpt.com.example.org",
                "https://example.org@chatgpt.com", "https://chatgpt.com:5050"] {
      #expect(CodexUsageClient.loginURL(url) == nil)
    }
  }

  @Test func browserLoginAndOlderCLI() throws {
    // A fixture speaks the same line protocol without touching Codex or the network.
    let script = """
      #!/bin/sh
      read init
      echo '{"id":1,"result":{}}'
      read initialized
      read identity
      echo '{"id":2,"result":{"account":null}}'
      read login
      echo '{"id":3,"result":{"type":"chatgpt","loginId":"a","authUrl":"https://auth.openai.com/login"}}'
      echo '{"method":"account/updated","params":{}}'
      echo '{"method":"account/login/completed","params":{"success":true,"loginId":"a"}}'
      read identity
      echo '{"id":4,"result":{"account":{"type":"chatgpt","planType":"plus"}}}'
      read limits
      echo '{"id":5,"result":{"rateLimits":{"primary":{"usedPercent":37}}}}'
      read history
      echo '{"id":6,"error":{"code":-32601,"message":"Method not found"}}'
      """
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try script.write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    var opened = false
    #expect(throws: CodexIssue.signedOut) {
      _ = try CodexUsageClient().read(signIn: false, executable: url) { _ in opened = true; return true }
    }
    #expect(!opened)
    let report = try CodexUsageClient().read(signIn: true, executable: url) { _ in opened = true; return true }
    #expect(opened)
    #expect(report.plan == "plus")
    #expect(report.limits?.buckets.first?.value.windows.first?.usedPercent == 37)
    #expect(report.activity == nil)
  }

  @Test func sessionTailSkipsPartialLinesAndDoesNotAddCumulativeCounts() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let url = folder.appendingPathComponent("rollout-test.jsonl")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func record(_ count: Int) -> String {
      """
      {"timestamp":"2026-12-18T05:30:00.500Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\(count),"input_tokens":60,"cached_input_tokens":20,"output_tokens":10,"reasoning_output_tokens":5},"last_token_usage":{"total_tokens":9}}}}
      """
    }
    let lines = [
      #"{"type":"session_meta","payload":{"cwd":"/private/Example"}}"#,
      String(repeating: "x", count: 1_100_000),
      record(55), record(70), record(70), record(-1),
      #"{"type":"response_item","payload":{"type":"token_count"}}"#,
      String(record(100).dropLast(2)),
    ]
    try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    let link = folder.appendingPathComponent("rollout-link.jsonl")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
    #expect(throws: (any Error).self) { try CodexSession.read(link) }
    let reader = CodexSessionReader()
    let sessions = try await reader.recent(in: folder)
    #expect(sessions.count == 1)
    let session = try #require(sessions.first)
    #expect(session.project == "Example")
    #expect(session.counts.totalTokens == 70)
    #expect(session.counts.cachedInputTokens == 20)
    #expect(session.counts.reasoningOutputTokens == 5)
    #expect(session.last?.totalTokens == 9)
    try (record(85) + "\n").write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 10)], ofItemAtPath: url.path)
    let updated = try await reader.recent(in: folder)
    #expect(updated.first?.counts.totalTokens == 85)
    try FileManager.default.removeItem(at: url)
    let remaining = try await reader.recent(in: folder)
    #expect(remaining.isEmpty)
  }

  @Test @MainActor func idleUntilConnected() {
    let monitor = UsageMonitor()
    #expect(!monitor.connected && !monitor.busy && monitor.report == nil)
    #expect(Tool.matches("chatgpt") == [.usage])
  }
}
