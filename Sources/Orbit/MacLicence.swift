import CryptoKit
import Foundation
import IOKit

struct SignedLease: Codable {
  let payload: String
  let signature: String
}

struct MacLicence {
  struct Claims: Codable {
    let sku: String
    let mac: String
    let session: String
    let email: String
    let issued: Int64
    let expires: Int64
    var updateTicket: String?
  }

  struct Saved: Codable {
    let token: String
    let lease: SignedLease
  }

  static let week: Int64 = 604800
  static let accountURL = URL(string: "https://account.getorbitmac.com/#licence")!
  static let productionKey = "fS46p6y071uMoJm8eZsnxmgOXprbxR2qkZkOuKag6g0="
  let mac: String
  let key: String

  static func digest(_ input: String) -> String {
    SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  // The raw hardware UUID never leaves this function. A reinstall on this
  // hardware produces the same value, even with an empty Keychain.
  static func machineID() -> String? {
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
    guard service != IO_OBJECT_NULL else { return nil }
    defer { IOObjectRelease(service) }
    guard
      let raw = IORegistryEntryCreateCFProperty(
        service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0
      )?.takeRetainedValue() as? String, let uuid = UUID(uuidString: raw),
      uuid.uuidString != "00000000-0000-0000-0000-000000000000"
    else { return nil }
    return digest("com.getorbitmac.activation.v1/" + uuid.uuidString)
  }

  // Free distributions never collect hardware identity or activate a purchase.
  static let current: MacLicence? = nil

  func verify(_ lease: SignedLease?, token: String, now: Date) -> Claims? {
    let seconds = Int64(now.timeIntervalSince1970)
    guard AccountAPI.validSecret(mac), AccountAPI.validSecret(token), let lease,
      let bytes = Data(base64Encoded: lease.payload),
      let signature = Data(base64Encoded: lease.signature),
      let pk = Data(base64Encoded: key),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pk),
      publicKey.isValidSignature(signature, for: bytes),
      let claims = try? JSONDecoder().decode(Claims.self, from: bytes),
      claims.sku == AccountAPI.product, claims.mac == mac,
      claims.session == Self.digest(token), !claims.email.isEmpty,
      claims.issued > 0, claims.issued <= seconds + 300, claims.expires > seconds,
      claims.expires - claims.issued == Self.week
    else { return nil }
    return claims
  }
}
