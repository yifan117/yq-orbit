import Foundation
import Testing

@testable import Orbit

struct TokenValueTests {
  @Test func cachedInputAndReasoningAreSubsets() throws {
    let counts = CodexSession.Counts(inputTokens: 900_000, cachedInputTokens: 800_000,
                                     outputTokens: 100_000, reasoningOutputTokens: 40_000, totalTokens: 1_000_000)
    let mix = try #require(TokenMix.codex(counts))
    #expect(mix.input == 100_000)
    #expect(mix.total == 1_000_000)
    let history = TokenHistory(codex: mix, sessions: 1)
    let estimate = history.estimate(lifetime: 2_000_000, openAI: .astra, anthropic: .sonnet)
    #expect(estimate.codexCount == 2_000_000)
    #expect(estimate.claude == nil)
    #expect(abs((estimate.sum ?? 0) - 10.24) < 0.00001)
    let local = history.estimate(lifetime: nil, openAI: .sol, anthropic: .opus)
    #expect(!local.account)
    #expect(abs((local.sum ?? 0) - 1.28) < 0.00001)
    #expect(TokenMix.codex(.init(inputTokens: 12, cachedInputTokens: 13, outputTokens: 9,
                                  reasoningOutputTokens: 0, totalTokens: 21)) == nil)
  }

  @Test func changingMixRepricesCodexWithoutChangingCountsOrClaude() throws {
    let history = TokenHistory(codex: TokenMix(cached: 1_000_000), claude: TokenMix(output: 1_000_000),
                               sessions: 1, messages: 1)
    for lifetime: Int? in [nil, 3_000_000] {
      let local = history.estimate(lifetime: lifetime, openAI: .astra, anthropic: .sonnet, mix: .local)
      let assumed = history.estimate(lifetime: lifetime, openAI: .astra, anthropic: .sonnet, mix: .assumed)
      #expect(local.mix == .local && assumed.mix == .assumed)
      #expect(local.codexCount == assumed.codexCount)
      #expect(local.claude == 10 && assumed.claude == local.claude)
      let millions = lifetime == nil ? 1.0 : 3.0
      let localValue = try #require(local.sum)
      let assumedValue = try #require(assumed.sum)
      #expect(abs(localValue - (10 + 0.40 * millions)) < 0.000001)
      #expect(abs(assumedValue - (10 + 1.48 * millions)) < 0.000001)
    }
    let empty = TokenHistory().estimate(lifetime: 1_000_000, openAI: .sol, anthropic: .opus, mix: .local)
    #expect(empty.mix == .assumed)
    #expect(abs(empty.usdPerMillion - 0.37) < 0.000001)
  }

  @Test func unknownIsDifferentFromZero() {
    let history = TokenHistory()
    #expect(history.estimate(lifetime: nil, openAI: .astra, anthropic: .sonnet).sum == nil)
    #expect(history.estimate(lifetime: 0, openAI: .astra, anthropic: .sonnet).sum == 0)
    let estimate = history.estimate(lifetime: 1_000_000, openAI: .astra, anthropic: .sonnet)
    #expect(abs((estimate.sum ?? 0) - 1.48) < 0.00001)
  }

  @Test func combinedValueDeduplicatesClaudeMessagesAndSkipsPartialWrites() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let codex = root.appendingPathComponent("codex")
    let claude = root.appendingPathComponent("claude")
    let fm = FileManager.default
    try fm.createDirectory(at: claude, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let one = claude.appendingPathComponent("one.jsonl")
    let two = claude.appendingPathComponent("two.jsonl")
    func row(_ id: String, _ output: Int) -> String {
      """
      {"type":"assistant","message":{"id":"\(id)","model":"demo","usage":{"input_tokens":1000000,"output_tokens":\(output),"cache_creation_input_tokens":1000000,"cache_read_input_tokens":1000000}}}
      """ + "\n"
    }
    try (row("a", 5) + row("a", 1_000_000)).write(to: one, atomically: true, encoding: .utf8)
    let large = String(repeating: "x", count: 131_050) + "\n"
    try (large + row("a", 8) + row("b", 0) + "{").write(to: two, atomically: true, encoding: .utf8)
    let reader = TokenHistoryReader()
    let history = try await reader.scan(codex: codex, claude: claude)
    #expect(history.incomplete)
    #expect(history.messages == 2)
    #expect(history.claude.total == 7_000_000)
    let combined = history.estimate(lifetime: 1_000_000, openAI: .astra, anthropic: .sonnet)
    #expect(abs((combined.claude ?? 0) - 19.2) < 0.00001)
    #expect(abs((combined.sum ?? 0) - 20.68) < 0.00001)
    try fm.removeItem(at: two)
    let after = try await reader.scan(codex: codex, claude: claude)
    #expect(!after.incomplete)
    #expect(after.messages == 1)
    #expect(after.estimate(lifetime: nil, openAI: .astra, anthropic: .opus).sum == 29.2)
  }
}
