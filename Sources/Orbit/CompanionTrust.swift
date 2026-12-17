import Foundation
import Security

/// Runs on a background task immediately before launching the embedded app.
/// A registered URL handler, stale bundle or foreign signed replacement must
/// never receive an Orbit launch merely because its directory exists.
enum OrbitCompanionTrust {
  static func verify(_ url: URL) -> Bool {
    var own: SecCode?, ownStatic: SecStaticCode?, ownDictionary: CFDictionary?
    guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
      SecCodeCopyStaticCode(own, [], &ownStatic) == errSecSuccess, let ownStatic,
      SecCodeCopySigningInformation(ownStatic, SecCSFlags(rawValue: kSecCSSigningInformation), &ownDictionary) == errSecSuccess,
      let ownInfo = ownDictionary as? [String: Any] else { return false }
    let team = ownInfo[kSecCodeInfoTeamIdentifier as String] as? String
    if let team, !(team.count == 10 && team.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })) { return false }
    let expression = "identifier \"com.yqsoftware.utilities\"" + (team.map { " and anchor apple generic and certificate leaf[subject.OU] = \"" + $0 + "\"" } ?? "")
    var requirement: SecRequirement?, child: SecStaticCode?, childDictionary: CFDictionary?
    guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
      SecStaticCodeCreateWithPath(url as CFURL, [], &child) == errSecSuccess, let child,
      SecStaticCodeCheckValidity(child, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess,
      SecCodeCopySigningInformation(child, SecCSFlags(rawValue: kSecCSSigningInformation), &childDictionary) == errSecSuccess,
      let childInfo = childDictionary as? [String: Any] else { return false }
    if let team { return childInfo[kSecCodeInfoTeamIdentifier as String] as? String == team }
    let ownCertificate = (ownInfo[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
    let childCertificate = (childInfo[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
    if let ownCertificate, let childCertificate {
      return SecCertificateCopyData(ownCertificate) as Data == SecCertificateCopyData(childCertificate) as Data
    }
    #if ORBIT_PRIVATE_BETA || DEBUG
    return ownCertificate == nil && childCertificate == nil && childInfo[kSecCodeInfoTeamIdentifier as String] == nil
    #else
    return false
    #endif
  }
}
