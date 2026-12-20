// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Fan ownership and recovery.

import AppKit
import Foundation
import os
import ServiceManagement

final class FanControlService: ObservableObject {
    enum AccessState: Equatable {
        case notRegistered
        case requiresApproval
        case enabled
        case unavailable
    }

    static let shared = FanControlService()

    @Published private(set) var accessState: AccessState = .notRegistered
    @Published private(set) var snapshot: FanControlSnapshot = .empty
    @Published private(set) var error: FanControlErrorCode?
    @Published private(set) var isWorking = false
    @Published private(set) var interruption: FanControlInterruption? = {
        if let dismissed = UserDefaults.standard.string(forKey: DefaultsKey.fanControlDismissedStop) {
            return .dismissed(FanControlStopReason(rawValue: dismissed))
        }
        return UserDefaults.standard.string(forKey: DefaultsKey.fanControlInterruptedStop)
            .flatMap(FanControlInterruption.init(storedStop:))
    }()

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "yqutilities",
                                    category: "FanControl")
    private let probeQueue = DispatchQueue(label: "com.yqsoftware.utilities.fan-control.probe",
                                           qos: .utility)
    private var probeHardware: FanControlHardware?
    private var connection: NSXPCConnection?
    private var timer: Timer?
    private var panelIsVisible = false
    private var requestInFlight: FanControlRequest?
    private var requestGeneration = 0
    private var tickCount = 0
    private var registrationAttemptedVersion: String?
    private var observingWorkspace = false
    private var resumeAttempt: DispatchWorkItem?
    private var resumeFailures = 0
    // Only an accepted Apply on this connection establishes ownership.
    private var supportsOwnedRestore: Bool?
    private var activeConfiguration: FanControlConfiguration?
    private var workspaceIsSleeping = false
    private var hadActiveControl: Bool {
        supportsOwnedRestore != nil
    }
    private var recoveryPollInterval = 2
    private var checkingUnregister = false

    // Kept until the next accepted Apply. An empty reason means the client
    // could not identify why its own control ended.
    private var interruptedStop: String? {
        UserDefaults.standard.string(forKey: DefaultsKey.fanControlInterruptedStop)
    }

    // Reconstruct the pending handoff once at launch. A later manual Apply
    // sets the normal recovery marker for its own, separate request.
    @Published private(set) var awaitingSystemControl: Bool = {
        UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded)
            && UserDefaults.standard.string(forKey: DefaultsKey.fanControlInterruptedStop) != nil
    }()

    private static var appService: SMAppService {
        SMAppService.daemon(plistName: FanControlIdentifiers.plistName)
    }

    private static var helperVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "YQUtilitiesFanControlHelperVersion") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            ?? AppInfo.version
    }

    private init() {
        refreshAccessState()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        connection?.invalidate()
        timer?.invalidate()
    }

    static func recoverIfNeeded() {
        let store = UserDefaults.standard
        let pending = DefaultsKey.fanControlUnregisterPending
        let recovering = store.bool(forKey: DefaultsKey.fanControlRecoveryNeeded)
        if store.bool(forKey: pending) {
            guard AppFeature.fanControl.isAvailable else {
                let service = shared
                service.checkingUnregister = true
                if recovering && service.interruptedStop == nil { service.observeFailedHandoff(nil) }
                service.startTimerIfNeeded()
                service.restoreThenUnregister()
                return
            }
            store.removeObject(forKey: pending)
        }

        // A launch can observe the previous connection but cannot own it.
        if recovering {
            let service = shared
            if service.awaitingSystemControl { service.startTimerIfNeeded() }
            else { service.observeFailedHandoff(nil) }
            return
        }
        if let saved = resumableConfiguration {
            _ = shared.beginResume(saved)
            return
        }
        guard let legacy = store.string(forKey: DefaultsKey.fanControlResumeConfiguration),
              !legacy.isEmpty, FanControlConfiguration.decodeResume(legacy) == nil else { return }
        shared.recordInterruption(nil)
    }

    func syncWithPreferences() {
        let available = AppFeature.fanControl.isAvailable
        if available, UserDefaults.standard.bool(forKey: DefaultsKey.fanControlUnregisterPending) {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlUnregisterPending)
            if checkingUnregister {
                cancelUnregisterCheck()
                return
            }
        }
        if awaitingSystemControl || checkingUnregister { startTimerIfNeeded(); return }
        // The Hub also syncs features that stayed installed in a preset.
        guard !available else { return }
        // A sleep release may still be waiting for its reply.
        activeConfiguration = nil
        UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlResumeConfiguration)
        cancelResumeRetry()
        restoreThenUnregister()
    }

    func panelDidAppear() {
        panelIsVisible = true
        startObservingSystemState()
        refresh()
        startTimerIfNeeded()
    }

    func panelDidDisappear() {
        panelIsVisible = false
        stopIdleWorkIfPossible()
    }

    func refresh() {
        guard !checkingUnregister, requestInFlight != .replaceRegistration else { return }
        refreshAccessState()
        if accessState == .enabled {
            requestStatus(checkRegistration: true)
        } else {
            refreshLocalProbe()
        }
    }

    func authorize() {
        defer { startTimerIfNeeded() }
        refreshAccessState()
        guard accessState != .unavailable else {
            error = .helperUnavailable
            return
        }

        if accessState == .notRegistered {
            isWorking = true
            do {
                try Self.appService.register()
                UserDefaults.standard.set(Self.helperVersion, forKey: DefaultsKey.fanControlHelperVersion)
                refreshAccessState()
                isWorking = false
            } catch {
                isWorking = false
                refreshAccessState()
                // An approval request can survive a registration error.
                guard accessState == .requiresApproval else {
                    self.error = .helperUnavailable
                    return
                }
            }
        }

        if accessState == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } else if accessState == .enabled {
            requestStatus()
        }
    }

    func applyConfiguration(_ configuration: FanControlConfiguration) {
        guard !isWorking, !awaitingSystemControl else { return }
        // The user's own choice replaces any resume still waiting to retry.
        cancelResumeRetry(keepingInterruption: interruptedStop != nil)
        applyConfiguration(configuration, resuming: false)
    }

    private func applyConfiguration(_ configuration: FanControlConfiguration, resuming: Bool) {
        guard FanControlPolicy.validConfiguration(configuration) else {
            error = .controlFailed
            return
        }
        if configuration.mode == .system {
            returnToSystem()
            return
        }
        guard accessState == .enabled else { authorize(); return }
        guard let encodedConfiguration = FanControlIPC.encode(configuration) else {
            error = .controlFailed
            return
        }
        error = nil
        let retrySnapshot = snapshot
        startObservingSystemState()
        let generation = beginRequest(.apply)
        UserDefaults.standard.set(true, forKey: DefaultsKey.fanControlRecoveryNeeded)
        if !resuming {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlResumeConfiguration)
        }
        isWorking = true
        send({ proxy, reply in
            proxy.applyConfiguration(encodedConfiguration, withReply: reply)
        }) { response in
            guard self.finishRequest(generation, response: response) else { return }
            self.isWorking = false
            guard let response else {
                // The helper may already have applied the setting. Its watchdog
                // owns recovery, including when a different client connects.
                self.observeFailedHandoff(nil)
                return
            }
            let outcome = FanControlResumePolicy.outcome(of: response, active: self.hadActiveControl,
                                                         resuming: resuming)
            if case .refused(true) = outcome {
                let reason = response.localStopReason
                self.observeFailedHandoff(reason, applyFailed: reason == nil)
            }
            self.apply(response)
            switch outcome {
            case .contested:
                self.observeFailedHandoff(nil)
            case .refused:
                self.restoreAutomatic(supersedingCurrentRequest: false, preserving: response,
                                      retrySnapshot: retrySnapshot, resuming: resuming)
            case .accepted(let owned):
                self.supportsOwnedRestore = owned
                self.activeConfiguration = configuration
                for key in [DefaultsKey.fanControlResumeConfiguration, DefaultsKey.fanControlInterruptedStop,
                            DefaultsKey.fanControlDismissedStop] {
                    UserDefaults.standard.removeObject(forKey: key)
                }
                self.resumeFailures = 0
                self.interruption = nil
                if resuming && self.supportsOwnedRestore != true { self.disconnectForRecovery() }
                else { self.startTimerIfNeeded() }
            }
        }
    }

    func forgetResume() {
        activeConfiguration = nil
        if let reason = snapshot.stopReason {
            dismissStop(reason)
        } else if case .stopped(let reason) = interruption {
            dismissStop(reason)
        } else if interruption == .applyFailed {
            dismissStop(nil)
        }
        UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlResumeConfiguration)
        cancelResumeRetry()
    }

    private func dismissStop(_ reason: FanControlStopReason?) {
        interruption = .dismissed(reason)
        UserDefaults.standard.set(reason?.rawValue ?? "", forKey: DefaultsKey.fanControlDismissedStop)
    }

    func returnToSystem() {
        forgetResume()
        restoreAutomatic(supersedingCurrentRequest: false, explicit: true)
    }

    private func restoreAutomatic(supersedingCurrentRequest: Bool,
                                  explicit: Bool = false, resumeAfterRelease: Bool = false,
                                  preserving refusal: FanControlResponse? = nil,
                                  retrySnapshot: FanControlSnapshot? = nil,
                                  resuming: Bool = false) {
        if awaitingSystemControl {
            startTimerIfNeeded()
            return
        }
        let release = FanControlResumePolicy.release(request: requestInFlight, busy: isWorking,
                                                     supersede: supersedingCurrentRequest, explicit: explicit,
                                                     ownership: supportsOwnedRestore, connected: connection != nil)
        switch release {
        case .wait: return
        case .disconnect:
            disconnectForRecovery()
            return
        default: break
        }
        refreshAccessState()
        guard accessState == .enabled else {
            if hadActiveControl { disconnectForRecovery() }
            return
        }

        let generation = beginRequest(.restore)
        isWorking = true
        startTimerIfNeeded()
        send { proxy, reply in
            switch release {
            case .automatic: proxy.restoreAutomatic(withReply: reply)
            case .owned: proxy.restoreOwnedControl(withReply: reply)
            default: proxy.status(withReply: reply)
            }
        } completion: { response in
            guard self.finishRequest(generation, response: response) else { return }
            self.isWorking = false
            // Applying the reply can clear activeConfiguration immediately.
            let previous = self.activeConfiguration
            if let response { self.apply(response) }
            guard response?.succeeded == true, response?.snapshot.isCooling == false else {
                guard !self.awaitingSystemControl else { return }
                let failed = refusal != nil && (refusal?.retryableApply == true || self.interruptedStop == nil)
                self.observeFailedHandoff(nil, applyFailed: failed)
                return
            }
            if case .owned = release, resumeAfterRelease, let previous {
                self.rememberForResume(previous)
            }
            if self.snapshot.fans.isEmpty, let retrySnapshot { self.snapshot.fans = retrySnapshot.fans }
            if let refusal {
                let cause = refusal.error ?? .controlFailed
                if cause == .controlFailed && !resuming { self.interruption = .applyFailed }
                else { self.error = cause }
            }
            self.finishSystemHandoff()
            if self.workspaceIsSleeping { return }
            if resuming, let refusal {
                self.resumeDidFail(refusal)
                return
            }
            if resumeAfterRelease, let next = Self.resumableConfiguration { _ = self.beginResume(next) }
        }
    }

    private func disconnectForRecovery() {
        requestGeneration += 1
        requestInFlight = nil
        observeFailedHandoff(nil)
        connection?.invalidate()
        connection = nil
    }

    private func finishSystemHandoff() {
        awaitingSystemControl = false
        UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlRecoveryNeeded)
        if !AppFeature.fanControl.isAvailable {
            // Releasing our session does not reserve the idle daemon for removal.
            restoreThenUnregister()
            return
        }
        UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlUnregisterPending)
        stopIdleWorkIfPossible()
    }

    static func restoreBeforeTerminationIfNeeded() {
        if UserDefaults.standard.bool(forKey: DefaultsKey.fanControlUnregisterPending) {
            shared.releaseUnregisterConnection()
            shared.timer?.invalidate()
            shared.timer = nil
            return
        }
        guard UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) else { return }
        shared.restoreBeforeTermination()
    }

    private func restoreBeforeTermination() {
        let canRelease = supportsOwnedRestore == true && !awaitingSystemControl
            && requestInFlight != .apply && requestInFlight != .restore
        let configuration = activeConfiguration
        timer?.invalidate()
        timer = nil
        requestGeneration += 1
        requestInFlight = nil
        // Persist uncertainty before sending. A later process can observe system
        // control, but only this process may consume this connection's release ACK.
        if !awaitingSystemControl { recordInterruption(nil) }
        if canRelease, let response = restoreOwnedBeforeExit(), response.succeeded, !response.snapshot.isCooling {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlInterruptedStop)
            if let configuration { rememberForResume(configuration) }
            UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlRecoveryNeeded)
        }
        connection?.invalidate()
        connection = nil
    }

    private func restoreOwnedBeforeExit() -> FanControlResponse? {
        guard let connection else { return nil }
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var reply: FanControlResponse?
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in semaphore.signal() })
            as? FanControlXPCProtocol else { return nil }
        proxy.restoreOwnedControl { data in
            lock.withLock { reply = FanControlIPC.decode(data) }
            semaphore.signal()
        }
        // XPC delivers this reply off the main queue. Never hold up quit for
        // an unavailable helper or let a late callback change preferences.
        guard semaphore.wait(timeout: .now() + 1) == .success else { return nil }
        return lock.withLock { reply }
    }

    /// Remember whether the attempted uninstall is removing a registration
    /// that must be restored if the app remains installed.
    static var hasRegisteredHelperForRemoval: Bool {
        switch appService.status {
        case .notRegistered, .notFound: return false
        case .enabled, .requiresApproval: return true
        @unknown default: return true
        }
    }

    /// A failed permission reset leaves the app installed after the helper was
    /// removed. Try to restore its registration and report whether it can run;
    /// macOS may require approval again even when registration succeeds.
    static func restoreRegistrationAfterFailedRemoval() -> Bool {
        let service = appService
        if service.status == .notRegistered || service.status == .notFound {
            try? service.register()
        }

        // Even a failed registration can leave a pending approval. Persist
        // the observed installation separately from the ability to run.
        let store = UserDefaults.standard
        let versionKey = DefaultsKey.fanControlHelperVersion
        defer { DispatchQueue.main.async { shared.refresh() } }
        let status = service.status
        switch status {
        case .enabled, .requiresApproval:
            store.set(helperVersion, forKey: versionKey)
            return status == .enabled
        default:
            store.removeObject(forKey: versionKey)
            return false
        }
    }

    /// Used by the complete-uninstall path from its background queue. The
    /// daemon is removed only after it confirms automatic control, so teardown
    /// can never kill the recovery mechanism while a manual session remains.
    ///
    /// Reports whether the daemon is actually gone. A caller that tells someone
    /// the app was fully removed has no other way to know: the registration
    /// outlives the bundle, so a silent failure here reads as success forever.
    @discardableResult
    static func restoreAndUnregisterForRemoval() -> Bool {
        func confirmedAutomatic() -> Bool {
            let lock = NSLock()
            var reply: FanControlResponse?
            do {
                let channel = NSXPCConnection(machServiceName: FanControlIdentifiers.helperID,
                                              options: .privileged)
                channel.remoteObjectInterface = NSXPCInterface(with: FanControlXPCProtocol.self)
                channel.setCodeSigningRequirement(FanControlIdentifiers.helperCodeRequirement)
                channel.activate()
                defer { channel.invalidate() }

                let ready = DispatchSemaphore(value: 0)
                guard let helper = channel.remoteObjectProxyWithErrorHandler({ _ in ready.signal() })
                        as? FanControlXPCProtocol else { return false }
                helper.restoreAutomatic { data in
                    if let decoded = FanControlIPC.decode(data) {
                        lock.withLock { reply = decoded }
                    }
                    ready.signal()
                }
                _ = ready.wait(timeout: .now() + 20)
            }
            guard let result = lock.withLock({ reply }) else { return false }
            return result.succeeded && !result.snapshot.isCooling
        }

        let service = appService
        switch service.status {
        case .notRegistered:
            return true
        case .enabled:
            guard confirmedAutomatic() else { return false }
        case .notFound:
            // A fresh installation may never have registered a daemon.
            return !UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded)
        default:
            // Never remove an inaccessible helper that may still need to recover.
            if UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) { return false }
        }
        return unregisterForRemoval(service)
    }

    private static func unregisterForRemoval(_ service: SMAppService) -> Bool {
        do {
            try service.unregister()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Resume

    func resumePreferenceDidChange() {
        UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlResumeConfiguration)
        cancelResumeRetry(keepingInterruption: interruptedStop != nil)
    }

    /// The manual speed or curve to bring back when the app opens or the Mac
    /// wakes, while resume is on and the user has not returned to System.
    private static var resumableConfiguration: FanControlConfiguration? {
        // Picking System in the card is a return to System too, even when a
        // safety stop had already handed the fans back and left no button.
        guard !UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded),
              UserDefaults.standard.string(forKey: DefaultsKey.fanControlInterruptedStop) == nil,
              AppFeature.fanControl.isAvailable,
              UserDefaults.standard.bool(forKey: DefaultsKey.fanControlResume),
              UserDefaults.standard.string(forKey: DefaultsKey.fanControlMode)
                != FanControlMode.system.rawValue else { return nil }
        return FanControlConfiguration.decodeResume(
            UserDefaults.standard.string(forKey: DefaultsKey.fanControlResumeConfiguration) ?? "")
    }

    /// A resume never asks for approval or opens System Settings: without an
    /// enabled helper the fans stay with the system until the user acts.
    private func resume(_ configuration: FanControlConfiguration) -> Bool {
        refreshAccessState()
        guard accessState == .enabled, !Self.helperAwaitsRegistration else { return false }
        applyConfiguration(configuration, resuming: true)
        return true
    }

    /// A launch or wake starts over with the full retry budget.
    private func beginResume(_ configuration: FanControlConfiguration) -> Bool {
        cancelResumeRetry()
        guard !isWorking, !FanControlResumePolicy.defersResume(thermalState: ProcessInfo.processInfo.thermalState) else {
            startObservingSystemState()
            scheduleResumeAttempt(after: FanControlResumePolicy.retryDelays[0])
            return true
        }
        return resume(configuration)
    }

    private func cancelResumeRetry(keepingInterruption: Bool = false) {
        cancelResumeAttempt()
        resumeFailures = 0
        if case .dismissed = interruption { return }
        if !keepingInterruption { interruption = nil }
    }

    /// One refused resume used to leave the fans on System for good while the
    /// card still showed the curve, so a hot Mac kept its fans at idle speed.
    private func resumeDidFail(_ refusal: FanControlResponse) {
        guard Self.resumableConfiguration != nil else { return }
        guard FanControlResumePolicy.canRetry(refusal) else {
            interruption = .resumeFailed
            return
        }
        Self.log.error("Fan control resume attempt \(self.resumeFailures + 1) failed after a retryable refusal")
        scheduleResumeRetry()
    }

    private func scheduleResumeRetry() {
        guard let delay = FanControlResumePolicy.retryDelay(afterFailures: resumeFailures) else {
            interruption = .resumeFailed
            Self.log.error("Fan control resume gave up; the fans stay with the system")
            return
        }
        resumeFailures += 1
        scheduleResumeAttempt(after: delay)
    }

    private func retryResume() {
        guard !workspaceIsSleeping, let saved = Self.resumableConfiguration else { return }

        // Waiting costs no retry, even if the previous snapshot still shows
        // the fans under control.
        let mustWait = isWorking || FanControlResumePolicy.defersResume(
            thermalState: ProcessInfo.processInfo.thermalState)
        if mustWait {
            scheduleResumeAttempt(after: FanControlResumePolicy.retryDelays[0])
        } else if !snapshot.isCooling && !resume(saved) {
            interruption = .resumeFailed
        }
    }

    /// Both panel refreshes and heartbeats can be the first to see a stopped session.
    private func applyStatus(_ response: FanControlResponse) {
        // Capture ownership before publishing the new snapshot. Even a
        // heartbeat can report another client's stop, so omit its reason.
        let cooling = response.snapshot.isCooling
        let displaced = hadActiveControl && (!cooling || response.error == .alreadyControlled)
        if displaced {
            if response.succeeded { recordInterruption(nil) }
            else { observeFailedHandoff(nil) }
        }
        apply(response)

        // Only a successful idle report can retire recovery evidence.
        guard response.succeeded && !cooling else { return }
        if awaitingSystemControl {
            isWorking = false
            finishSystemHandoff()
        } else {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlRecoveryNeeded)
            stopIdleWorkIfPossible()
        }
    }

    private func scheduleResumeAttempt(after delay: TimeInterval) {
        resumeAttempt?.cancel()
        let attempt = DispatchWorkItem { [weak self] in
            self?.resumeAttempt = nil
            self?.retryResume()
        }
        resumeAttempt = attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: attempt)
    }

    private func cancelResumeAttempt() {
        resumeAttempt?.cancel()
        resumeAttempt = nil
    }

    /// An update brought a helper other than the registered one. Kept control
    /// would hold the recovery flag that blocks its registration swap, so a
    /// resume waits for Fan Control to open and register it first.
    private static var helperAwaitsRegistration: Bool {
        let installed = UserDefaults.standard.string(forKey: DefaultsKey.fanControlHelperVersion) ?? ""
        return !installed.isEmpty && installed != helperVersion
    }

    private func rememberForResume(_ configuration: FanControlConfiguration) {
        guard AppFeature.fanControl.isAvailable,
              UserDefaults.standard.bool(forKey: DefaultsKey.fanControlResume),
              UserDefaults.standard.string(forKey: DefaultsKey.fanControlMode) != FanControlMode.system.rawValue,
              let stored = FanControlConfiguration.encodeResume(configuration) else { return }
        UserDefaults.standard.set(stored, forKey: DefaultsKey.fanControlResumeConfiguration)
    }

    // MARK: - Requests

    private func requestStatus(checkRegistration: Bool = false) {
        guard accessState == .enabled, requestInFlight == nil else { return }

        func acceptStatus(_ status: FanControlResponse) {
            applyStatus(status)
            let store = UserDefaults.standard
            let key = DefaultsKey.fanControlHelperVersion
            // Only bootstrap an unknown version. Keep a known older version
            // until the daemon has been safely replaced.
            if store.string(forKey: key)?.isEmpty ?? true, AppFeature.fanControl.isAvailable {
                store.set(Self.helperVersion, forKey: key)
                return
            }
            if checkRegistration { replaceRegistrationIfNeeded(after: status) }
        }

        let generation = beginRequest()
        send({ proxy, reply in proxy.status(withReply: reply) }) { response in
            guard self.finishRequest(generation, response: response) else { return }
            // A normal poll can become a removal check while the reply is in flight.
            if AppFeature.fanControl.isAvailable && !self.checkingUnregister {
                if let response { acceptStatus(response) }
            } else if self.hadActiveControl {
                self.restoreThenUnregister()
            } else {
                self.checkUnregisterStatus(response)
            }
        }
    }

    private func send(_ operation: @escaping (FanControlXPCProtocol, @escaping (Data) -> Void) -> Void,
                      completion: @escaping (FanControlResponse?) -> Void) {
        // Reply and transport errors can race. Consume the callback on main
        // before invoking it so a reentrant call cannot deliver a second result.
        var waiting: ((FanControlResponse?) -> Void)? = completion
        func deliver(_ response: FanControlResponse?) {
            DispatchQueue.main.async {
                let callback = waiting
                waiting = nil
                callback?(response)
            }
        }

        let remote = proxy { [weak self] failed in
            DispatchQueue.main.async {
                self?.retireConnection(failed)
                deliver(nil)
            }
        }
        guard let remote else { deliver(nil); return }
        operation(remote) { data in deliver(FanControlIPC.decode(data)) }
    }

    private func retireConnection(_ failed: NSXPCConnection) {
        guard connection === failed else { return }
        failed.invalidate()
        connectionLost(failed)
    }

    private func openHelperConnection() -> NSXPCConnection {
        let link = NSXPCConnection(machServiceName: FanControlIdentifiers.helperID, options: .privileged)
        link.remoteObjectInterface = NSXPCInterface(with: FanControlXPCProtocol.self)
        link.setCodeSigningRequirement(FanControlIdentifiers.helperCodeRequirement)
        link.interruptionHandler = { [weak self, weak link] in
            DispatchQueue.main.async {
                if let link { self?.retireConnection(link) }
            }
        }
        link.invalidationHandler = { [weak self, weak link] in
            DispatchQueue.main.async {
                if let link { self?.connectionLost(link) }
            }
        }
        link.activate()
        return link
    }

    private func proxy(errorHandler: @escaping (NSXPCConnection) -> Void) -> FanControlXPCProtocol? {
        let link: NSXPCConnection
        if let connection {
            link = connection
        } else {
            link = openHelperConnection()
            connection = link
        }
        // Always bind errors to the link used for this specific request.
        let remote = link.remoteObjectProxyWithErrorHandler { _ in errorHandler(link) }
        return remote as? FanControlXPCProtocol
    }

    private func connectionLost(_ lost: NSXPCConnection) {
        guard lost === connection else { return }
        connection = nil
        let pending = requestInFlight
        guard pending != nil || hadActiveControl else { return }

        // Retire the generation before recovery so a late reply cannot win.
        _ = finishRequest(requestGeneration, response: nil)
        requestGeneration += 1
        guard !checkingUnregister else { startTimerIfNeeded(); return }
        switch pending {
        case .prepareUnregister:
            isWorking = false
        case .apply, .restore:
            observeFailedHandoff(nil)
        case .read, .replaceRegistration, nil:
            // Ownership survives between requests only while the link does.
            if hadActiveControl { observeFailedHandoff(nil) }
        }
    }

    private func heartbeat() {
        guard snapshot.isCooling, requestInFlight == nil, !isWorking else { return }
        let generation = beginRequest()
        send { proxy, reply in proxy.heartbeat(withReply: reply) } completion: { response in
            guard self.finishRequest(generation, response: response), let response else { return }
            self.applyStatus(response)
        }
    }

    private func apply(_ response: FanControlResponse) {
        let incoming = response.snapshot

        func reconcileDismissal(_ dismissed: FanControlStopReason?) {
            // An idle helper may have forgotten the reason. Keep the dismissal
            // until a different known stop or a new cooling session arrives.
            if !incoming.isCooling {
                guard let current = incoming.stopReason else { return }
                guard let dismissed else { dismissStop(current); return }
                guard current != dismissed else { return }
            }
            let store = UserDefaults.standard
            if interruptedStop != nil {
                store.set(FanControlInterruption.acknowledgedStop, forKey: DefaultsKey.fanControlInterruptedStop)
            }
            store.removeObject(forKey: DefaultsKey.fanControlDismissedStop)
            interruption = nil
        }

        if !awaitingSystemControl, response.succeeded, case .dismissed(let reason) = interruption {
            reconcileDismissal(reason)
        }
        if !incoming.isCooling || response.error == .alreadyControlled {
            supportsOwnedRestore = nil
            activeConfiguration = nil
        }
        snapshot = incoming
        error = response.error
    }

    private func recordInterruption(_ reason: FanControlStopReason?, applyFailed: Bool = false) {
        interruption = applyFailed ? .applyFailed : .stopped(reason)
        supportsOwnedRestore = nil
        activeConfiguration = nil
        let stored = applyFailed ? FanControlInterruption.refusedApply : reason.map { "local." + $0.rawValue } ?? ""
        UserDefaults.standard.set(stored, forKey: DefaultsKey.fanControlInterruptedStop)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlDismissedStop)
        UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlResumeConfiguration)
        cancelResumeAttempt()
    }

    private func observeFailedHandoff(_ reason: FanControlStopReason?, applyFailed: Bool = false) {
        recordInterruption(reason, applyFailed: applyFailed)
        awaitingSystemControl = true
        UserDefaults.standard.set(true, forKey: DefaultsKey.fanControlRecoveryNeeded)
        tickCount = 0
        recoveryPollInterval = 2
        startTimerIfNeeded()
    }

    private func beginRequest(_ request: FanControlRequest = .read) -> Int {
        requestGeneration += 1
        requestInFlight = request
        return requestGeneration
    }

    private func finishRequest(_ generation: Int, response: FanControlResponse?) -> Bool {
        guard generation == requestGeneration else { return false }
        requestInFlight = nil
        if response == nil {
            var last = snapshot
            last.temperatures = nil
            last.gpuPoweredDown = nil
            snapshot = last
            error = .helperUnavailable
        }
        return true
    }

    // MARK: - Registration and local reads

    private func refreshAccessState() {
        switch Self.appService.status {
        case .notRegistered: accessState = .notRegistered
        case .enabled: accessState = .enabled
        case .requiresApproval: accessState = .requiresApproval
        // A bundled daemon can report notFound before its first registration.
        // register() then moves it to the user-approval state.
        case .notFound: accessState = .notRegistered
        @unknown default: accessState = .unavailable
        }
    }

    /// A compatible older daemon can still serve the panel. Replace it only
    /// when the running daemon can reserve itself against another client's Apply.
    private func replaceRegistrationIfNeeded(after response: FanControlResponse) {
        guard panelIsVisible, Self.helperAwaitsRegistration,
              registrationAttemptedVersion != Self.helperVersion else { return }
        guard response.supportsUnregisterPreparation == true, !response.snapshot.isCooling,
              !UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) else { return }

        prepareForUnregister { reserved in
            guard reserved else {
                if self.checkingUnregister { self.startTimerIfNeeded() }
                return
            }
            // Removal takes precedence if the feature was disabled during preparation.
            if self.checkingUnregister {
                self.finishUnregisterCheck(reserved: true)
            } else if self.panelIsVisible, AppFeature.fanControl.isAvailable, let channel = self.connection {
                self.replaceReservedRegistration(using: channel)
            } else {
                self.releaseUnregisterConnection()
            }
        }
    }

    private func replaceReservedRegistration(using reservation: NSXPCConnection) {
        let version = Self.helperVersion
        registrationAttemptedVersion = version
        // Detach the reserved channel from panel cleanup. Only the OS
        // completion may release it, even if a newer request supersedes us.
        connection = nil
        let generation = beginRequest(.replaceRegistration)
        isWorking = true

        func finishSwap(removed: Bool) {
            reservation.invalidate()
            guard generation == requestGeneration else { return }
            requestInFlight = nil
            isWorking = false

            let store = UserDefaults.standard
            let key = DefaultsKey.fanControlHelperVersion
            if removed { store.removeObject(forKey: key) }
            refreshAccessState()
            switch (AppFeature.fanControl.isAvailable, removed) {
            case (false, _):
                restoreThenUnregister()
            case (true, false):
                error = .helperUnavailable
            case (true, true):
                let installed = (try? Self.appService.register()) != nil
                if installed { store.set(version, forKey: key) }
                refreshAccessState()
                if !installed {
                    error = .helperUnavailable
                } else if panelIsVisible && accessState == .enabled {
                    requestStatus()
                }
            }
        }

        Self.appService.unregister { failure in
            let removed = failure == nil
            DispatchQueue.main.async { finishSwap(removed: removed) }
        }
    }

    private func refreshLocalProbe() {
        probeQueue.async {
            if self.probeHardware == nil { self.probeHardware = FanControlHardware() }
            let sample: FanControlSnapshot?
            let problem: FanControlErrorCode?
            if let hardware = self.probeHardware {
                do {
                    sample = try hardware.readOnlySnapshot()
                    problem = nil
                } catch FanControlHardwareError.noFans {
                    problem = .noFans
                    sample = nil
                } catch {
                    problem = (error as? FanControlHardwareError) == .alreadyControlled
                        ? .alreadyControlled : .unsupportedHardware
                    sample = try? hardware.telemetrySnapshot()
                }
            } else {
                sample = nil
                problem = .unsupportedHardware
            }
            DispatchQueue.main.async {
                if let sample, let problem { self.applyProbeSnapshot(sample, error: problem) }
                else if let sample { self.applyProbe(.success(sample)) }
                else { self.applyProbe(.failure(problem ?? .unsupportedHardware)) }
            }
        }
    }

    private func applyProbe(_ result: Result<FanControlSnapshot, FanControlErrorCode>) {
        guard accessState != .enabled else { return }
        switch result {
        case .success(let snapshot):
            applyProbeSnapshot(snapshot,
                               error: snapshot.fans.contains(where: \.isManuallyControlled)
                                   ? .alreadyControlled : nil)
        case .failure(let error):
            snapshot = .empty
            self.error = error
        }
    }

    private func applyProbeSnapshot(_ snapshot: FanControlSnapshot,
                                    error: FanControlErrorCode?) {
        guard accessState != .enabled else { return }
        self.snapshot = snapshot
        self.error = error
    }

    private func restoreThenUnregister() {
        UserDefaults.standard.set(true, forKey: DefaultsKey.fanControlUnregisterPending)
        guard requestInFlight != .replaceRegistration else { return }
        refreshAccessState()
        let mustRelease = hadActiveControl || requestInFlight == .apply
        switch accessState {
        case .notRegistered:
            UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlHelperVersion)
            finishUnregisterCheck(reserved: false, controlConfirmed: false)
        case .enabled where mustRelease:
            restoreAutomatic(supersedingCurrentRequest: true)
        case .enabled:
            checkingUnregister = true
            startTimerIfNeeded()
            requestStatus()
        case .requiresApproval, .unavailable:
            if mustRelease { disconnectForRecovery() }
            error = accessState == .requiresApproval ? .authorizationRequired : .helperUnavailable
            if checkingUnregister || UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) {
                checkingUnregister = true
                startTimerIfNeeded()
            } else {
                finishUnregisterCheck(reserved: false, controlConfirmed: false)
            }
        }
    }

    private func checkUnregisterStatus(_ response: FanControlResponse?) {
        checkingUnregister = true
        UserDefaults.standard.set(true, forKey: DefaultsKey.fanControlUnregisterPending)
        guard let response else { startTimerIfNeeded(); return }
        apply(response)
        if response.supportsUnregisterPreparation == true {
            guard !response.snapshot.isCooling else { startTimerIfNeeded(); return }
            prepareForUnregister { reserved in
                if reserved { self.finishUnregisterCheck(reserved: true) }
                else { self.startTimerIfNeeded() }
            }
            return
        }

        // Legacy status is evidence of idleness only. It cannot reserve the daemon.
        let telemetryUnavailable = response.error == .noFans || response.error == .unsupportedHardware
        let idle = !response.snapshot.isCooling && (response.succeeded || telemetryUnavailable)
        if !idle && UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) {
            startTimerIfNeeded()
            return
        }
        finishUnregisterCheck(reserved: false, controlConfirmed: idle)
    }

    private func prepareForUnregister(_ completion: @escaping (Bool) -> Void) {
        let generation = beginRequest(.prepareUnregister)
        isWorking = true
        send { proxy, reply in proxy.prepareForUnregister(withReply: reply) } completion: { response in
            guard self.finishRequest(generation, response: response) else { return }
            self.isWorking = false
            let reserved = response?.succeeded == true && response?.snapshot.isCooling == false
            if reserved { self.refreshAccessState() }
            // Approval can change while the ACK is in flight. A lost ACK may
            // also leave a reservation behind.
            if response == nil || (reserved && self.accessState != .enabled) {
                self.connection?.invalidate()
                self.connection = nil
                completion(false)
                return
            }
            completion(reserved)
        }
    }

    private func releaseUnregisterConnection() {
        requestGeneration += 1
        requestInFlight = nil
        checkingUnregister = false
        let releasedConnection = connection
        connection = nil
        releasedConnection?.invalidate()
    }

    private func cancelUnregisterCheck() {
        releaseUnregisterConnection()
        isWorking = awaitingSystemControl
        if awaitingSystemControl { startTimerIfNeeded() }
        else if !panelIsVisible {
            timer?.invalidate()
            timer = nil
            stopObservingSystemState()
        }
    }

    private func finishUnregisterCheck(reserved: Bool, controlConfirmed: Bool = true) {
        let disabled = !AppFeature.fanControl.isAvailable
        let store = UserDefaults.standard
        let recovery = DefaultsKey.fanControlRecoveryNeeded
        if controlConfirmed {
            awaitingSystemControl = false
            store.removeObject(forKey: recovery)
        } else if store.bool(forKey: recovery) {
            if interruptedStop == nil { recordInterruption(nil) }
            awaitingSystemControl = true
        }

        func detachIfReserved() -> Bool {
            guard disabled && reserved else { return true }
            do {
                try Self.appService.unregister()
            } catch {
                self.error = .helperUnavailable
                return false
            }
            store.removeObject(forKey: DefaultsKey.fanControlHelperVersion)
            refreshAccessState()
            return true
        }

        let finished = detachIfReserved()
        if finished { store.removeObject(forKey: DefaultsKey.fanControlUnregisterPending) }
        // Even on failure, release the idle daemon during backoff. The
        // next poll must establish a new reservation before retrying.
        releaseUnregisterConnection()
        guard finished else {
            checkingUnregister = true
            startTimerIfNeeded()
            return
        }
        isWorking = false
        guard disabled else { stopIdleWorkIfPossible(); return }
        timer?.invalidate()
        timer = nil
        stopObservingSystemState()
    }

    // MARK: - Timers and system state

    private func startTimerIfNeeded() {
        guard panelIsVisible || snapshot.isCooling || checkingUnregister
                || UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) else { return }
        startObservingSystemState()
        if awaitingSystemControl || checkingUnregister { isWorking = true }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.poll()
        }
        // The helper drops cooling once a heartbeat is `heartbeatLimit` seconds
        // old, so a second's cadence has six to spare; matching the leeway the
        // helper's own watchdog already takes lets these wakes coalesce with
        // everything else on the run loop instead of standing alone.
        timer?.tolerance = 0.1
    }

    private func poll() {
        tickCount += 1
        guard awaitingSystemControl || checkingUnregister else {
            if snapshot.isCooling { heartbeat() }
            else if panelIsVisible && error != .controlFailed && tickCount.isMultiple(of: 2) { refresh() }
            return
        }
        guard requestInFlight == nil && tickCount.isMultiple(of: recoveryPollInterval) else { return }
        defer { recoveryPollInterval = min(60, recoveryPollInterval * 2) }
        refreshAccessState()
        if accessState == .enabled { requestStatus(); return }
        guard !AppFeature.fanControl.isAvailable else { return }
        if accessState == .notRegistered {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.fanControlHelperVersion)
        } else if checkingUnregister || UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) {
            return
        }
        finishUnregisterCheck(reserved: false, controlConfirmed: false)
    }

    private func stopIdleWorkIfPossible() {
        guard !checkingUnregister, !panelIsVisible, !snapshot.isCooling,
              !UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) else { return }
        if requestInFlight == .prepareUnregister {
            releaseUnregisterConnection()
            isWorking = false
        }
        timer?.invalidate()
        timer = nil
        connection?.invalidate()
        connection = nil
        // A resume waits for the next wake, which only these observers see.
        guard Self.resumableConfiguration == nil else { return }
        stopObservingSystemState()
    }

    private func startObservingSystemState() {
        guard !observingWorkspace else { return }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(workspaceWillSleep),
                           name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(workspaceDidWake),
                           name: NSWorkspace.didWakeNotification, object: nil)
        observingWorkspace = true
    }

    private func stopObservingSystemState() {
        guard observingWorkspace else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        observingWorkspace = false
        workspaceIsSleeping = false
    }

    @objc private func workspaceWillSleep() {
        // A retry must not re-apply control on the way into sleep; the wake
        // starts a fresh resume.
        cancelResumeAttempt()
        workspaceIsSleeping = true
        if UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) {
            restoreAutomatic(supersedingCurrentRequest: true, resumeAfterRelease: true)
        }
    }

    @objc private func workspaceDidWake() {
        guard workspaceIsSleeping else { return }
        workspaceIsSleeping = false

        // Consume the wake even when the sleep handoff is still in flight.
        guard !hadActiveControl else { return }
        switch requestInFlight {
        case .apply, .restore: return
        case .read, .prepareUnregister, .replaceRegistration, nil: break
        }

        if let saved = Self.resumableConfiguration, beginResume(saved) { return }
        guard !UserDefaults.standard.bool(forKey: DefaultsKey.fanControlRecoveryNeeded) else {
            restoreAutomatic(supersedingCurrentRequest: true)
            return
        }
        if panelIsVisible { refresh() }
    }
}
