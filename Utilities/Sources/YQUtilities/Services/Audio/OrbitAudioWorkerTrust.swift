import Darwin
import Foundation
import Security

/// stdin is a private transport, not an authentication mechanism. Workers
/// accept only an expected signed parent, and parents verify child code before
/// launch. Production requires the same Apple team (or exact local signing
/// certificate); unsigned identity matching is restricted to developer builds.
enum OrbitAudioWorkerTrust {
    enum Role { case system, audioUnit }
    private static let parentIDs = ["com.yqsoftware.utilities","com.yqsoftware.utilities.dev"]
    private static func information(_ code: SecCode) -> [String:Any]? {
        var staticCode: SecStaticCode?
        var value: CFDictionary?
        guard SecCodeCopyStaticCode(code,[],&staticCode) == errSecSuccess,let staticCode,
              SecCodeCopySigningInformation(staticCode,SecCSFlags(rawValue: kSecCSSigningInformation),&value) == errSecSuccess else { return nil }
        return value as? [String:Any]
    }
    private static func selfInformation() -> [String:Any]? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess,let code else { return nil }
        return information(code)
    }
    private static func team(_ info: [String:Any]) -> String? {
        guard let value = info[kSecCodeInfoTeamIdentifier as String] as? String,value.count == 10,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
        return value
    }
    private static func certificate(_ info: [String:Any]) -> Data? {
        guard let value = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else { return nil }
        return SecCertificateCopyData(value) as Data
    }
    private static func requirement(team: String?,ids: [String]) -> SecRequirement? {
        guard !ids.isEmpty,ids.allSatisfy({ !$0.isEmpty && $0.count <= 255 && $0.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46
        } }) else { return nil }
        let identifiers = ids.map { "identifier \""+$0+"\"" }.joined(separator: " or ")
        let text = "("+identifiers+")" + (team.map { " and anchor apple generic and certificate leaf[subject.OU] = \""+$0+"\"" } ?? "")
        var result: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString,[],&result) == errSecSuccess else { return nil }
        return result
    }
    private static func matches(_ info: [String:Any],own: [String:Any]) -> Bool {
        if let ownTeam = team(own) { return team(info) == ownTeam }
        if let ownCertificate = certificate(own) { return certificate(info) == ownCertificate }
        #if YQUTILITIES_DEVELOPMENT
        return certificate(info) == nil && team(info) == nil
        #else
        return false
        #endif
    }
    static func acceptsParent(_ role: Role) -> Bool {
        guard getppid() > 1,let own = selfInformation() else { return false }
        var parent: SecCode?
        // Ask Security to validate the running code through the kernel-backed
        // representation. The sandbox cannot read an arbitrary parent's file.
        let attributes = [kSecGuestAttributePid as String:NSNumber(value: getppid()),
                          kSecGuestAttributeDynamicCode as String:kCFBooleanTrue as Any] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil,attributes,[],&parent) == errSecSuccess,let parent else { return false }
        var ids = parentIDs
        // The separately signed, temporary test executable is never shipped.
        if role == .audioUnit { ids.append("com.yqsoftware.utilities.audio-tests") }
        guard let required = requirement(team: team(own),ids: ids),
              SecCodeCheckValidity(parent,SecCSFlags(rawValue: kSecCSStrictValidate),required) == errSecSuccess,
              let info = information(parent) else { return false }
        return matches(info,own: own)
    }
    static func verifyWorker(_ url: URL,identifier: String) throws {
        guard let own = selfInformation(),let required = requirement(team: team(own),ids: [identifier]) else { throw OrbitAudioWorkerTrustError.untrusted }
        var child: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL,[],&child) == errSecSuccess,let child,
              SecStaticCodeCheckValidity(child,SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures),required) == errSecSuccess else { throw OrbitAudioWorkerTrustError.untrusted }
        var value: CFDictionary?
        guard SecCodeCopySigningInformation(child,SecCSFlags(rawValue: kSecCSSigningInformation),&value) == errSecSuccess,
              let info = value as? [String:Any],matches(info,own: own) else { throw OrbitAudioWorkerTrustError.untrusted }
    }
}

enum OrbitAudioWorkerTrustError: LocalizedError {
    case untrusted
    var errorDescription: String? { "The audio helper’s signing identity could not be verified. Reinstall the matching Orbit build." }
}
