import AppKit
import Testing

@testable import Orbit

@MainActor struct HardeningTests {
  @Test func signOutAlwaysClearsLocalState() async {
    var removed = false
    let account = OrbitAccount(
      call: { action, _, _ in
        if action == "session" { return AccountReply(email: "tester@example.test") }
        throw AccountFailure.status(503)
      }, load: { String(repeating: "b", count: 64) },
      save: {
        removed = $0 == nil
        return true
      })
    await account.restore()
    #expect(account.member != nil)
    account.draft = "My private draft"
    await account.run("logout")
    #expect(removed && account.member == nil && account.draft.isEmpty && !account.notice.isEmpty)
  }

  @Test func savedCredentialFormatCheckedBeforeUse() async {
    var calls = 0
    let account = OrbitAccount(
      call: { _, _, _ in
        calls += 1
        return AccountReply()
      }, load: { String(repeating: "z", count: 64) }, save: { _ in true })
    await account.restore()
    #expect(calls == 0 && account.member == nil)
  }

  @Test func boundedImportUsesLocalRegularFile() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    let input = root.appendingPathComponent("example")
    let link = root.appendingPathComponent("alias")
    let data = Data("sample".utf8)
    try data.write(to: input)
    try fm.createSymbolicLink(at: link, withDestinationURL: input)
    let value = try LimitedFile.read(input, max: data.count)
    #expect(value == data)
    for file in [root, link, URL(string: "https://example.test/sample")!] {
      #expect(throws: Error.self) { _ = try LimitedFile.read(file, max: 100) }
    }
    #expect(throws: Error.self) { _ = try LimitedFile.read(input, max: 2) }
  }

  @Test func animationRestorationHasTheSameLimitsAsImport() throws {
    let name = "Orbit.Validation." + UUID().uuidString
    let prefs = try #require(UserDefaults(suiteName: name))
    defer { prefs.removePersistentDomain(forName: name) }
    let state = OrbitState()
    let minimal = #"{"v":"5.7.0","fr":30,"ip":0,"op":30,"w":50,"h":50,"layers":[],"assets":[]}"#
    let good = Data(minimal.utf8)
    #expect(IdleAnimation.validated(good) == good)
    prefs.set(good, forKey: "idleData")
    state.restore(prefs)
    #expect(state.idleData == good)
    let linked = Data(
      minimal.replacingOccurrences(of: "\"assets\":[]", with: "\"assets\":[{}]").utf8)
    for value in [linked, Data(count: 512001), Data("{}".utf8)] {
      prefs.set(value, forKey: "idleData")
      state.restore(prefs)
      #expect(state.idleData == nil)
    }
  }

  @Test func historyIsEmptyAndPausedUntilResumption() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let store = ClipboardStore()
    store.start()
    defer { store.stop() }
    func copy(_ value: String) {
      board.clearContents()
      board.setString(value, forType: .string)
      store.poll(board)
    }
    copy("first")
    copy("second")
    #expect(!store.entries.isEmpty)
    store.setPaused(true)
    copy("paused")
    #expect(store.entries.isEmpty)
    store.setPaused(false)
    copy("third")
    copy("fourth")
    #expect(!store.entries.isEmpty && !store.entries.contains(where: { $0.text == "paused" }))
  }
}
