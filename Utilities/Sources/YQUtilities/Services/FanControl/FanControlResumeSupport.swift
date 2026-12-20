// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

// Kept apart from FanControlSupport.swift, which the protected helper also
// compiles: resuming is the app's own business, and code the helper never
// runs must not change its binary and force every Mac to register it again.
extension FanControlConfiguration {
    private struct ConfirmedRelease: Codable {
        let releasedConfiguration: FanControlConfiguration

        init?(_ candidate: FanControlConfiguration) {
            guard candidate.mode != .system, FanControlPolicy.validConfiguration(candidate) else { return nil }
            releasedConfiguration = candidate
        }

        // Preserve the existing envelope and reject invalid settings at the
        // decoding boundary, including legacy payloads without the envelope.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let candidate = try container.decode(FanControlConfiguration.self, forKey: .releasedConfiguration)
            guard let release = Self(candidate) else {
                throw DecodingError.dataCorruptedError(forKey: .releasedConfiguration, in: container,
                                                       debugDescription: "Invalid fan resume configuration")
            }
            self = release
        }
    }

    static func encodeResume(_ configuration: FanControlConfiguration) -> String? {
        guard let release = ConfirmedRelease(configuration) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(release)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func decodeResume(_ value: String) -> FanControlConfiguration? {
        try? JSONDecoder().decode(ConfirmedRelease.self, from: Data(value.utf8)).releasedConfiguration
    }
}

enum FanControlInterruption: Equatable {
    case stopped(FanControlStopReason?)
    case dismissed(FanControlStopReason?)
    case applyFailed
    case resumeFailed

    // Keep the manual-Apply requirement after retiring an acknowledged cause.
    static let acknowledgedStop = "dismissed"
    static let refusedApply = "applyFailed"

    init?(storedStop: String) {
        switch storedStop {
        case Self.acknowledgedStop: return nil
        case Self.refusedApply: self = .applyFailed
        default:
            // Raw reasons from older clients came from the shared helper snapshot.
            let prefix = "local."
            let reason = storedStop.hasPrefix(prefix)
                ? FanControlStopReason(rawValue: String(storedStop.dropFirst(prefix.count))) : nil
            self = .stopped(reason)
        }
    }
}

enum FanControlRequest {
    case read, apply, restore, prepareUnregister, replaceRegistration
}

enum FanControlResumePolicy {
    /// Right after a wake the SMC can refuse a curve for a moment, before the
    /// fans and temperature sensors answer again. A refused resume is tried
    /// again on this schedule, about two minutes in all, before the card
    /// reports that the fans stayed with the system.
    static let retryDelays: [TimeInterval] = [2, 3, 5, 8, 13, 20, 30, 30]

    /// The wait before the next attempt, or nil once every retry is spent.
    static func retryDelay(afterFailures failures: Int) -> TimeInterval? {
        retryDelays.indices.contains(failures) ? retryDelays[failures] : nil
    }

    /// The helper itself hands the fans back under serious thermal pressure,
    /// so a resume waits for it to ease instead of fighting that stop.
    static func defersResume(thermalState: ProcessInfo.ThermalState) -> Bool {
        thermalState == .serious || thermalState == .critical
    }
}
