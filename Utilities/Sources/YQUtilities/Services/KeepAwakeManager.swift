// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Rework session transitions, power sampling, assertion ownership and lid recovery.

import AppKit
import Combine
import IOKit.ps
import IOKit.pwr_mgt
import os

/// Core of the energy feature: manages "keep awake" sessions through IOKit power
/// assertions, the closed-lid mode (pmset disablesleep, administrator password)
/// and the battery protection watchdog.
final class KeepAwakeManager: ObservableObject {
    static let shared = KeepAwakeManager()
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "yqutilities",
                                    category: "keep-awake")

    enum EndReason { case manual, timer, battery, quit }
    enum SessionTrigger { case manual, launch, automation }

    @Published private(set) var isActive = false
    @Published private(set) var endDate: Date? // nil = indefinite
    @Published private(set) var sessionTrigger: SessionTrigger?
    /// The preset the session started from; nil for an end time or automation.
    @Published private(set) var sessionMinutes: Int?
    @Published private(set) var runningAppBundleIDs: [String] = []
    @Published private(set) var activeAutomationConditions = Set<KeepAwakeAutomationCondition>()
    @Published private(set) var waitingForPower = false
    @Published private(set) var clamshellActive = false {
        didSet {
            guard clamshellActive != oldValue else { return }
            syncLidDimmingObserver()
        }
    }
    @Published private(set) var passwordlessClamshell = false
    @Published private(set) var clamshellSetupInProgress = false
    @Published private(set) var clamshellSetupFailed = false

    /// Persistent preference: when on, every keep-awake session also disables
    /// lid sleep, and ending the session restores it — no per-session setup.
    @Published var clamshellPreferred: Bool {
        didSet {
            guard clamshellPreferred != oldValue else { return }
            UserDefaults.standard.set(clamshellPreferred, forKey: DefaultsKey.clamshellPreferred)
            clamshellSetupFailed = false
            guard !isTerminating else { return }
            if clamshellPreferred {
                if !sessionPausedForScreenLock { applyClamshellPreference() }
            } else {
                let restore = clamshellNeedsRestore
                clamshellSetupInProgress = false
                clamshellSetupID = nil
                if restore { disableClamshell(synchronous: false) }
            }
        }
    }

    /// Persistent preference: dims the built-in display to zero while the
    /// closed-lid mode is actually in effect, restoring the captured
    /// brightness when the lid opens again.
    @Published var dimScreenOnLidClose: Bool {
        didSet {
            guard dimScreenOnLidClose != oldValue else { return }
            UserDefaults.standard.set(dimScreenOnLidClose, forKey: DefaultsKey.dimScreenOnLidClose)
            if !dimScreenOnLidClose { applyDimmingAction(LidDimmingSupport.restoring(saved: savedDisplayBrightness)) }
            syncLidDimmingObserver()
        }
    }

    var onSessionEnded: ((EndReason) -> Void)?

    private var systemAssertion = IOPMAssertionID(0)
    private var displayAssertion = IOPMAssertionID(0)
    private var hasSystemAssertion = false
    private var hasDisplayAssertion = false
    private var endTimer: Timer?
    private var batteryTimer: Timer?
    private var mouseJiggleTimer: Timer?
    private var pendingMouseReturn: DispatchWorkItem?
    private var defaultsObserver: AnyCancellable?
    private var screenParametersObserver: NSObjectProtocol?
    private var screenLockObservers: [NSObjectProtocol] = []
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var runningAppsObservation: NSKeyValueObservation?
    private var automationEvaluationWorkItem: DispatchWorkItem?
    private var powerDisconnectGrace = KeepAwakePowerDisconnectGrace()
    private var powerDisconnectEvaluation: (deadline: ContinuousClock.Instant, task: Task<Void, Never>)?
    private var lastExternalDisplayConnected: Bool?
    private var lastExternalPowerConnected = false
    private var screenLocked = false
    private var sessionPausedForScreenLock = false
    private var automationSuppressedUntilConditionsClear = false
    /// Whether power was connected at some point during the current session.
    /// Only then can losing it end an open-ended session that is not automatic.
    private var sessionSawPower = false
    private var recoveryCompleted = false
    private var launchActivationPending = true
    private var isTerminating = false
    private var clamshellEnablePending = false
    private var clamshellRestorePending = false
    private var clamshellOperationGeneration = 0
    private var clamshellSetupID: UUID?
    private var lidSleepGeneration = 0
    private var lidSleepAttemptsRemaining = 0
    private var lidDimmingNotificationPort: IONotificationPortRef?
    private var lidDimmingNotification: io_object_t = 0
    private var lidClosedForDimming: Bool?
    private var savedDisplayBrightness: Double?
    private static let screenLockNotification = Notification.Name("com.apple.screenIsLocked")
    private static let screenUnlockNotification = Notification.Name("com.apple.screenIsUnlocked")
    /// Guards the closed-lid setup against an infinite retry loop: if `pmset
    /// disablesleep` keeps failing while the sudoers rule still checks out as
    /// installed, re-preparing would bounce here forever (and flicker the
    /// caption). One automatic re-acquire per user attempt, then we give up.
    private var clamshellSetupRetried = false
    /// A reply to a settings change already waiting for the next run loop turn.
    private var preferenceSyncScheduled = false

    private init() {
        clamshellPreferred = UserDefaults.standard.bool(forKey: DefaultsKey.clamshellPreferred)
        dimScreenOnLidClose = UserDefaults.standard.bool(forKey: DefaultsKey.dimScreenOnLidClose)
        refreshPasswordlessStatus()
        // Every settings write announces itself, including the ones made from
        // inside this class, so a burst folds into a single reply on the next
        // turn of the run loop rather than one full pass per write.
        defaultsObserver = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .sink { [weak self] _ in
                guard let self, !self.preferenceSyncScheduled else { return }
                self.preferenceSyncScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.preferenceSyncScheduled = false
                    self.syncWithPreferences()
                }
            }
    }

    /// Refreshes (in the background) whether the closed-lid sudoers rule is installed.
    func refreshPasswordlessStatus() {
        // Consult the same eligibility rule before probing and before
        // publishing. Only the sudoers read belongs on the utility queue.
        func eligibleGeneration() -> Int? {
            isTerminating || clamshellRestorePending ? nil : clamshellOperationGeneration
        }
        guard let requested = eligibleGeneration() else { return }
        DispatchQueue.global(qos: .utility).async {
            let installed = Sudoers.isConfigured()
            DispatchQueue.main.async {
                if eligibleGeneration() == requested {
                    self.passwordlessClamshell = installed
                }
            }
        }
    }

    /// Clearing permissions, or an uninstall that stopped, restored normal
    /// sleep directly and left this app running. Discard the old session state
    /// without asking for the rule again: a rule that is still installed rearms
    /// the current session, and a removed one is requested by the next session.
    func resumeAfterSystemTeardown() {
        let restorePending = clamshellRestorePending
        if !restorePending { clamshellOperationGeneration &+= 1 }
        // An installation prompt may already be open. Its existing reply can
        // finish setup without showing a second authorization request.
        clamshellEnablePending = false
        lidSleepGeneration &+= 1
        lidSleepAttemptsRemaining = 0
        clamshellActive = false
        passwordlessClamshell = false
        let generation = clamshellOperationGeneration
        let checksSleep = UserDefaults.standard.bool(forKey: DefaultsKey.sleepDisabledFlag)
        DispatchQueue.global(qos: .utility).async {
            func confirmedSleep() -> Bool {
                guard checksSleep else { return false }
                let status = Shell.run("/usr/bin/pmset", ["-g"])
                guard status.status == 0 else { return false }
                return !SudoersSupport.sleepDisabled(inPmsetOutput: status.output)
            }
            let clearMarker = confirmedSleep()
            let configured = !restorePending && Sudoers.isConfigured()
            DispatchQueue.main.async {
                guard !self.isTerminating, self.clamshellOperationGeneration == generation else { return }
                if clearMarker { UserDefaults.standard.set(false, forKey: DefaultsKey.sleepDisabledFlag) }
                // A prior restore can still finish with an authorized off. Its
                // reply rearms this session in order after that operation.
                guard !restorePending, !self.clamshellRestorePending else { return }
                self.passwordlessClamshell = configured
                if configured, self.clamshellPreferred, AppFeature.keepAwake.isAvailable {
                    self.enableClamshell()
                }
            }
        }
    }

    // MARK: - Session

    func toggle() {
        if isActive {
            // A session can outlive its last real match while waiting for power.
            // In that case the next connection is a new activation.
            automationSuppressedUntilConditionsClear = automationConditionsHold()
            deactivate(reason: .manual)
        } else {
            startLastPick()
        }
    }

    /// Keep Awake leaving the hub ends any running session; everything else
    /// (saved duration, tint, shortcut setting) stays for its return.
    func syncWithFeatures() {
        guard AppFeature.keepAwake.isAvailable else {
            launchActivationPending = false
            stopAutomationMonitoring()
            if isActive {
                deactivate(reason: .manual)
            } else {
                // Launch recovery may still be waiting to restore a saved session.
                UserDefaults.standard.removeObject(forKey: DefaultsKey.keepAwakeSessionEnd)
            }
            return
        }
        syncWithPreferences()
    }

    func syncWithPreferences() {
        guard !isTerminating else { return }
        syncAutomationMonitoring()
        if isActive, !sessionPausedForScreenLock, !applyAssertions() { return }
        syncMouseJiggleTimer()
    }

    /// Called by automation controls so a deliberate preference change can
    /// resume evaluation after a manually stopped automatic session.
    func automationPreferencesDidChange() {
        automationSuppressedUntilConditionsClear = false
        syncWithPreferences()
    }

    /// `minutes <= 0` activates indefinitely.
    func activate(minutes: Int, trigger: SessionTrigger = .manual) {
        automationSuppressedUntilConditionsClear = false
        let minutes = Defaults.sanitizedDefaultDuration(minutes)
        let end = minutes > 0 ? Date().addingTimeInterval(TimeInterval(minutes) * 60) : nil
        activate(end: end, trigger: trigger, minutes: minutes)
        guard isActive else { return }
        // Every entry point records the pick, so each switch restarts the same session.
        UserDefaults.standard.set(minutes, forKey: DefaultsKey.defaultDuration)
        UserDefaults.standard.set(false, forKey: DefaultsKey.keepAwakeSwitchUsesUntil)
    }

    func activate(until date: Date) {
        guard date > Date() else { return }
        automationSuppressedUntilConditionsClear = false
        activate(end: date, trigger: .manual)
        guard isActive else { return }
        UserDefaults.standard.set(true, forKey: DefaultsKey.keepAwakeSwitchUsesUntil)
        UserDefaults.standard.set(date.timeIntervalSinceReferenceDate, forKey: DefaultsKey.keepAwakeUntilTime)
    }

    /// Restarts the last pick: the saved end time while it is still ahead,
    /// otherwise the saved duration. A passed end time never rolls to
    /// tomorrow here, which would silently start a session of almost a day.
    func startLastPick() {
        let defaults = UserDefaults.standard
        let end = Date(timeIntervalSinceReferenceDate: defaults.double(forKey: DefaultsKey.keepAwakeUntilTime))
        if defaults.bool(forKey: DefaultsKey.keepAwakeSwitchUsesUntil), end > Date() {
            activate(until: end)
        } else {
            activate(minutes: Defaults.sanitizedDefaultDuration(defaults.integer(forKey: DefaultsKey.defaultDuration)))
        }
    }

    private func activate(end: Date?, trigger: SessionTrigger, minutes: Int? = nil,
                          assertionFailureReason: EndReason = .manual, battery: BatteryInfo? = nil) {
        guard !isTerminating, AppFeature.keepAwake.isAvailable else { return }
        clearPowerDisconnectGrace()
        lidSleepGeneration &+= 1
        lidSleepAttemptsRemaining = 0
        endTimer?.invalidate()
        endTimer = nil
        syncScreenLockMonitoring()
        sessionPausedForScreenLock = screenLocked
            && UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakePauseWhenLocked)
        guard sessionPausedForScreenLock || applyAssertions(orEndWith: assertionFailureReason,
                                                            automationMatched: trigger == .automation ? true : nil)
        else { return }
        sessionTrigger = trigger
        sessionMinutes = minutes
        let initialBattery: BatteryInfo?
        switch trigger {
        case .automation:
            initialBattery = battery
        case .launch, .manual:
            let monitor = end == nil && currentEnabledAutomationConditions().contains(.power)
            initialBattery = batterySnapshot(powerEnabled: monitor)
            lastExternalPowerConnected = monitor && initialBattery?.isOnExternalPower == true
            activeAutomationConditions = lastExternalPowerConnected ? [.power] : []
        }
        sessionSawPower = activeAutomationConditions.contains(.power)
        isActive = true
        endDate = end
        if let end { scheduleEnd(at: end) }
        if trigger == .manual {
            saveManualSession()
        } else {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.keepAwakeSessionEnd)
        }
        if !sessionPausedForScreenLock { startBatteryWatch(battery: initialBattery) }
        guard isActive else { return }
        syncMouseJiggleTimer()
        if clamshellPreferred, !sessionPausedForScreenLock {
            applyClamshellPreference()
        }
    }

    func activateOnLaunchIfNeeded() {
        guard launchActivationPending, !isTerminating else { return }
        launchActivationPending = false
        guard !isActive else { return }
        let defaults = UserDefaults.standard
        guard AppFeature.keepAwake.isAvailable else {
            defaults.removeObject(forKey: DefaultsKey.keepAwakeSessionEnd)
            return
        }
        guard !restoreSessionIfNeeded(), defaults.bool(forKey: DefaultsKey.keepAwakeAutoStart) else { return }
        activate(minutes: defaults.integer(forKey: DefaultsKey.defaultDuration), trigger: .launch)
    }

    private func saveManualSession() {
        // The default duration can change while this preset or end time is running.
        let end = endDate?.timeIntervalSinceReferenceDate ?? 0.0
        var record: [String: Any] = ["end": end]
        if let sessionMinutes { record["minutes"] = sessionMinutes }
        UserDefaults.standard.set(record, forKey: DefaultsKey.keepAwakeSessionEnd)
    }

    /// Picks up the manual session that was running when the app last quit,
    /// restarted or crashed. A timed one resumes with the time it has left;
    /// one whose end passed while the app was closed stays ended.
    private func restoreSessionIfNeeded() -> Bool {
        let store = UserDefaults.standard
        let key = DefaultsKey.keepAwakeSessionEnd
        guard let value = store.object(forKey: key) else { return false }
        if let fields = value as? [String: Any], let seconds = fields["end"] as? Double {
            if seconds == 0 {
                activate(end: nil, trigger: .manual, minutes: 0)
                return true
            }
            if seconds > Date.timeIntervalSinceReferenceDate,
               seconds <= Date.distantFuture.timeIntervalSinceReferenceDate {
                activate(end: Date(timeIntervalSinceReferenceDate: seconds),
                         trigger: .manual, minutes: fields["minutes"] as? Int)
                return true
            }
        }
        store.removeObject(forKey: key)
        return false
    }

    func extend(minutes: Int) {
        guard isActive, let current = endDate else { return }
        let newEnd = max(current, Date()).addingTimeInterval(TimeInterval(minutes) * 60)
        endDate = newEnd
        scheduleEnd(at: newEnd)
        if sessionTrigger == .manual {
            saveManualSession()
        }
    }

    func deactivate(reason: EndReason) {
        // A stop during asynchronous recovery takes precedence over start-at-launch.
        launchActivationPending = false
        let hadSession = isActive
        clearPowerDisconnectGrace()
        if reason == .quit {
            isTerminating = true
            clamshellSetupID = nil
            clamshellSetupInProgress = false
            stopAutomationMonitoring()
        }
        endTimer?.invalidate()
        endTimer = nil
        endDate = nil
        // Quitting keeps the record so the next launch resumes the session;
        // every other end, the user's own included, is final.
        if reason != .quit {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.keepAwakeSessionEnd)
        }
        releaseAssertions()
        sessionTrigger = nil
        sessionMinutes = nil
        activeAutomationConditions.removeAll()
        isActive = false
        sessionPausedForScreenLock = false
        stopBatteryWatch()
        stopMouseJiggleTimer()
        // An enable can still be on the serialized native queue even though
        // its main-thread reply has not marked the session active yet.
        switch (reason, clamshellNeedsRestore) {
        case (_, true):
            disableClamshell(synchronous: reason == .quit)
        case (.quit, false) where lidSleepAttemptsRemaining > 0:
            sleepIfLidAlreadyClosed(attemptsLeft: lidSleepAttemptsRemaining, synchronous: true)
        default: break
        }
        guard hadSession else { return }
        switch reason {
        case .timer, .battery: onSessionEnded?(reason)
        case .manual, .quit: break
        }
    }

    // MARK: - Automatic sessions

    private func syncAutomationMonitoring() {
        let available = AppFeature.keepAwake.isAvailable
        let selectedApps = Defaults.sanitizedBundleIdentifierList(
            UserDefaults.standard.stringArray(forKey: DefaultsKey.keepAwakeRunningAppBundleIDs) ?? [])
        if runningAppBundleIDs != selectedApps { runningAppBundleIDs = selectedApps }
        syncScreenLockMonitoring()
        let rules: Set<KeepAwakeAutomationCondition> = available ? currentEnabledAutomationConditions() : []
        setScreenMonitoringEnabled(rules.contains(.externalDisplay))
        setPowerMonitoringEnabled(rules.contains(.power))
        setRunningAppsMonitoringEnabled(rules.contains(.runningApps))
        evaluateAutomation()
    }

    private func syncScreenLockMonitoring() {
        let enabled = AppFeature.keepAwake.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakePauseWhenLocked)
        let center = DistributedNotificationCenter.default()

        guard enabled == screenLockObservers.isEmpty else { return }
        if enabled {
            let events = [(Self.screenLockNotification, true), (Self.screenUnlockNotification, false)]
            screenLockObservers = events.map { name, locked in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.screenLockStateDidChange(locked: locked)
                }
            }
            screenLocked = KeepAwakeAutomationSupport.isScreenLocked(
                sessionDictionary: CGSessionCopyCurrentDictionary() as? [String: Any])
        } else {
            for observer in screenLockObservers { center.removeObserver(observer) }
            screenLockObservers.removeAll()
            screenLocked = false
        }
        syncSessionWithScreenLock()
    }

    private func screenLockStateDidChange(locked: Bool) {
        guard screenLocked != locked else { return }
        screenLocked = locked
        syncSessionWithScreenLock()
        evaluateAutomation()
    }

    private func syncSessionWithScreenLock() {
        // Pause immediately. The next evaluation decides whether to resume
        // before reacquiring assertions or enabling closed-lid mode.
        guard isActive, !sessionPausedForScreenLock, screenLocked,
              UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakePauseWhenLocked) else { return }
        sessionPausedForScreenLock = true
        releaseAssertions()
        if clamshellNeedsRestore { disableClamshell(synchronous: false) }
        stopBatteryWatch()
        stopMouseJiggleTimer()
    }

    private func setScreenMonitoringEnabled(_ enabled: Bool) {
        if enabled {
            guard screenParametersObserver == nil else { return }
            screenParametersObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.scheduleAutomationEvaluation(after: 0.35)
            }
        } else if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
            lastExternalDisplayConnected = nil
        }
    }

    private func setPowerMonitoringEnabled(_ enabled: Bool) {
        func powerChanged(_ context: UnsafeMutableRawPointer?) {
            guard let context else { return }
            let owner = Unmanaged<KeepAwakeManager>.fromOpaque(context).takeUnretainedValue()
            // With a grace period, even a brief reconnect resets the deadline.
            guard owner.powerDisconnectDelay > 0 else {
                owner.scheduleAutomationEvaluation(after: 0.1)
                return
            }
            owner.evaluateAutomation()
        }

        switch (enabled, powerSourceRunLoopSource) {
        case (true, nil):
            let context = Unmanaged.passUnretained(self).toOpaque()
            guard let source = IOPSNotificationCreateRunLoopSource(powerChanged, context)?.takeRetainedValue()
            else { return }
            powerSourceRunLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        case (false, let source?):
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerSourceRunLoopSource = nil
        default:
            break
        }
    }

    private func setRunningAppsMonitoringEnabled(_ enabled: Bool) {
        if enabled {
            guard runningAppsObservation == nil else { return }
            // The running-apps list rather than launch and terminate
            // notifications: macOS posts neither for some background helper
            // apps nested in another app's bundle, while the list still gains
            // and loses them (#1468).
            runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.scheduleAutomationEvaluation(after: 0.1)
                }
            }
        } else {
            runningAppsObservation?.invalidate()
            runningAppsObservation = nil
        }
    }

    private func scheduleAutomationEvaluation(after delay: TimeInterval) {
        automationEvaluationWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.automationEvaluationWorkItem = nil
            self?.evaluateAutomation()
        }
        automationEvaluationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func stopAutomationMonitoring() {
        automationEvaluationWorkItem?.cancel()
        automationEvaluationWorkItem = nil
        setScreenMonitoringEnabled(false)
        setPowerMonitoringEnabled(false)
        setRunningAppsMonitoringEnabled(false)
        let center = DistributedNotificationCenter.default()
        for observer in screenLockObservers { center.removeObserver(observer) }
        screenLockObservers.removeAll()
        screenLocked = false
        sessionPausedForScreenLock = false
        activeAutomationConditions.removeAll()
    }

    private func evaluateAutomation() {
        guard recoveryCompleted, !isTerminating else { return }
        let paused = screenLocked && UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakePauseWhenLocked)
        let resuming = sessionPausedForScreenLock && !paused
        if resuming {
            sessionPausedForScreenLock = false
            if let endDate, endDate <= Date() {
                // The handoff already checks the rules and battery together.
                if !continueAutomaticallyAfterTimerIfNeeded() { deactivate(reason: .timer) }
                return
            }
        }
        let enabled = currentEnabledAutomationConditions()
        let powerEnabled = enabled.contains(.power)
        let battery = powerEnabled || resuming ? batterySnapshot(powerEnabled: powerEnabled) : nil
        let matches = currentMatchingAutomationConditions(enabled: enabled, battery: battery)
        let requireAll = automationRequiresAllConditions()
        let satisfied = KeepAwakeAutomationSupport.conditionsSatisfied(
            matching: matches, enabled: enabled, requireAll: requireAll)

        if automationSuppressedUntilConditionsClear {
            if !satisfied {
                automationSuppressedUntilConditionsClear = false
            }
            if sessionTrigger == .automation {
                deactivate(reason: .manual)
            }
            return
        }

        let available = AppFeature.keepAwake.isAvailable
        // Only a running session can borrow the power match during grace.
        // Manual timers never follow the unplug edge.
        let automatic = isActive && sessionTrigger == .automation
        if powerEnabled {
            if isActive && matches.contains(.power) { sessionSawPower = true }
        } else if sessionSawPower {
            sessionSawPower = false
            if powerDisconnectEvaluation != nil { clearPowerDisconnectGrace() }
            activeAutomationConditions.remove(.power)
        }

        let tracksDisconnect = KeepAwakeAutomationSupport.powerRuleFollowsSession(
            sessionActive: isActive, automatic: automatic, openEnded: endDate == nil,
            sawPower: sessionSawPower, powerRuleEnabled: powerEnabled)
        var effective = matches
        if available && (automatic || tracksDisconnect) {
            effective = activeAutomationMatches(matches, enabled: enabled)
        }

        // Record the transition even while locked, but postpone its effects.
        guard !paused else {
            waitingForPower = false
            return
        }
        let pending = powerDisconnectEvaluation != nil
        if (resuming || pending) && batteryProtectionPercent(for: battery) != nil {
            deactivate(reason: .battery)
            return
        }
        let canEnd = automatic || (tracksDisconnect && !effective.contains(.power))
        switch KeepAwakeAutomationSupport.action(
            featureAvailable: available, matchingConditions: effective,
            enabledConditions: enabled, requireAll: requireAll,
            sessionActive: isActive, automaticSessionActive: canEnd) {
        case .activate:
            let sample = powerEnabled ? battery : batterySnapshot()
            guard batteryProtectionPercent(for: sample) == nil else { return }
            activeAutomationConditions = matches
            activate(end: nil, trigger: .automation, battery: sample)
        case .deactivate:
            deactivate(reason: .manual)
        case .none:
            waitingForPower = pending && !satisfied
            guard resuming else { return }
            startBatteryWatch(battery: battery)
            guard isActive && applyAssertions(automationMatched: satisfied) else { return }
            syncMouseJiggleTimer()
            if clamshellPreferred { applyClamshellPreference() }
        }
    }

    private var powerDisconnectDelay: Int {
        Defaults.sanitizedKeepAwakePowerDisconnectDelay(
            UserDefaults.standard.integer(forKey: DefaultsKey.keepAwakePowerDisconnectDelay)
        )
    }

    private func activeAutomationMatches(_ matches: Set<KeepAwakeAutomationCondition>,
                                         enabled: Set<KeepAwakeAutomationCondition>)
        -> Set<KeepAwakeAutomationCondition> {
        let deadline = powerDisconnectGrace.deadline(
            powerEnabled: enabled.contains(.power),
            wasOnPower: activeAutomationConditions.contains(.power),
            onPower: matches.contains(.power),
            delaySeconds: powerDisconnectDelay
        )
        activeAutomationConditions = matches
        guard let deadline else {
            powerDisconnectEvaluation?.task.cancel()
            powerDisconnectEvaluation = nil
            return matches
        }
        if powerDisconnectEvaluation?.deadline != deadline {
            powerDisconnectEvaluation?.task.cancel()
            let evaluation = Task { @MainActor [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                if !Task.isCancelled { self?.evaluateAutomation() }
            }
            powerDisconnectEvaluation = (deadline, evaluation)
        }
        return matches.union([.power])
    }

    private func clearPowerDisconnectGrace() {
        waitingForPower = false
        powerDisconnectGrace = KeepAwakePowerDisconnectGrace()
        powerDisconnectEvaluation?.task.cancel()
        powerDisconnectEvaluation = nil
    }

    private func automationRequiresAllConditions() -> Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeAutomationRequireAll)
    }

    private func currentEnabledAutomationConditions() -> Set<KeepAwakeAutomationCondition> {
        KeepAwakeAutomationSupport.enabledConditions(
            externalDisplayEnabled: UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeExternalDisplay),
            powerEnabled: UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeConnectedToPower),
            runningAppsEnabled: UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeRunningApps),
            hasSelectedApps: !runningAppBundleIDs.isEmpty
        )
    }

    /// Whether the automation currently asks for a session, in either match
    /// mode. Every caller that used to read "any condition matches" has to ask
    /// this instead: under All, a session that stops being wanted still has a
    /// non-empty matching set (issue #1587).
    private func automationConditionsHold() -> Bool {
        let enabled = currentEnabledAutomationConditions()
        let battery = enabled.contains(.power) ? batterySnapshot(powerEnabled: true) : nil
        let matches = currentMatchingAutomationConditions(enabled: enabled, battery: battery)
        return KeepAwakeAutomationSupport.conditionsSatisfied(
            matching: matches,
            enabled: enabled,
            requireAll: automationRequiresAllConditions())
    }

    private func currentMatchingAutomationConditions(enabled: Set<KeepAwakeAutomationCondition>,
                                                     battery: BatteryInfo?)
        -> Set<KeepAwakeAutomationCondition> {
        var result: Set<KeepAwakeAutomationCondition> = []
        // Missing samples may maintain an indefinite session or suppression,
        // but cannot start a new session or extend a timed one.
        let keepLast = automationSuppressedUntilConditionsClear || (isActive && endDate == nil)
        switch (enabled.contains(.power), battery?.isOnBattery, battery?.isOnExternalPower) {
        case (false, _, _), (_, true, _): lastExternalPowerConnected = false
        case (_, _, true): lastExternalPowerConnected = true
        default: if !keepLast { lastExternalPowerConnected = false }
        }
        if lastExternalPowerConnected { result.insert(.power) }

        if enabled.contains(.externalDisplay) {
            lastExternalDisplayConnected = Self.hasExternalDisplay() ?? lastExternalDisplayConnected
            if lastExternalDisplayConnected == true { result.insert(.externalDisplay) }
        }
        if enabled.contains(.runningApps), !runningAppBundleIDs.isEmpty {
            let running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
            if KeepAwakeAutomationSupport.selectedAppsAreRunning(
                selectedBundleIDs: runningAppBundleIDs, runningBundleIDs: running) {
                result.insert(.runningApps)
            }
        }
        return result
    }

    private static func hasExternalDisplay() -> Bool? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
        guard count > 0 else { return false }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        let builtInFlags = displays.prefix(Int(count)).map { CGDisplayIsBuiltin($0) != 0 }
        return KeepAwakeAutomationSupport.hasExternalDisplay(builtInFlags: builtInFlags)
    }

    private func continueAutomaticallyAfterTimerIfNeeded() -> Bool {
        // Carry the same power sample through protection, matching and activation.
        func candidate() -> (Set<KeepAwakeAutomationCondition>, BatteryInfo?)? {
            switch sessionTrigger {
            case .manual, .launch: break
            default: return nil
            }
            guard AppFeature.keepAwake.isAvailable, !automationSuppressedUntilConditionsClear else { return nil }
            let rules = currentEnabledAutomationConditions()
            let sample = batterySnapshot(powerEnabled: rules.contains(.power))
            guard batteryProtectionPercent(for: sample) == nil else { return nil }
            return (rules, sample)
        }

        guard let (enabled, battery) = candidate() else { return false }
        let matches = currentMatchingAutomationConditions(enabled: enabled, battery: battery)
        // Apply the full match mode even on handoff (issue #1587).
        guard KeepAwakeAutomationSupport.conditionsSatisfied(
                matching: matches,
                enabled: enabled,
                requireAll: automationRequiresAllConditions()) else { return false }

        activeAutomationConditions = matches
        // Activation owns teardown on assertion failure. The timer must not end it twice.
        activate(end: nil, trigger: .automation, assertionFailureReason: .timer, battery: battery)
        return true
    }

    private func scheduleEnd(at date: Date) {
        endTimer?.invalidate()
        let t = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            if !self.continueAutomaticallyAfterTimerIfNeeded() {
                self.deactivate(reason: .timer)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        endTimer = t
    }

    // MARK: - IOKit assertions

    private func applyAssertions(orEndWith reason: EndReason = .manual, automationMatched: Bool? = nil) -> Bool {
        func acquire(display: Bool) -> IOPMAssertionID? {
            let kind = display ? "PreventUserIdleDisplaySleep" : "PreventUserIdleSystemSleep"
            let label = display ? "Orbit Utilities: keep the display on" : "Orbit Utilities: keep the Mac awake"
            var token = IOPMAssertionID(0)
            let status = IOPMAssertionCreateWithName(kind as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                     label as CFString, &token)
            if status == kIOReturnSuccess { return token }
            if display {
                Self.log.error("Could not keep the display awake (IOKit status \(status)).")
            } else {
                Self.log.error("Could not keep the Mac awake (IOKit status \(status)).")
            }
            return nil
        }

        if !hasSystemAssertion, let token = acquire(display: false) {
            systemAssertion = token
            hasSystemAssertion = true
        }
        let allowDisplaySleep = UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeAllowDisplaySleep)
        switch (allowDisplaySleep, hasDisplayAssertion) {
        case (true, true):
            IOPMAssertionRelease(displayAssertion)
            hasDisplayAssertion = false
        case (false, false) where hasSystemAssertion:
            if let token = acquire(display: true) {
                displayAssertion = token
                hasDisplayAssertion = true
            }
        default: break
        }
        guard hasSystemAssertion, allowDisplaySleep || hasDisplayAssertion else {
            // Ending the session writes preferences and schedules another automation evaluation.
            // A second power reading here could undo suppression and retry immediately.
            automationSuppressedUntilConditionsClear = automationMatched ?? automationConditionsHold()
            deactivate(reason: reason)
            return false
        }
        return true
    }

    private func releaseAssertions() {
        if hasSystemAssertion {
            IOPMAssertionRelease(systemAssertion)
            hasSystemAssertion = false
        }
        if hasDisplayAssertion {
            IOPMAssertionRelease(displayAssertion)
            hasDisplayAssertion = false
        }
    }

    // MARK: - Closed lid (pmset disablesleep)

    private var clamshellNeedsRestore: Bool {
        clamshellActive || clamshellEnablePending || clamshellRestorePending
            || UserDefaults.standard.bool(forKey: DefaultsKey.sleepDisabledFlag)
    }

    private func applyClamshellPreference() {
        guard !isTerminating, !clamshellRestorePending else { return }
        // A fresh user-driven attempt (toggle on, or a new session) gets one
        // automatic setup retry again.
        clamshellSetupRetried = false
        if passwordlessClamshell {
            if isActive, !sessionPausedForScreenLock {
                enableClamshell()
            }
        } else {
            prepareClamshellPreference()
        }
    }

    private func prepareClamshellPreference() {
        guard !isTerminating, !clamshellRestorePending,
              clamshellPreferred, !clamshellSetupInProgress else { return }
        let requestID = UUID()
        clamshellSetupID = requestID
        clamshellSetupInProgress = true
        clamshellSetupFailed = false

        func proceed(_ ready: Bool) {
            guard !self.isTerminating, self.clamshellSetupID == requestID else { return }
            if ready { return self.finishClamshellSetup(ok: true, requestID: requestID) }
            Sudoers.install { installed in
                DispatchQueue.main.async { self.finishClamshellSetup(ok: installed, requestID: requestID) }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let ready = Sudoers.isConfigured()
            DispatchQueue.main.async { proceed(ready) }
        }
    }

    private func finishClamshellSetup(ok: Bool, requestID: UUID) {
        guard !isTerminating, clamshellSetupID == requestID else { return }
        clamshellSetupID = nil
        clamshellSetupInProgress = false
        passwordlessClamshell = ok

        guard ok else {
            markClamshellSetupFailed()
            return
        }

        if isActive, clamshellPreferred, !sessionPausedForScreenLock {
            enableClamshell()
        }
    }

    /// Turns the preference back off and surfaces the error, ending any retry
    /// loop. Setting `clamshellPreferred` false runs its `didSet`, which clears
    /// the in-progress/failed flags, so the failure flag is raised afterwards.
    private func markClamshellSetupFailed() {
        clamshellSetupInProgress = false
        guard clamshellPreferred else { return }
        clamshellPreferred = false
        clamshellSetupFailed = true
    }

    private func enableClamshell() {
        guard !isTerminating, isActive, clamshellPreferred, !sessionPausedForScreenLock,
              !clamshellActive, !clamshellEnablePending, !clamshellRestorePending else { return }
        clamshellOperationGeneration &+= 1
        let generation = clamshellOperationGeneration
        clamshellEnablePending = true
        // Persist before submitting the write: quitting or crashing before
        // its reply must not leave an unrecorded system-wide sleep override.
        UserDefaults.standard.set(true, forKey: DefaultsKey.sleepDisabledFlag)
        Sudoers.pmsetDisableSleep(true) { ok in
            DispatchQueue.main.async {
                guard !self.isTerminating, self.clamshellOperationGeneration == generation else { return }
                self.clamshellEnablePending = false
                self.passwordlessClamshell = ok
                let wanted = self.isActive && self.clamshellPreferred && !self.sessionPausedForScreenLock
                switch (ok, wanted) {
                case (true, true): self.clamshellActive = true
                case (true, false): self.disableClamshell(synchronous: false)
                case (false, false): break
                case (false, true):
                    guard !self.clamshellSetupRetried else {
                        self.markClamshellSetupFailed()
                        return
                    }
                    self.clamshellSetupRetried = true
                    self.prepareClamshellPreference()
                }
            }
        }
    }

    private func disableClamshell(synchronous: Bool) {
        // A new session waits for an outstanding restore, including its
        // authorization fallback, so an old off cannot overwrite a new on.
        guard synchronous || !clamshellRestorePending else { return }
        clamshellSetupID = nil
        clamshellSetupInProgress = false
        clamshellOperationGeneration &+= 1
        let generation = clamshellOperationGeneration
        lidSleepGeneration &+= 1
        lidSleepAttemptsRemaining = 0
        clamshellActive = false
        clamshellEnablePending = false
        clamshellRestorePending = true
        if synchronous {
            finishClamshellRestore(ok: Sudoers.pmsetDisableSleep(false), usedPasswordless: true,
                                   generation: generation, synchronous: true)
            return
        }

        let current = { !self.isTerminating && self.clamshellOperationGeneration == generation }
        let complete: (Bool, Bool) -> Void = { restored, passwordless in
            guard current() else { return }
            self.finishClamshellRestore(ok: restored, usedPasswordless: passwordless,
                                        generation: generation, synchronous: false)
        }
        Sudoers.pmsetDisableSleep(false) { restored in
            DispatchQueue.main.async {
                guard current() else { return }
                if restored { return complete(true, true) }
                Sudoers.restoreSleepWithAuthorization(
                    prompt: L10n.shared.s.adminPromptClamshellOff, shouldProceed: current
                ) { result in
                    DispatchQueue.main.async { complete(result, false) }
                }
            }
        }
    }

    private func finishClamshellRestore(ok: Bool, usedPasswordless: Bool,
                                        generation: Int, synchronous: Bool) {
        // A failed attempt finishes the operation but leaves recovery armed.
        // A stale reply must not even finish a newer operation.
        func recordRestore() -> Bool {
            guard generation == clamshellOperationGeneration else { return false }
            clamshellRestorePending = false
            if !usedPasswordless { passwordlessClamshell = false }
            guard ok else { return false }
            UserDefaults.standard.set(false, forKey: DefaultsKey.sleepDisabledFlag)
            return true
        }

        // Read the current session only after the override has been cleared.
        guard recordRestore() else { return }
        let resume = !isTerminating && isActive && clamshellPreferred && !sessionPausedForScreenLock
        if resume {
            enableClamshell()
        } else {
            sleepIfLidAlreadyClosed(synchronous: synchronous)
        }
    }

    /// Clearing `disablesleep` only clears a kernel flag. macOS evaluates the
    /// lid when it opens or closes, so a lid that shut during the session is
    /// never looked at again and the Mac stays awake until the battery runs
    /// out (#1729). Request the sleep that closing the lid would have caused.
    /// `pmset` returns before powerd has handed the cleared flag to the
    /// kernel, which refuses sleep until it has, so a refusal is retried.
    private func sleepIfLidAlreadyClosed(attemptsLeft: Int = 10, synchronous: Bool = false,
                                          generation: Int? = nil) {
        let generation = generation ?? lidSleepGeneration
        guard generation == lidSleepGeneration else { return }
        lidSleepAttemptsRemaining = 0
        guard !isActive || sessionPausedForScreenLock, !clamshellActive else { return }
        guard BrightnessService.lidClosed() == true, Self.lidSleepIsAllowed() else { return }
        let rootDomain = IOPMFindPowerManagement(kIOMainPortDefault)
        guard rootDomain != 0 else { return }
        let result = IOPMSleepSystem(rootDomain)
        IOServiceClose(rootDomain)
        guard result != kIOReturnSuccess, attemptsLeft > 1 else { return }
        let remaining = attemptsLeft - 1
        let retry = { [weak self] in
            guard let self, synchronous || !self.isTerminating else { return }
            self.sleepIfLidAlreadyClosed(attemptsLeft: remaining, synchronous: synchronous, generation: generation)
        }
        if synchronous {
            Thread.sleep(forTimeInterval: 0.5)
            retry()
        } else {
            lidSleepAttemptsRemaining = remaining
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: retry)
        }
    }

    private static func lidSleepIsAllowed() -> Bool {
        // Consume the returned reference even if IOKit reports a failed copy.
        func liveAssertions() -> [AnyHashable: [[String: Any]]]? {
            var snapshot: Unmanaged<CFDictionary>?
            let status = IOPMCopyAssertionsByProcess(&snapshot)
            let dictionary = snapshot?.takeRetainedValue()
            guard status == kIOReturnSuccess else { return nil }
            return dictionary as? [AnyHashable: [[String: Any]]]
        }

        let domain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard domain != 0 else { return false }
        defer { IOObjectRelease(domain) }

        // Hot-plug assertions can change without a new published lid policy.
        let policy = IORegistryEntryCreateCFProperty(
            domain, kAppleClamshellCausesSleepKey as CFString, kCFAllocatorDefault, 0)
        guard let allowed = policy?.takeRetainedValue() as? Bool, allowed,
              let processes = liveAssertions() else { return false }
        let display = hasExternalDisplay()
        let onAC = SystemInfo.batterySnapshot().map { !$0.isOnBattery }
        return KeepAwakeAutomationSupport.lidSleepIsAllowed(
            systemAllowsSleep: allowed, externalDisplayConnected: display,
            connectedToPower: onAC, assertions: Array(processes.values.joined()))
    }

    /// If the app died unexpectedly while sleep was disabled, restores normal
    /// behavior on the next launch.
    func recoverIfNeeded(completion: (() -> Void)? = nil) {
        guard !isTerminating else { return }
        recoverDimmedDisplayIfNeeded()
        guard UserDefaults.standard.bool(forKey: DefaultsKey.sleepDisabledFlag) else {
            finishRecovery(completion)
            return
        }
        // A manual session may start while launch recovery is asking for
        // authorization. Its enable must wait until that older off is done.
        clamshellSetupID = nil
        clamshellSetupInProgress = false
        clamshellOperationGeneration &+= 1
        let generation = clamshellOperationGeneration
        clamshellRestorePending = true
        let finish: (Bool) -> Void = { ok in
            guard !self.isTerminating, self.clamshellOperationGeneration == generation else { return }
            self.clamshellRestorePending = false
            if ok { UserDefaults.standard.set(false, forKey: DefaultsKey.sleepDisabledFlag) }
            self.finishRecovery(completion)
            if ok, self.isActive, self.clamshellPreferred, !self.sessionPausedForScreenLock {
                self.enableClamshell()
            }
        }
        DispatchQueue.global(qos: .utility).async {
            let report = Shell.run("/usr/bin/pmset", ["-g"])
            let alreadyRestored = report.status == 0 && !SudoersSupport.sleepDisabled(inPmsetOutput: report.output)
            let restored = alreadyRestored || Sudoers.pmsetDisableSleep(false)
            DispatchQueue.main.async {
                if restored { return finish(true) }
                let current = { !self.isTerminating && self.clamshellOperationGeneration == generation }
                guard current() else { return }
                Sudoers.restoreSleepWithAuthorization(
                    prompt: L10n.shared.s.adminPromptRecover, shouldProceed: current
                ) { ok in
                    DispatchQueue.main.async { finish(ok) }
                }
            }
        }
    }

    private func finishRecovery(_ completion: (() -> Void)?) {
        guard !isTerminating else { return }
        recoveryCompleted = true
        completion?()
        syncWithPreferences()
    }

    /// A crash or force quit while the lid was closed can leave the built-in
    /// panel dimmed with nothing left running to bring it back. Closed-lid
    /// sleep already recovers its own override the same way: the intent is
    /// written down before acting, and undone on the next launch.
    private func recoverDimmedDisplayIfNeeded() {
        guard let saved = UserDefaults.standard.object(forKey: DefaultsKey.dimmedDisplaySavedBrightness) as? Double
        else { return }
        // Set before attempting, not just on failure: if the write does not
        // report success until later, `syncLidDimmingObserver` still has to
        // see this as owed right away to arm the lid observer for a retry.
        savedDisplayBrightness = saved
        applyDimmingAction(.restore(saved))
        syncLidDimmingObserver()
    }

    // MARK: - Closed-lid screen dimming

    /// Runs whenever the closed-lid mode or the dimming preference changes.
    /// An `IOPMrootDomain` general-interest notification is cheaper than
    /// polling and is already how `BrightnessService` watches the lid for
    /// its own deferred-restoration case; this registers its own interest
    /// independently since the two features dim different things for
    /// different reasons. A restore still owed keeps the observer armed past
    /// the mode ending, the same way `BrightnessService`'s own deferred
    /// display restoration outlives whatever asked for it.
    private func syncLidDimmingObserver() {
        let armed = clamshellActive && dimScreenOnLidClose
        if !armed {
            applyDimmingAction(LidDimmingSupport.restoring(saved: savedDisplayBrightness))
        }
        switch (armed || savedDisplayBrightness != nil, lidDimmingNotificationPort) {
        case (false, let existing):
            if lidDimmingNotification != 0 { IOObjectRelease(lidDimmingNotification) }
            lidDimmingNotification = 0
            if let existing { IONotificationPortDestroy(existing) }
            lidDimmingNotificationPort = nil
            lidClosedForDimming = nil
            return
        case (true, .some): return
        case (true, nil): break
        }

        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return }
        defer { IOObjectRelease(root) }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        let result = IOServiceAddInterestNotification(
            port, root, kIOGeneralInterest, { context, _, _, _ in
                guard let context else { return }
                let manager = Unmanaged<KeepAwakeManager>.fromOpaque(context).takeUnretainedValue()
                DispatchQueue.main.async { [weak manager] in manager?.lidStateMayHaveChangedForDimming() }
            }, Unmanaged.passUnretained(self).toOpaque(), &lidDimmingNotification)
        guard result == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            return
        }
        lidDimmingNotificationPort = port
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        lidClosedForDimming = BrightnessService.lidClosed()
        // The option can be enabled from an external display while the lid is
        // already shut. No transition follows registration in that case.
        if armed, lidClosedForDimming == true, savedDisplayBrightness == nil {
            applyDimmingAction(LidDimmingSupport.lidClosed(
                currentBrightness: LidDisplayDimmer.currentBrightness()))
        }
    }

    /// General interest fires on far more than lid transitions, so the
    /// current state is compared against what was last seen rather than
    /// assumed from the notification itself. The armed check also catches a
    /// callback already queued when the feature was torn down: it lands here
    /// as a no-op instead of acting on a mode that already ended.
    private func lidStateMayHaveChangedForDimming() {
        let canDim = clamshellActive && dimScreenOnLidClose
        guard canDim || savedDisplayBrightness != nil else { return }
        let closed = BrightnessService.lidClosed() ?? false
        if lidClosedForDimming == closed { return }
        lidClosedForDimming = closed
        switch (closed, canDim) {
        case (false, _):
            applyDimmingAction(LidDimmingSupport.restoring(saved: savedDisplayBrightness))
        case (true, true):
            applyDimmingAction(LidDimmingSupport.lidClosed(currentBrightness: LidDisplayDimmer.currentBrightness()))
        case (true, false): break
        }
    }

    private func applyDimmingAction(_ action: LidDimmingSupport.Action) {
        switch action {
        case .dim(let save):
            savedDisplayBrightness = save
            UserDefaults.standard.set(save, forKey: DefaultsKey.dimmedDisplaySavedBrightness)
            LidDisplayDimmer.setBrightness(0)
            Self.log.log("lid closed: dimmed the built-in display, saved \(save)")
        case .restore(let value):
            attemptDisplayRestore(value)
        case .none:
            break
        }
    }

    /// Keeps the saved level and its recovery marker until a write actually
    /// reports success — clearing them on a merely attempted write, the same
    /// way `BrightnessService`'s deferred restoration never drops a display
    /// it could not yet bring back, would leave the panel at zero forever if
    /// it is not in the online list yet (right as the lid opens) or the
    /// write itself fails. A few retries a half second apart cover that
    /// startup race; if the panel is still not back after those, whatever
    /// keeps `syncLidDimmingObserver` armed for an owed restore is what
    /// finds the next real lid-open event to try again.
    private func attemptDisplayRestore(_ value: Double, attemptsLeft: Int = 6) {
        guard LidDisplayDimmer.setBrightness(value) else {
            Self.log.log("restoring the built-in display to \(value) found no panel yet, \(attemptsLeft - 1) retries left")
            guard attemptsLeft > 1 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.attemptDisplayRestore(value, attemptsLeft: attemptsLeft - 1)
            }
            return
        }
        savedDisplayBrightness = nil
        UserDefaults.standard.removeObject(forKey: DefaultsKey.dimmedDisplaySavedBrightness)
        Self.log.log("restored the built-in display to \(value)")
        syncLidDimmingObserver()
    }

    // MARK: - Battery protection

    private var batteryLimit: Int {
        Defaults.sanitizedBatteryLimit(UserDefaults.standard.integer(forKey: DefaultsKey.batteryLimit))
    }

    private func batterySnapshot(powerEnabled: Bool = false) -> BatteryInfo? {
        guard powerEnabled || batteryLimit > 0 else { return nil }
        return SystemInfo.batterySnapshot()
    }

    private func startBatteryWatch(battery: BatteryInfo?) {
        stopBatteryWatch()
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.checkBattery(battery: self.batterySnapshot())
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        batteryTimer = t
        checkBattery(battery: battery)
    }

    private func stopBatteryWatch() {
        batteryTimer?.invalidate()
        batteryTimer = nil
    }

    private func checkBattery(battery: BatteryInfo?) {
        guard isActive, batteryProtectionPercent(for: battery) != nil else { return }
        deactivate(reason: .battery)
    }

    /// The battery level while battery protection would end any session at
    /// once (on battery, at or below the limit); nil when a session can run.
    func batteryProtectionPercent() -> Int? {
        batteryProtectionPercent(for: batterySnapshot())
    }

    private func batteryProtectionPercent(for battery: BatteryInfo?) -> Int? {
        let limit = batteryLimit
        guard limit > 0,
              let battery,
              battery.isOnBattery,
              battery.percent <= limit else { return nil }
        return battery.percent
    }

    // MARK: - Optional pointer activity

    private func syncMouseJiggleTimer() {
        guard isActive,
              !sessionPausedForScreenLock,
              UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeMouseJiggleEnabled)
        else {
            stopMouseJiggleTimer()
            return
        }

        let minutes = Defaults.sanitizedKeepAwakeMouseJiggleInterval(
            UserDefaults.standard.integer(forKey: DefaultsKey.keepAwakeMouseJiggleInterval)
        )
        let interval = TimeInterval(minutes * 60)
        if mouseJiggleTimer?.timeInterval == interval { return }

        stopMouseJiggleTimer()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.jiggleMousePointer()
        }
        timer.tolerance = min(10, interval * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        mouseJiggleTimer = timer
    }

    private func stopMouseJiggleTimer() {
        mouseJiggleTimer?.invalidate()
        mouseJiggleTimer = nil
        pendingMouseReturn?.cancel()
        pendingMouseReturn = nil
    }

    private func jiggleMousePointer() {
        func move() -> (origin: CGPoint, target: CGPoint)? {
            guard isActive, UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeMouseJiggleEnabled),
                  let origin = Self.currentMouseLocation(),
                  let target = Self.mouseJiggleTarget(from: origin) else {
                syncMouseJiggleTimer()
                return nil
            }
            return Self.postMouseMove(to: target) ? (origin, target) : nil
        }

        // A failed post leaves the previous return work intact.
        guard let trip = move() else { return }
        pendingMouseReturn?.cancel()
        let restore = DispatchWorkItem { [weak self] in
            self?.pendingMouseReturn = nil
            guard let position = Self.currentMouseLocation() else { return }
            let dx = abs(position.x - trip.target.x)
            let dy = abs(position.y - trip.target.y)
            if dx <= 2 && dy <= 2 { _ = Self.postMouseMove(to: trip.origin) }
        }
        pendingMouseReturn = restore
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: restore)
    }

    private static func currentMouseLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    private static func mouseJiggleTarget(from original: CGPoint) -> CGPoint? {
        guard let bounds = displayBounds(containing: original) else { return nil }
        let safeFrame = bounds.insetBy(dx: 2, dy: 2)
        let x = min(max(original.x, safeFrame.minX), safeFrame.maxX)
        let y = min(max(original.y, safeFrame.minY), safeFrame.maxY)

        let candidates = [CGPoint(x: x + 1, y: y), CGPoint(x: x - 1, y: y),
                          CGPoint(x: x, y: y + 1), CGPoint(x: x, y: y - 1)]
        return candidates.first {
            (safeFrame.minX...safeFrame.maxX).contains($0.x)
                && (safeFrame.minY...safeFrame.maxY).contains($0.y)
        }
    }

    private static func displayBounds(containing point: CGPoint) -> CGRect? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return nil
        }

        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else {
            return nil
        }

        for display in displays.prefix(Int(count)) {
            let bounds = CGDisplayBounds(display)
            if point.x >= bounds.minX, point.x <= bounds.maxX,
               point.y >= bounds.minY, point.y <= bounds.maxY {
                return bounds
            }
        }
        return nil
    }

    private static func postMouseMove(to point: CGPoint) -> Bool {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(mouseEventSource: source,
                                  mouseType: .mouseMoved,
                                  mouseCursorPosition: point,
                                  mouseButton: .left) else { return false }
        event.post(tap: .cghidEventTap)
        return true
    }
}
