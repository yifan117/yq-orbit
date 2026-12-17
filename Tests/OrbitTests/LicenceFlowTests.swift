import Foundation
import Testing

@testable import Orbit

// Run against the website repository's scripts/licence-qa.mjs, once after
// the first browser checkout and again after buying the second licence.
@MainActor struct LicenceFlowTests {
  let base = URL(string: "http://127.0.0.1:4781/")!
  let email = "alex@example.test"

  func send(_ action: String, _ fields: [String: String], _ token: String?) async throws
    -> AccountReply
  {
    var request = URLRequest(url: base.appendingPathComponent("v1/" + action))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("orbit-macos", forHTTPHeaderField: "X-Orbit-App")
    if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    request.httpBody = try JSONEncoder().encode(fields)
    let (bytes, response) = try await AccountAPI.transport.data(for: request)
    let http = try #require(response as? HTTPURLResponse)
    guard http.statusCode == 200 else { throw AccountFailure.status(http.statusCode) }
    return try JSONDecoder().decode(AccountReply.self, from: bytes)
  }

  @Test(.enabled(if: ["1", "2"].contains(ProcessInfo.processInfo.environment["ORBIT_LICENCE_QA"])))
  func browserPurchaseToSwiftClient() async throws {
    let second = ProcessInfo.processInfo.environment["ORBIT_LICENCE_QA"] == "2"
    let (bytes, _) = try await AccountAPI.transport.data(from: base.appendingPathComponent("key"))
    let key = String(decoding: bytes, as: UTF8.self)
    let macA = MacLicence(mac: try #require(MacLicence.machineID()), key: key)
    let macB = MacLicence(mac: MacLicence.digest("separate QA Mac"), key: key)
    var saved: String?
    func signIn(_ device: MacLicence) async -> OrbitAccount {
      let account = OrbitAccount(
        licence: device, call: send,
        load: { nil },
        save: {
          saved = $0
          return true
        })
      account.email = email
      await account.run("code")
      account.code = "01234567"
      await account.run("verify")
      return account
    }
    if second {
      let other = await signIn(macB)
      try #require(other.member == email)
      await other.run("session")
      #expect(other.member == email)
      return
    }
    let first = await signIn(macA)
    try #require(first.member == email)
    let original = try #require(saved)
    let offline = OrbitAccount(
      licence: macA,
      call: { _, _, _ in throw URLError(.notConnectedToInternet) },
      load: { original }, save: { _ in true })
    await offline.restore()
    #expect(offline.member == email && offline.offlineUntil != nil)
    let copied = OrbitAccount(
      licence: macB,
      call: { _, _, _ in throw URLError(.notConnectedToInternet) },
      load: { original }, save: { _ in true })
    await copied.restore()
    #expect(copied.member == nil)
    await first.run("session")
    #expect(first.member == email)
    await first.run("logout")
    #expect(first.member == nil && saved == nil)
    let other = await signIn(macB)
    #expect(other.member == nil && other.notice.contains("other Macs"))
    let reinstall = await signIn(macA)
    #expect(reinstall.member == email)
  }
}
