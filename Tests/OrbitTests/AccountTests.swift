import Foundation
import Testing

@testable import Orbit

@MainActor struct AccountTests {
  let id = String(repeating: "a", count: 64)
  let email = "customer@example.test"

  @Test func orbitAccountUsesFirstPartyService() {
    #expect(AccountAPI.service.absoluteString == "https://account.getorbitmac.com/v1/")
    #expect(AccountAPI.product == "orbit-macos")
    #expect(!AccountAPI.transport.configuration.httpShouldSetCookies)
    #expect(AccountAPI.transport.configuration.httpCookieStorage == nil)
  }

  @Test func betaUsesFeedbackAccessOnly() {
    #expect(AccountAPI.scope == "orbit-macos:suggestions")
    #expect(AccountAPI.scope != AccountAPI.product)
    #expect(AccountAPI.suggestionsURL.absoluteString == "https://account.getorbitmac.com/#suggestions")
  }

  @Test func incorrectCodeAllowsRetryWithoutReplacingTheChallenge() async {
    let account = OrbitAccount(
      call: { action, _, _ in
        if action == "code" { return AccountReply(challenge: id) }
        throw AccountFailure.status(401)
      }, load: { nil }, save: { _ in false })
    account.email = email
    await account.run("code")
    account.code = "12345678"
    await account.run("verify")
    #expect(account.code.isEmpty && account.challenge == id)
    #expect(account.member == nil && !account.notice.isEmpty)
  }

  @Test func signInSendAndSignOut() async {
    #expect(Tool.matches("feedback") == [.suggestions])
    #expect(Tool.matches("login") == [.suggestions])
    var saved: String?
    var calls = [String]()
    let account = OrbitAccount(
      call: { action, data, token in
        calls.append(action)
        switch action {
        case "code":
          #expect(data == ["email": email])
          return AccountReply(challenge: id)
        case "verify":
          #expect(data["challenge"] == id)
          #expect(data["code"] == "01234567")
          return AccountReply(email: email, token: id)
        case "suggest":
          #expect(data == ["message": "A keyboard shortcut"])
          #expect(token == id)
          return AccountReply(ok: true)
        case "logout":
          #expect(token == id)
          return AccountReply(ok: true)
        default: throw AccountFailure.invalid
        }
      }, load: { nil },
      save: {
        saved = $0
        return true
      })
    await account.run("suggest")
    account.email = email
    await account.run("code")
    account.code = "01234567"
    await account.run("verify")
    #expect(account.member == email && saved == id)
    #expect(account.code.isEmpty && account.challenge == nil)
    account.draft = "  "
    await account.run("suggest")
    account.draft = String(repeating: "😃", count: 1001)
    await account.run("suggest")
    account.draft = "A keyboard shortcut"
    await account.run("suggest")
    #expect(account.draft.isEmpty && !account.notice.isEmpty)
    account.draft = "A different idea"
    #expect(account.notice.isEmpty)
    await account.run("logout")
    #expect(account.member == nil && saved == nil)
    #expect(calls == ["code", "verify", "suggest", "logout"])
  }
  @Test func keychainRunsOffMainThread() async {
    let onMain = await KeychainIO.perform { Thread.isMainThread }
    #expect(!onMain)
  }

  @Test func pendingUnlockKeepsUIResponsiveAndPreventsOverlappingRequests() async {
    var calls = [String]()
    var reads = 0
    weak var restoring: OrbitAccount?
    let account = OrbitAccount(
      call: { action, _, _ in
        calls.append(action)
        return AccountReply(email: email)
      }, load: {
        reads += 1
        await Task { @MainActor in
          guard let account = restoring else {
            Issue.record("Missing account")
            return
          }
          #expect(account.busy && account.member == nil)
          await account.restore()
          await account.run("code")
          #expect(reads == 1 && calls.isEmpty)
        }.value
        return id
      }, save: { _ in true })
    restoring = account
    await account.restore()
    #expect(calls == ["session"])
    #expect(!account.busy && account.member == email)
  }

  @Test func revokedCannotRestore() async {
    var cleared = false
    let account = OrbitAccount(
      call: { action, _, token in
        #expect(action == "session" && token == id)
        throw AccountFailure.status(403)
      }, load: { id },
      save: {
        cleared = $0 == nil
        return true
      })
    await account.restore()
    #expect(cleared && account.member == nil)
  }
  @Test func deliveryFailureKeepsDraft() async {
    let account = OrbitAccount(
      call: { action, _, _ in
        if action == "session" { return AccountReply(email: email) }
        throw AccountFailure.status(503)
      }, load: { id }, save: { _ in true })
    await account.restore()
    account.draft = "Add a new shortcut"
    await account.run("suggest")
    #expect(account.member == email)
    #expect(account.draft == "Add a new shortcut" && !account.notice.isEmpty)
  }
}
