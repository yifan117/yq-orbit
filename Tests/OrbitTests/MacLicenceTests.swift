import CryptoKit
import Foundation
import Testing

@testable import Orbit

@MainActor struct MacLicenceTests {
  let email = "buyer@example.test"
  let token = String(repeating: "a", count: 64)
  let signingKey = Curve25519.Signing.PrivateKey()
  let start = Date(timeIntervalSince1970: 1_790_000_000)
  var mac: MacLicence {
    MacLicence(
      mac: MacLicence.digest("Mac-A"),
      key: signingKey.publicKey.rawRepresentation.base64EncodedString())
  }

  func lease(at date: Date) throws -> SignedLease {
    let issued = Int64(date.timeIntervalSince1970)
    let claims = MacLicence.Claims(
      sku: "orbit-macos", mac: mac.mac, session: MacLicence.digest(token),
      email: email, issued: issued, expires: issued + 604800)
    let bytes = try JSONEncoder().encode(claims)
    return SignedLease(
      payload: bytes.base64EncodedString(),
      signature: try signingKey.signature(for: bytes).base64EncodedString())
  }

  @Test func leaseBoundToThisMacSessionAndWeek() throws {
    let original = try lease(at: start)
    #expect(mac.verify(original, token: token, now: start)?.email == email)
    #expect(mac.verify(original, token: token, now: start.addingTimeInterval(604799)) != nil)
    #expect(mac.verify(original, token: token, now: start.addingTimeInterval(604800)) == nil)
    #expect(mac.verify(original, token: token, now: start.addingTimeInterval(-3600)) == nil)
    let other = MacLicence(mac: MacLicence.digest("Mac-B"), key: mac.key)
    #expect(other.verify(original, token: token, now: start) == nil)
    #expect(mac.verify(original, token: MacLicence.digest("other"), now: start) == nil)
    let spoof = SignedLease(
      payload: original.payload, signature: String(original.signature.reversed()))
    #expect(mac.verify(spoof, token: token, now: start) == nil)
    #expect(
      MacLicence(mac: mac.mac, key: MacLicence.productionKey).verify(
        original, token: token, now: start) == nil)
  }

  @Test func restoreOfflineButNeverAfterOnlineRevocation() async throws {
    let saved = MacLicence.Saved(token: token, lease: try lease(at: start))
    let value = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
    var current = start.addingTimeInterval(604799)
    var revoked = false
    var erased = false
    let account = OrbitAccount(
      licence: mac, now: { current },
      call: { action, body, auth in
        #expect(action == "session" && body["mac"] == mac.mac && auth == token)
        if revoked { throw AccountFailure.status(403) }
        throw URLError(.notConnectedToInternet)
      }, load: { value },
      save: {
        erased = $0 == nil
        return true
      })
    await account.restore()
    #expect(account.member == email && account.offlineUntil == start.addingTimeInterval(604800))
    revoked = true
    await account.run("session")
    #expect(account.member == nil && erased && account.offlineUntil == nil)

    current = start.addingTimeInterval(604800)
    let expired = OrbitAccount(
      licence: mac, now: { current },
      call: { _, _, _ in throw URLError(.notConnectedToInternet) }, load: { value })
    await expired.restore()
    #expect(expired.member == nil && !expired.notice.isEmpty)
  }

  @Test func activationNeedsSignedProofAndShowsPermanentLimit() async {
    var status = 409
    let account = OrbitAccount(
      licence: mac,
      call: { action, body, _ in
        if action == "code" { return AccountReply(challenge: token) }
        #expect(body["mac"] == mac.mac && body["activation"] == "permanent")
        if status == 409 { throw AccountFailure.status(status) }
        return AccountReply(email: email, token: token)
      }, load: { nil },
      save: { _ in
        Issue.record("Must not save an unverified session")
        return false
      })
    account.email = email
    await account.run("code")
    account.code = "12345678"
    await account.run("verify")
    #expect(account.member == nil && account.notice.contains("other Macs"))
    status = 200
    await account.run("code")
    account.code = "12345678"
    await account.run("verify")
    #expect(account.member == nil)
  }

  @Test func realMacIdentifierIsStable() throws {
    if ProcessInfo.processInfo.environment["ORBIT_DEVICE_TESTS"] == "1" {
      let first = try #require(MacLicence.machineID())
      #expect(AccountAPI.validSecret(first))
      #expect(MacLicence.machineID() == first)
    }
  }
}
