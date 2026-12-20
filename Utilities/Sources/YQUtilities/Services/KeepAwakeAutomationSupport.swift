// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20. Model automation transitions and anchor grace to the disconnect edge.

import Foundation

enum KeepAwakeAutomationCondition: String, CaseIterable, Hashable {
    case externalDisplay
    case power
    case runningApps
}

enum KeepAwakeAutomationAction: Equatable {
    case none
    case activate
    case deactivate
}

struct KeepAwakePowerDisconnectGrace {
    private var disconnectedAt: ContinuousClock.Instant?

    mutating func deadline(powerEnabled: Bool,
                           wasOnPower: Bool,
                           onPower: Bool,
                           delaySeconds: Int,
                           now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        // Recalculate from the unplug edge when the user edits the delay.
        let origin = wasOnPower ? now : disconnectedAt
        disconnectedAt = nil
        guard powerEnabled, !onPower, delaySeconds > 0, let origin else { return nil }
        let expiry = origin + .seconds(delaySeconds)
        guard expiry > now else { return nil }
        disconnectedAt = origin
        return expiry
    }
}

enum KeepAwakeAutomationSupport {
    private static let screenLockedKey = "CGSSessionScreenIsLocked"

    static func hasExternalDisplay(builtInFlags: [Bool]) -> Bool {
        builtInFlags.contains(false)
    }

    /// The published lid policy can lag behind a temporary assertion, so both
    /// must permit sleep. Ordinary idle-sleep assertions (including media)
    /// must not defeat a closed-lid session's battery cutoff. A Mac with an
    /// external display on AC power can report `AppleClamshellCausesSleep = Yes`
    /// while docked. On confirmed battery power the cutoff needs no display list.
    static func lidSleepIsAllowed(systemAllowsSleep: Bool?, externalDisplayConnected: Bool?,
                                  connectedToPower: Bool?, assertions: [[String: Any]]?) -> Bool {
        guard systemAllowsSleep == true, let assertions else { return false }
        // A confirmed negative on either input rules out powered docking.
        guard connectedToPower == false || externalDisplayConnected == false else { return false }
        return !assertions.contains(where: blocksLidSleep)
    }

    private static let lidWakeTypes: Set<String> = ["UserIsActive", "DisplayWake", "PreventSystemSleep"]

    private static func blocksLidSleep(_ assertion: [String: Any]) -> Bool {
        // Ignore known idle-only types. Untyped assertions can still carry lid flags.
        if let type = assertion["AssertType"] as? String, !lidWakeTypes.contains(type) { return false }
        let appliesToLid = assertion["AppliesOnLidClose"] as? Bool == true
            || assertion["ProcessingHotPlug"] as? Bool == true
        // Only an explicit zero proves that a lid assertion was released.
        return appliesToLid && assertion["AssertLevel"] as? Int != 0
    }

    static func isScreenLocked(sessionDictionary: [String: Any]?) -> Bool {
        guard let value = sessionDictionary?[screenLockedKey] else { return false }
        if let locked = value as? Bool { return locked }
        return (value as? NSNumber)?.boolValue ?? false
    }

    static func selectedAppsAreRunning(selectedBundleIDs: [String],
                                       runningBundleIDs: [String]) -> Bool {
        guard !selectedBundleIDs.isEmpty else { return false }
        return !Set(selectedBundleIDs).isDisjoint(with: runningBundleIDs)
    }

    static func matchingConditions(externalDisplayEnabled: Bool,
                                   externalDisplayConnected: Bool,
                                   powerEnabled: Bool,
                                   connectedToPower: Bool,
                                   runningAppsEnabled: Bool,
                                   selectedAppsRunning: Bool) -> Set<KeepAwakeAutomationCondition> {
        enabledConditions(externalDisplayEnabled: externalDisplayEnabled && externalDisplayConnected,
                          powerEnabled: powerEnabled && connectedToPower,
                          runningAppsEnabled: runningAppsEnabled, hasSelectedApps: selectedAppsRunning)
    }

    /// The conditions a person switched on, whether or not they hold right
    /// now. `matchingConditions` returns "enabled and satisfied", so the two
    /// sets are equal exactly when every enabled condition holds.
    ///
    /// A condition that cannot be evaluated does not count as enabled. The
    /// app list is the only one of the three that can be switched on and left
    /// unconfigured, and `matchingConditions` never reports it while the list
    /// is empty, so counting it here would leave All permanently unsatisfiable
    /// with no sign of why.
    static func enabledConditions(externalDisplayEnabled: Bool,
                                  powerEnabled: Bool,
                                  runningAppsEnabled: Bool,
                                  hasSelectedApps: Bool = true) -> Set<KeepAwakeAutomationCondition> {
        var rules: Set<KeepAwakeAutomationCondition> = []
        if externalDisplayEnabled { rules.insert(.externalDisplay) }
        if powerEnabled { rules.insert(.power) }
        if runningAppsEnabled && hasSelectedApps { rules.insert(.runningApps) }
        return rules
    }

    /// Whether the automation should hold a session open. Any (the default,
    /// and the only behaviour before issue #1587) needs one matching
    /// condition; All needs every enabled one, which is also what ends a
    /// session when one of them goes away: with Any, an app that is still
    /// running keeps the Mac up after its AC power is gone.
    static func conditionsSatisfied(matching: Set<KeepAwakeAutomationCondition>,
                                    enabled: Set<KeepAwakeAutomationCondition>,
                                    requireAll: Bool) -> Bool {
        guard !matching.isEmpty else { return false }
        return requireAll ? matching == enabled : true
    }

    /// Maps the wall-clock time of `picked` onto the next occurrence after
    /// `now`, so a time already past today lands on tomorrow.
    static func resolvedUntilDate(picked: Date, now: Date) -> Date {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.hour, .minute], from: picked)
        guard let candidate = calendar.nextDate(after: now.addingTimeInterval(-60),
                                                matching: components,
                                                matchingPolicy: .nextTime) else {
            return picked
        }
        if candidate > now { return candidate }
        return calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate.addingTimeInterval(24 * 3600)
    }

    /// Whether the Power rule follows a running session that is not automatic.
    /// A manual session is saved and restored on relaunch (issue #4501), and
    /// an open-ended one has no end time, so without this the rule could never
    /// stop it and an Infinite session would outlive the cable forever. It
    /// follows only once the session has seen power: unplugging ends it, but a
    /// session started on battery on purpose is left alone. A timed session
    /// keeps the end the person chose. A Mac with no readable battery never
    /// reports power as matching, so the rule cannot speak for it.
    static func powerRuleFollowsSession(sessionActive: Bool,
                                        automatic: Bool,
                                        openEnded: Bool,
                                        sawPower: Bool,
                                        powerRuleEnabled: Bool) -> Bool {
        sessionActive && !automatic && openEnded && sawPower && powerRuleEnabled
    }

    static func action(featureAvailable: Bool,
                       matchingConditions: Set<KeepAwakeAutomationCondition>,
                       enabledConditions: Set<KeepAwakeAutomationCondition> = [],
                       requireAll: Bool = false,
                       sessionActive: Bool,
                       automaticSessionActive: Bool) -> KeepAwakeAutomationAction {
        let eligible = featureAvailable && conditionsSatisfied(
            matching: matchingConditions, enabled: enabledConditions, requireAll: requireAll)
        switch (eligible, sessionActive, automaticSessionActive) {
        case (true, false, _): return .activate
        case (false, _, true): return .deactivate
        default: return .none
        }
    }
}
