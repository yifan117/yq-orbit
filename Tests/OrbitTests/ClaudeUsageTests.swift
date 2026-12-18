import Foundation
import Testing

@testable import Orbit

struct ClaudeUsageTests {
  @Test func limitsKeepIdleWindowsAndIgnoreExpiredOrInvalidValues() throws {
    let data = Data("""
      {"rate_limits_available":true,"subscription_type":"max","rate_limits":{
        "five_hour":{"utilization":0,"resets_at":null},
        "seven_day":{"utilization":47.5,"resets_at":"2026-12-26T11:20:00.330Z"},
        "seven_day_sonnet":{"utilization":90,"resets_at":"2025-12-01T01:00:00Z"},
        "seven_day_opus":{"utilization":true,"resets_at":null}}}
      """.utf8)
    let result = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let report = try ClaudeUsage.parse(result, now: Date(timeIntervalSince1970: 1_797_100_000))
    #expect(report.plan == "max")
    #expect(report.windows.map { $0.1.usedPercent } == [0, 47.5])
    #expect(report.windows.map { $0.1.title } == ["5-hour", "Weekly"])
    #expect(report.windows.last?.1.resetsAt != nil)
    #expect(throws: ClaudeUsage.Issue.signedOut) {
      try ClaudeUsage.parse(["rate_limits_available": false])
    }
    #expect(throws: ClaudeUsage.Issue.unavailable) {
      try ClaudeUsage.parse(["rate_limits_available": true, "rate_limits": [String: Any]()])
    }
  }

  @Test func latestAssistantResponseIncludesCachesOnlyOnce() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let line = #"{"type":"assistant","timestamp":"2026-12-18T09:20:00.000Z","cwd":"/private/Project","message":{"model":"test","usage":{"input_tokens":12,"output_tokens":8,"cache_creation_input_tokens":5,"cache_read_input_tokens":11}}}"#
    try (line + "\n" + line + "\n" + #"{"type":"assistant""#).write(to: file, atomically: true, encoding: .utf8)
    let response = try #require(try ClaudeResponse.read(file))
    #expect(response.total == 36)
    #expect(response.project == "Project")
    #expect(response.usage.cacheReadInputTokens == 11)
    try (line.replacingOccurrences(of: ":12,", with: ":-2,") + "\n").write(to: file, atomically: true, encoding: .utf8)
    #expect(try ClaudeResponse.read(file) == nil)
  }

  @Test func claudeControlProtocolNeverSendsAPrompt() throws {
    let script = """
      #!/bin/sh
      read init
      case "$init" in *control_request*initialize*|*initialize*control_request*) ;; *) exit 1 ;; esac
      echo '{"type":"control_response","response":{"request_id":"init","subtype":"success","response":{}}}'
      read usage
      case "$usage" in *control_request*get_usage*|*get_usage*control_request*) ;; *) exit 1 ;; esac
      echo '{"type":"system","subtype":"init"}'
      echo '{"type":"control_response","response":{"request_id":"usage","subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"seven_day_opus":{"utilization":73}}}}}'
      """
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try script.write(to: file, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    let report = try ClaudeUsage.read(file)
    #expect(report.windows.first?.0 == "Opus")
    #expect(report.windows.first?.1.usedPercent == 73)
  }

  @Test @MainActor func retryRetainsReportAndSignOutClearsIt() async throws {
    final class Sequence: @unchecked Sendable {
      let lock = NSLock()
      var calls = 0
      func read() throws -> CodexReport {
        try lock.withLock {
          calls += 1
          switch calls {
          case 1: return CodexReport(plan: "test", limits: nil, activity: nil)
          case 2: throw CodexIssue.timeout
          default: throw CodexIssue.signedOut
          }
        }
      }
    }
    let sequence = Sequence()
    let monitor = UsageMonitor { _ in try sequence.read() }
    func settle() async throws {
      for _ in 0..<200 where monitor.busy { try await Task.sleep(for: .milliseconds(5)) }
      try #require(!monitor.busy)
    }
    monitor.refresh()
    try await settle()
    let checked = try #require(monitor.report?.checked)
    monitor.refreshIfDue(now: checked.addingTimeInterval(1))
    #expect(!monitor.busy)
    monitor.refreshIfDue(now: .distantFuture)
    try await settle()
    #expect(monitor.issue == .timeout)
    #expect(monitor.report?.checked == checked)
    #expect(monitor.nextCheck != nil)
    monitor.refreshIfDue(now: .distantFuture)
    try await settle()
    #expect(monitor.issue == .signedOut)
    #expect(monitor.nextCheck == nil)
    #expect(monitor.report == nil)
    monitor.disconnect()
    #expect(!monitor.connected)
  }
}
