// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

enum DiscoverApp: String, CaseIterable, Codable, Sendable {
    case storage, markup

    var name: String { self == .storage ? "Orbit Storage" : "Orbit Markup" }
    var bundleID: String { "com.yqsoftware." + name.replacingOccurrences(of: " ", with: "") }
    var filename: String { name + ".app" }
}

enum DiscoverFailure: String, LocalizedError {
    case metadata = "Orbit couldn’t verify the release catalogue. Check for a newer Orbit release."
    case unavailable = "No verified release is available."
    case transfer = "The download didn’t finish. Check your connection and try again."
    case digest = "The download didn’t match the signed release. Try again later."
    case archive = "The app package contains invalid or unsafe files."
    case identity = "The app identity or version doesn’t match the release."
    case publisher = "Orbit couldn’t verify the developer signature and notarisation."
    case policy = "macOS didn’t approve this app. Check for a newer release."
    case quarantine = "Orbit couldn’t preserve the download’s quarantine information."
    case incompatible = "This release requires a compatible version of macOS on Apple silicon."
    case space = "Free up space on this Mac and try again."
    case permission = "Check write access to your Applications folder and try again."
    case occupied = "Another copy or an unrecognised file is in the way. Check Applications in Finder."
    case busy = "An installation or another app action is in progress."
    case running = "Quit the app, then try again."
    case rollback = "Orbit couldn’t restore the previous version. The recovery folder was kept in Applications."
    case launch = "macOS couldn’t open the app. Check it in Finder and try again."
    case changed = "The app or release changed. Review it again before continuing."

    var errorDescription: String? { rawValue }
}

struct DiscoverRelease: Codable, Equatable, Sendable {
    let app: DiscoverApp
    let bundleID: String
    let version: String
    let build: Int
    let minimumOS: String
    let architecture: String
    let url: URL
    let bytes: Int
    let sha256: String

    static func components(_ value: String) throws -> OperatingSystemVersion {
        guard value.wholeMatch(of: #/[0-9]{1,4}(\.[0-9]{1,4}){0,2}/#) != nil else {
            throw DiscoverFailure.metadata
        }
        let parts = value.split(separator: ".").compactMap { Int($0) } + [0, 0]
        return .init(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2])
    }

    func checkCompatibility() throws {
        #if arch(arm64)
        guard architecture == "arm64",
              ProcessInfo.processInfo.isOperatingSystemAtLeast(try Self.components(minimumOS)) else {
            throw DiscoverFailure.incompatible
        }
        #else
        throw DiscoverFailure.incompatible
        #endif
    }

    func verify(_ data: Data) throws {
        guard data.count == bytes else { throw DiscoverFailure.transfer }
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw DiscoverFailure.digest
        }
    }
}

struct DiscoverCatalogue: Sendable {
    struct Payload: Codable, Sendable {
        let expires: Int64
        let releases: [DiscoverRelease]
    }

    struct Envelope: Codable {
        let payload: Data
        let signature: Data
    }

    private let payload: Payload
    let verifiedKey: Data
    var releases: [DiscoverRelease] { payload.releases }
    var current: Bool { Double(payload.expires) > Date().timeIntervalSince1970 }

    static func read(_ bytes: Data, key: Data) throws -> Self {
        let decoder = JSONDecoder()
        guard bytes.count <= 64 * 1024,
              let envelope = try? decoder.decode(Envelope.self, from: bytes),
              let signer = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              signer.isValidSignature(envelope.signature, for: envelope.payload),
              let catalogue = try? decoder.decode(Payload.self, from: envelope.payload),
              Double(catalogue.expires) > Date().timeIntervalSince1970,
              Set(catalogue.releases.map(\.app)).count == catalogue.releases.count else {
            throw DiscoverFailure.metadata
        }
        for release in catalogue.releases {
            try DiscoverNetwork.validate(release.url)
            _ = try DiscoverRelease.components(release.minimumOS)
            _ = try DiscoverRelease.components(release.version)
            guard release.bundleID == release.app.bundleID, release.build > 0,
                  (1...32 * 1024 * 1024).contains(release.bytes),
                  release.sha256.wholeMatch(of: #/[0-9a-f]{64}/#) != nil else {
                throw DiscoverFailure.metadata
            }
        }
        return Self(payload: catalogue, verifiedKey: key)
    }
}

typealias DiscoverFetch = @Sendable (URL, Int) async throws -> Data

// The signed companion supplies the catalogue URL and public key. A release
// cannot change the origin, the publisher or the list of supported apps.
final class DiscoverNetwork: NSObject, URLSessionTaskDelegate {
    static func validate(_ url: URL) throws {
        guard url.absoluteString.wholeMatch(of: #/https:\/\/getorbitmac\.com\/[A-Za-z0-9_\/.-]+/#) != nil,
              !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
              url.host == "getorbitmac.com" else { throw DiscoverFailure.metadata }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func fetch(_ url: URL, limit: Int) async throws -> Data {
        try validate(url)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 180
        let session = URLSession(configuration: config, delegate: DiscoverNetwork(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url == url, response.expectedContentLength <= limit else {
            throw DiscoverFailure.transfer
        }
        var data = Data()
        data.reserveCapacity(limit)
        for try await byte in bytes {
            guard data.count < limit else { throw DiscoverFailure.transfer }
            if data.count.isMultiple(of: 16384) { try Task.checkCancellation() }
            data.append(byte)
        }
        return data
    }
}
