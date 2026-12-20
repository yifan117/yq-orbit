// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Parse release tags once and select eligible downloads in feed order.

import CryptoKit
import Foundation

/// Pure helpers for checking and comparing application versions according to
/// Semantic Versioning 2.0.0, handling stable and pre-release (beta, rc, alpha) channels.
enum UpdateServiceSupport {

    static func sha256Matches(_ data: Data, expectedHex: String) -> Bool {
        guard expectedHex.utf8.count == SHA256.byteCount * 2 else { return false }
        let actual = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
        return actual == expectedHex.lowercased()
    }

    // MARK: - Pre-release Identifier

    enum PrereleaseIdentifier: Comparable, Equatable, CustomStringConvertible {
        case numeric(Int)
        case string(String)

        init(_ raw: String) {
            if let num = Int(raw) {
                self = .numeric(num)
            } else {
                self = .string(raw)
            }
        }

        var description: String {
            switch self {
            case let .numeric(val): return "\(val)"
            case let .string(val): return val
            }
        }

        static func < (lhs: PrereleaseIdentifier, rhs: PrereleaseIdentifier) -> Bool {
            switch (lhs, rhs) {
            case let (.numeric(l), .numeric(r)):
                return l < r
            case let (.string(l), .string(r)):
                return l.localizedStandardCompare(r) == .orderedAscending
            case (.numeric, .string):
                // Numeric identifiers have lower precedence than non-numeric identifiers.
                return true
            case (.string, .numeric):
                return false
            }
        }
    }

    // MARK: - Semantic Version

    struct SemanticVersion: Comparable, Equatable, CustomStringConvertible {
        let major: Int
        let minor: Int
        let patch: Int
        let prerelease: [PrereleaseIdentifier]

        var isPrerelease: Bool { !prerelease.isEmpty }

        var description: String {
            let core = "\(major).\(minor).\(patch)"
            if prerelease.isEmpty { return core }
            return "\(core)-\(prerelease.map(\.description).joined(separator: "."))"
        }

        init?(raw: String) {
            // Older tags can omit fields or mix words into the numeric core.
            // Keep the first three integers and ignore everything after "+".
            let tag = raw.trimmingCharacters(in: CharacterSet(charactersIn: "vV \t\r\n"))
                .prefix { $0 != "+" }
            let core = tag.prefix { $0 != "-" }
            var numbers = core.split(separator: ".").lazy.compactMap { Int($0) }.makeIterator()
            guard let major = numbers.next() else { return nil }
            let suffix = tag[core.endIndex...].dropFirst()
            self.init(major: major, minor: numbers.next() ?? 0, patch: numbers.next() ?? 0,
                      prerelease: suffix.split(separator: ".").map { PrereleaseIdentifier(String($0)) })
        }

        init(major: Int, minor: Int, patch: Int, prerelease: [PrereleaseIdentifier] = []) {
            self.major = major
            self.minor = minor
            self.patch = patch
            self.prerelease = prerelease
        }

        static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
            let left = (lhs.major, lhs.minor, lhs.patch)
            let right = (rhs.major, rhs.minor, rhs.patch)
            guard left == right else { return left < right }
            if lhs.isPrerelease != rhs.isPrerelease { return lhs.isPrerelease }

            // Equality is exact even where locale-aware ordering ties.
            let common = zip(lhs.prerelease, rhs.prerelease).prefix { $0 == $1 }.count
            if common == min(lhs.prerelease.count, rhs.prerelease.count) {
                return lhs.prerelease.count < rhs.prerelease.count
            }
            return lhs.prerelease[common] < rhs.prerelease[common]
        }
    }

    // MARK: - Version Comparison

    /// Returns true if `candidate` is a higher semantic version than `current`.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let candidateVersion = SemanticVersion(raw: candidate) else { return false }
        guard let currentVersion = SemanticVersion(raw: current) else {
            // If current is invalid or dev string, consider candidate newer if candidate is valid
            return true
        }
        return candidateVersion > currentVersion
    }

    // MARK: - Release Candidate Selection

    struct ReleaseCandidate {
        let tagName: String
        let isPrerelease: Bool
        let isDraft: Bool
        let dmgURL: URL?
        let dmgExpectedBytes: Int64?
        let body: String?
    }

    /// Selects the best update candidate from a list of releases based on channel preferences.
    static func selectUpdate(from candidates: [ReleaseCandidate],
                             currentVersion: String,
                             includeBetas: Bool) -> ReleaseCandidate? {
        let installed = SemanticVersion(raw: currentVersion)
        var winner: (version: SemanticVersion, release: ReleaseCandidate)?
        for release in candidates where !release.isDraft && release.dmgURL != nil {
            guard let version = SemanticVersion(raw: release.tagName) else { continue }
            if !includeBetas && (release.isPrerelease || version.isPrerelease) { continue }
            if let installed, !(installed < version) { continue }
            if let winner, !(winner.version < version) { continue }
            winner = (version, release)
        }
        return winner?.release
    }
}
