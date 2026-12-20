// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Split mute planning, recovery, observation and publication.

import AppKit
import AudioToolbox
import CoreAudio
import Foundation

/// Applies each available microphone's mute control and drops its input
/// volume to zero. The mute switch on its own does not zero capture on many
/// Macs, so the volume has to go with it — the same control System Settings
/// uses. Apps can select their own input, so this covers devices beyond the
/// system default. These controls are not a privacy lock: Siri and some
/// voice-processing paths may ignore them, even when the properties read muted.
/// It reports the feature state and whether the input controls confirmed mute.
/// No captured audio is inspected.
/// Device, default-input and per-device level changes reapply the request, and
/// the state survives relaunches. A device this app changed stays its to
/// restore even while unplugged: it gets its saved level back when it returns.
final class MicMuteService: ObservableObject {
    static let shared = MicMuteService()

    @Published private(set) var isMuted = false

    enum Warning {
        case muteUnconfirmed, restoreUnconfirmed, restoreExhausted, manualRestore

        var message: String {
            switch self {
            case .muteUnconfirmed: L10n.shared.s.micMutePartialHUD
            case .restoreUnconfirmed: L10n.shared.s.micUnmutePartialHUD
            case .restoreExhausted: L10n.shared.s.micRestoreExhaustedHUD
            case .manualRestore: L10n.shared.s.micManualRestore
            }
        }

        func showHUD() {
            QuickToolHUD.show(icon: "exclamationmark.triangle", message: message, showsFullMessage: true)
        }
    }
    @Published private(set) var warning: Warning?
    @Published private(set) var shortcutRegistrationFailed = false
    var hasUnconfirmedInputs: Bool { warning == .muteUnconfirmed }

    var controlSymbol: String {
        if warning != nil { return "exclamationmark.triangle" }
        return isMuted ? "mic.slash.fill" : "mic"
    }

    private let hotkey = QuickToolHotkey(id: 12)
    private var installedListeners: [AudioObjectPropertySelector: ListenerLifetime] = [:]
    private var wantsSystemListeners = false
    private var systemListenerRetry: DispatchWorkItem?
    private var systemListenerRetryIndex = 0
    private var systemListenerRetryGeneration: UInt64?
    /// Core Audio registers by object ID and property address. Keep the UID as
    /// well so an input that reuses a departed device's ID gets a fresh listener.
    private var deviceListeners: [DeviceListener: (uid: String, lifetime: ListenerLifetime)] = [:]
    private var listenersToRenew: Set<DeviceListener> = []
    private var topologyGaps: Set<AudioDeviceID> = []
    private var observedDeviceListChange: UInt64?
    /// Nil before the initial mute subscribes. After a topology change, an
    /// input becomes eligible for a quiet baseline only after registration.
    private var observedInputs: Set<InputDevice>?
    /// The audio queue keeps the last known identity of each claimed input
    /// even after its mute listeners retire. A UID alone can be ambiguous.
    private var claimedInputs: Set<InputDevice> = []
    /// Reading or writing a device property can block for as long as the audio
    /// daemon holds the device (a headset connecting, an interface waking),
    /// and that is exactly the moment the listeners fire. Sweeping every
    /// device on the main thread would hand the app one hang per reconnection,
    /// so all of it happens here, one sweep at a time.
    private let halQueue = DispatchQueue(label: "com.yqsoftware.utilities.micmute.hal", qos: .userInitiated)
    /// A sweep that finished after a newer one started must not publish what
    /// it saw.
    private var applyGeneration = 0
    /// Only the serial audio queue updates retry state or runs the timer.
    private typealias ControlRetries = [InputDevice: [String: MicMuteSupport.Retry]]
    private var retries: ControlRetries = [:]
    /// A pending control gets a first check and up to two timed retries.
    private struct RestoreAttempt {
        let target: Double
        let count: Int
        let deadline: TimeInterval?
        let hasSubmitted: Bool
        var unknownAccessElements: Set<UInt32> = []

        init(target: Double, previous: Self?, submitted: Bool, now: TimeInterval) {
            self.target = target
            count = (previous?.count ?? 0) + 1
            deadline = count < 3 ? now + MicMuteService.recoveryDelays[count - 1] : nil
            hasSubmitted = submitted || previous?.hasSubmitted == true
        }

        func defersWrite(at now: TimeInterval) -> Bool {
            guard let deadline else { return true }
            // A control that first becomes readable can take its first Set
            // on that notification, without waiting for an outstanding timer.
            return (hasSubmitted || !unknownAccessElements.isEmpty) && now < deadline
        }
    }
    private var attemptedRestores: [InputDevice: [String: RestoreAttempt]] = [:]
    private var retryWork: DispatchWorkItem?
    private var retryDeadline: TimeInterval?
    /// Backoff for temporary Core Audio registration and discovery failures.
    private static let recoveryDelays: [TimeInterval] = [0.25, 1, 3, 8, 20]
    private var inventoryRetryIndex: Int?
    private var inventoryRetryWork: DispatchWorkItem?
    private var missingInputUIDs: Set<String> = []
    private let uptime: () -> TimeInterval
    // A call can release only the mute command it observed. Older installations
    // used a Boolean direction, or just the published active flag.
    private static var muteRequestID: String? {
        let defaults = UserDefaults.standard
        let direction = defaults.object(forKey: DefaultsKey.micMuteReleasePending)
        if let id = direction as? String { return id }
        if let release = direction as? Bool { return release ? nil : "legacy" }
        return defaults.bool(forKey: DefaultsKey.micMuteActive) ? "legacy" : nil
    }
    // Device UIDs are nonempty. This entry records the accepted call in the
    // same preference write as the first verified device's remaining controls.
    private static let callReleaseKey = ""
    private static var releasedRequestID: String? {
        UserDefaults.standard.dictionary(forKey: DefaultsKey.micMuteSavedControls)?[callReleaseKey] as? String
    }
    private static var releasePending: Bool {
        if let id = muteRequestID { return releasedRequestID == id }
        return UserDefaults.standard.object(forKey: DefaultsKey.micMuteReleasePending) as? Bool == true
    }
    private static var storedMuteRequest: Bool {
        guard let id = muteRequestID else { return false }
        return releasedRequestID != id
    }
    /// The direction of a queued request is available before its UI publication.
    private var wantsMute = MicMuteService.storedMuteRequest

    private static func setReleasePending(_ pending: Bool) {
        let defaults = UserDefaults.standard
        let direction = defaults.object(forKey: DefaultsKey.micMuteReleasePending)
        if pending {
            if direction as? Bool != true { defaults.set(true, forKey: DefaultsKey.micMuteReleasePending) }
        } else if direction != nil { defaults.removeObject(forKey: DefaultsKey.micMuteReleasePending) }
    }

    /// Defaults observers can start a new request while the previous one publishes.
    private func publishActive(_ active: Bool, generation: Int) -> Bool {
        guard generation == applyGeneration else { return false }
        let defaults = UserDefaults.standard
        let key = DefaultsKey.micMuteActive
        func writeFlag() -> Bool {
            if defaults.bool(forKey: key) != active { defaults.set(active, forKey: key) }
            return generation == applyGeneration
        }
        if active { return writeFlag() }

        // Persist the release intent ahead of clearing the flag. Even a
        // rejected mute can have earlier controls left to restore.
        if hasOutstandingClaims || defaults.bool(forKey: key) {
            Self.setReleasePending(true)
        }
        guard generation == applyGeneration, writeFlag() else { return false }

        // Read ownership again after observers have seen the flag change.
        if !hasOutstandingClaims { Self.setReleasePending(false) }
        return generation == applyGeneration
    }

    /// Core Audio may call from multiple threads. A burst only needs one
    /// handoff to main, and all sweeps are still serialized on halQueue.
    private let callbackLock = NSLock()
    private var callbackQueued = false
    private var topologyRevision: UInt64 = 0
    private var callbackBindings: [UnsafeMutableRawPointer: DeviceListener] = [:]
    private var confirmedControlClients: Set<UnsafeMutableRawPointer> = []
    private typealias ControlNotices = [DeviceListener: UnsafeMutableRawPointer]
    private typealias ControlReader = (AudioDeviceID, AudioObjectPropertyAddress) -> Double?
    private struct InputNotices {
        var topology: Set<AudioObjectID> = []
        var controls: ControlNotices = [:]
    }
    private var pendingNotices = InputNotices()
    private var listObservationGeneration: UInt64?
    private var audioGeneration: UInt64 = 0
    private var lastConfirmedReset: UInt64 = 0
    private var resetObservationMissing = false
    private var currentAudioGeneration: UInt64 { callbackLock.withLock { audioGeneration } }

    /// Main thread. While a sweep is outstanding, keep one follow-up for
    /// changes it may already have read past.
    private var applyInFlight = false
    private var reapplyPending = false
    private var pendingDiscovery: (() -> Void)?
    private typealias InputControls = MicMuteSupport.InputControls
    /// Restore claims survive disconnects by UID. Control observations on the
    /// serial audio queue belong only to the current device connection.
    private var quietInputs: [InputDevice: InputControls] = [:]
    /// An ignored mute write can echo through another control on the same
    /// input. Keep its UID and address until that control also reads closed.
    private struct UnverifiedWrite {
        let uid: String
        var observers: Set<UnsafeMutableRawPointer>
    }
    private var unverifiedWrites: [DeviceListener: UnverifiedWrite] = [:]
    private var observationGeneration: UInt64 = 0
    private let inputVolumeLock = NSLock()
    private var inputVolumeBlocked = MicMuteService.storedMuteRequest
    // An unmuted drag can span several release sweeps.
    private var inputVolumeLifetime = UUID()
    private var sweepRequest = UUID()

    private init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
        if let id = Self.releasedRequestID, Self.muteRequestID == id { Self.setReleasePending(true) }
        Self.recoverControlRecords()
        Self.recoverFirstCaptures()
        if !wantsMute, Self.needsManualCheck {
            warning = .manualRestore
        }
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    /// A stable function pointer lets the HAL remove the exact registration.
    private static let listenerCallback: AudioObjectPropertyListenerProc = { object, count, addresses, client in
        guard let client else { return noErr }
        let owner = AudioListenerClients.owner(of: client) as? MicMuteService ?? MicMuteService.shared
        let changes = UnsafeBufferPointer(start: addresses, count: Int(count))
        if owner.recordChanges(changes, from: object, token: client) {
            DispatchQueue.main.async {
                guard owner.wantsMute || owner.wantsSystemListeners || owner.applyInFlight else { return }
                owner.reapplyIfNeeded()
                owner.syncSystemListeners(wanted: owner.wantsMute || owner.wantsSystemListeners)
            }
        } else {
            owner.scheduleReapply()
        }
        return noErr
    }

    // Return true only for a server reset. Topology invalidates every gain
    // notice in the batch. A retired token can only trigger a recheck.
    private func recordChanges(_ changes: UnsafeBufferPointer<AudioObjectPropertyAddress>,
                               from object: AudioObjectID, token: UnsafeMutableRawPointer) -> Bool {
        callbackLock.withLock {
            guard let binding = callbackBindings[token], binding.device == object else { return false }
            let system = object == AudioObjectID(kAudioObjectSystemObject)
            var structural = false
            var matches = false
            for property in changes {
                let selector = property.mSelector
                if system && selector == kAudioHardwarePropertyServiceRestarted {
                    audioGeneration &+= 1
                    lastConfirmedReset = audioGeneration
                    callbackBindings = [:]
                    return true
                }
                let topology = system ? selector == kAudioHardwarePropertyDevices : Self.inputTopologySelectors.contains(selector)
                structural = structural || topology
                matches = matches || binding.matches(property)
            }
            if structural {
                topologyRevision &+= 1
                pendingNotices.topology.insert(object)
            } else if matches && confirmedControlClients.contains(token) {
                pendingNotices.controls[binding] = token
            }
            return false
        }
    }

    private func scheduleReapply() {
        let enqueue = callbackLock.withLock {
            guard wantsSystemListeners && !callbackQueued else { return false }
            callbackQueued = true
            return true
        }
        if enqueue {
            DispatchQueue.main.async { [weak self] in self?.consumeReapply() }
        }
    }

    private func consumeReapply() {
        let queued = callbackLock.withLock {
            defer { callbackQueued = false }
            return callbackQueued
        }
        if queued && (wantsMute || wantsSystemListeners) { reapplyIfNeeded() }
    }

    func syncWithPreferences() {
        let available = AppFeature.micMute.isAvailable
        let storage = DefaultsKey.micMuteShortcut
        let defaults = UserDefaults.standard
        let enabled = available && defaults.bool(forKey: DefaultsKey.micMuteShortcutEnabled)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled,
            shortcut: .saved(for: storage, fallback: .micMuteDefault), storageKey: storage)

        if available, !applyInFlight, wantsMute, !Self.releasePending, !isMuted,
           defaults.bool(forKey: DefaultsKey.micMuteActive) {
            // A persisted request has no readings from this launch.
            warning = .muteUnconfirmed
            isMuted = true
        }
        if !available && wantsMute { apply(muted: false, announce: false) }
        else { reapplyIfNeeded() }
        if !available {
            isMuted = false
            if warning == .muteUnconfirmed { warning = nil }
        }
        syncListeners()
    }

    /// The listeners exist to keep an active mute true while devices come and
    /// go, and to catch a claimed device coming back so it can be released;
    /// they live only as long as one of those is pending.
    private func syncListeners() {
        syncSystemListeners(wanted: wantsMute || isMuted || hasOutstandingClaims)
        let mode: DeviceObservation
        if wantsMute && !Self.releasePending { mode = isMuted ? .muted : .stopped }
        else { mode = .restoring }
        halQueue.async { [weak self] in
            if self?.syncDeviceListeners(mode) == true { self?.scheduleReapply() }
        }
    }

    /// Devices this app silenced and has not yet put back, present or not.
    private var hasOutstandingClaims: Bool {
        let defaults = UserDefaults.standard
        let claimed = defaults.stringArray(forKey: DefaultsKey.micMuteMutedDevices)
        if claimed?.isEmpty == false { return true }
        if Self.pendingLegacyRestore != nil { return true }
        return claimed == nil && defaults.bool(forKey: DefaultsKey.micMuteActive)
    }

    func suspend() {
        hotkey.unregister()
    }

    func toggle() {
        let muted = inputVolumeLock.withLock { inputVolumeBlocked }
        setMuted(!muted || Self.releasePending)
    }

    func setMuted(_ muted: Bool) {
        apply(muted: muted, announce: true, newMuteRequest: muted)
    }

    /// The user checked the input manually. This acknowledgement
    /// dismisses a reminder and never writes to an audio device.
    func acknowledgeManualRestore() {
        guard warning == .manualRestore else { return }
        halQueue.async { [weak self] in
            guard let self else { return }
            UserDefaults.standard.removeObject(forKey: DefaultsKey.micMuteManualCheckNeeded)
            self.refreshManualWarning()
        }
    }

    private static var needsManualCheck: Bool {
        let reminder = UserDefaults.standard.object(forKey: DefaultsKey.micMuteManualCheckNeeded)
        // An earlier build stored outstanding mixer readbacks under this key.
        return reminder as? Bool == true || (reminder as? [String: [String: Double]])?.isEmpty == false
    }

    private static func recoverFirstCaptures() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: DefaultsKey.micMuteActive) else { return }
        let ownerKey = DefaultsKey.micMuteMutedDevices
        let maps = [DefaultsKey.micMuteSavedVolumes, DefaultsKey.micMuteSavedChannelVolumes,
                    DefaultsKey.micMuteSavedControls]
        let recorded = defaults.stringArray(forKey: ownerKey)
        var known = Set(recorded ?? [])
        if recorded == nil {
            if let uid = pendingLegacyRestore?.uid { known.insert(uid) }
            // v3.4.4 wrote these maps in order. Only a contiguous prefix
            // before the first missing map can establish ownership.
            var started = false
            for key in maps {
                guard let values = defaults.dictionary(forKey: key) else { break }
                known.formUnion(values.keys)
                started = true
            }
            if started && !known.isEmpty { defaults.set(known.sorted(), forKey: ownerKey) }
        }
        for key in [DefaultsKey.micMuteSavedControls, DefaultsKey.micMuteSavedVolumes, DefaultsKey.micMuteSavedChannelVolumes] {
            guard let values = defaults.dictionary(forKey: key), !known.isSuperset(of: values.keys) else { continue }
            if !needsManualCheck { defaults.set(true, forKey: DefaultsKey.micMuteManualCheckNeeded) }
            defaults.set(values.filter { known.contains($0.key) }, forKey: key)
        }
    }

    private func refreshManualWarning() {
        DispatchQueue.main.async { [self] in
            guard !wantsMute else { return }
            // Pending device recovery owns the warning until it finishes.
            if hasOutstandingClaims || Self.releasePending {
                reapplyIfNeeded()
                return
            }
            switch (Self.needsManualCheck, warning) {
            case (true, _): warning = .manualRestore
            case (false, .manualRestore): warning = nil
            default: break
            }
        }
    }

    var inputVolumeAdjustmentLifetime: UUID? {
        guard !Self.storedMuteRequest else { return nil }
        return inputVolumeLock.withLock { inputVolumeBlocked ? nil : inputVolumeLifetime }
    }

    private struct ReleaseCheckpoint: Codable {
        var controls: [String: Double]
        let protectedChannels: [UInt32]
        let legacy: LegacyDefaultRestore?
        // This process can keep checking a submitted Set. A later process cannot tell
        // whether the user changed that control after the last inconclusive read.
        var unverified: Set<String>?

        static func decode(_ value: Any) -> Self? {
            guard let data = value as? Data else { return nil }
            return try? PropertyListDecoder().decode(Self.self, from: data)
        }

        var storedValue: Any {
            if let data = try? PropertyListEncoder().encode(self) { return data }
            return MicMuteService.changingControls
        }
    }

    private static let changingControls = "changing"

    private static func setControlRecord(_ value: Any?, for uid: String, releasing requestID: String? = nil) {
        let defaults = UserDefaults.standard
        var records = defaults.dictionary(forKey: DefaultsKey.micMuteSavedControls) ?? [:]
        guard value != nil || records[uid] != nil else { return }
        records[uid] = value
        if let requestID { records[callReleaseKey] = requestID }
        defaults.set(records, forKey: DefaultsKey.micMuteSavedControls)
    }

    private static func recoverControlRecords() {
        let store = UserDefaults.standard
        setControlRecord(nil, for: callReleaseKey)
        let handoff = DefaultsKey.micMuteMixerHandoffUID
        let released = DefaultsKey.micMuteReleasedUIDs
        if let uid = store.string(forKey: handoff) {
            requireManualRestore(for: uid)
            store.removeObject(forKey: handoff)
        }
        if let completed = store.stringArray(forKey: released) {
            if !completed.isEmpty { removeRestoreRecords(for: Set(completed)) }
            store.removeObject(forKey: released)
        }
        guard let entries = store.dictionary(forKey: DefaultsKey.micMuteSavedControls) else { return }
        for (uid, item) in entries {
            if item is Levels { continue }
            guard let saved = ReleaseCheckpoint.decode(item), saved.legacy == nil || saved.legacy?.uid == uid else {
                requireManualRestore(for: uid)
                continue
            }
            recover(saved, for: uid)
        }
    }

    private static func recover(_ checkpoint: ReleaseCheckpoint, for uid: String) {
        let store = UserDefaults.standard
        let uncertain = checkpoint.unverified ?? []
        if !uncertain.isEmpty { store.set(true, forKey: DefaultsKey.micMuteManualCheckNeeded) }
        let verified = checkpoint.controls.filter { !uncertain.contains($0.key) }
        if verified.isEmpty && checkpoint.legacy == nil { return removeRestoreRecords(for: [uid]) }

        let ownerKey = DefaultsKey.micMuteMutedDevices
        let owners = store.stringArray(forKey: ownerKey) ?? []
        if !owners.contains(uid) { store.set(owners + [uid], forKey: ownerKey) }
        let key = DefaultsKey.micMuteProtectedChannels
        var protection = store.dictionary(forKey: key) as? [String: [UInt32]] ?? [:]
        let previous = protection[uid]
        protection[uid] = checkpoint.protectedChannels.isEmpty ? nil : checkpoint.protectedChannels
        if protection[uid] != previous { store.set(protection, forKey: key) }

        let legacyKey = DefaultsKey.micMutePendingLegacyControls
        switch checkpoint.legacy {
        case let .some(value) where value != pendingLegacyRestore:
            guard let bytes = try? JSONEncoder().encode(value) else { return requireManualRestore(for: uid) }
            store.set(bytes, forKey: legacyKey)
        case .none where pendingLegacyRestore?.uid == uid: store.removeObject(forKey: legacyKey)
        default: break
        }
        // Only replace the checkpoint after the other maps agree.
        setControlRecord(verified, for: uid)
    }

    /// Called from the input manager's audio queue, never the main thread.
    /// Sharing the mute queue prevents an older gain write from reopening a
    /// microphone after the mute sweep has already silenced it.
    func withUnmutedInput(lifetime: UUID, _ adjustment: () -> Void) {
        halQueue.sync {
            guard inputVolumeAdjustmentLifetime == lifetime else { return }
            adjustment()
        }
    }

    /// Mixer writes share the serial mute queue, so at most one UID can be
    /// between a submitted edit and its result. After an exit, that result is unknown.
    func writeMixerGain(for uid: String, isCurrent: () -> Bool, write: () -> OSStatus) -> OSStatus? {
        let store = UserDefaults.standard
        let owners = store.stringArray(forKey: DefaultsKey.micMuteMutedDevices)
        let claimed = owners?.contains(uid) ?? (Self.pendingLegacyRestore?.uid == uid)
        guard isCurrent() else { return nil }
        if !claimed { return write() }

        let saved = store.dictionary(forKey: DefaultsKey.micMuteSavedControls)?[uid]
        Self.setControlRecord(Self.changingControls, for: uid)
        let result = isCurrent() ? write() : nil
        guard result == noErr else {
            Self.setControlRecord(saved, for: uid)
            return result
        }
        Self.requireManualRestore(for: uid)
        refreshManualWarning()
        return result
    }

    /// Replay the same cleanup on launch if any of these writes were interrupted.
    private static func requireManualRestore(for uid: String) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: DefaultsKey.micMuteManualCheckNeeded) as? Bool != true {
            defaults.set(true, forKey: DefaultsKey.micMuteManualCheckNeeded)
        }
        removeRestoreRecords(for: [uid])
    }

    private static func removeRestoreRecords(for uids: Set<String>) {
        let defaults = UserDefaults.standard
        if let owner = pendingLegacyRestore?.uid, uids.contains(owner) {
            defaults.removeObject(forKey: DefaultsKey.micMutePendingLegacyControls)
        }

        // An explicit empty owner list suppresses legacy ownership inference.
        let owners = DefaultsKey.micMuteMutedDevices
        let recorded = defaults.stringArray(forKey: owners)
        let retained = (recorded ?? []).filter { !uids.contains($0) }
        if recorded != retained { defaults.set(retained, forKey: owners) }

        func clearEntries(in key: String) {
            guard var entries = defaults.dictionary(forKey: key) else { return }
            let count = entries.count
            for uid in uids { entries.removeValue(forKey: uid) }
            if entries.count != count { defaults.set(entries, forKey: key) }
        }
        clearEntries(in: DefaultsKey.micMuteSavedVolumes)
        clearEntries(in: DefaultsKey.micMuteSavedChannelVolumes)
        clearEntries(in: DefaultsKey.micMuteProtectedChannels)
        clearEntries(in: DefaultsKey.micMuteSavedControls)
    }

    private func stopAudioWork() {
        updateRetries([:])
        cancelInventoryRecovery()
        syncDeviceListeners(.stopped)
    }

    /// Drain pending operations synchronously before the app can exit.
    func unmuteForTeardown() {
        pendingDiscovery = nil
        let owed = wantsMute || UserDefaults.standard.bool(forKey: DefaultsKey.micMuteActive) || hasOutstandingClaims
        guard owed || applyInFlight else {
            halQueue.sync { self.stopAudioWork() }
            return syncSystemListeners(wanted: false)
        }
        applyGeneration += 1
        let serial = applyGeneration
        applyInFlight = false
        reapplyPending = false
        wantsMute = false
        let id = UUID()
        setVolumeGate(false, request: id, renew: true)
        Self.setReleasePending(true)
        guard serial == applyGeneration else { return }
        halQueue.sync {
            self.attemptedRestores = [:]
            if owed || self.hasOutstandingClaims {
                _ = self.sweep(muted: false, audioGeneration: self.currentAudioGeneration, request: id)
            }
            self.stopAudioWork()
        }
        guard publishActive(false, generation: serial) else { return }
        let outstanding = hasOutstandingClaims
        isMuted = false
        let notice: Warning? = Self.needsManualCheck ? .manualRestore : (outstanding ? .restoreUnconfirmed : nil)
        if warning != notice {
            warning = notice
            notice?.showHUD()
        }
        setVolumeGate(false, request: UUID(), renew: true)
        syncSystemListeners(wanted: false)
        callbackLock.withLock { callbackQueued = false }
    }

    /// Silently re-asserts the wanted state; used when the set of input
    /// devices, or the default one, changes underneath us. Unmuted, the same
    /// change is the moment a device this app still has to release may have
    /// come back.
    private func reapplyIfNeeded() {
        if applyInFlight {
            reapplyPending = true
            return
        }
        if wantsMute {
            apply(muted: true, announce: false, followingCallApps: true)
        } else if hasOutstandingClaims || Self.releasePending {
            apply(muted: false, announce: false)
        }
    }

    private func callAppOpenings(in inventory: inout InputInventory?, owned: Set<String>,
                                 notices: ControlNotices, read: ControlReader,
                                 readings: inout [InputDevice: InputControls]) -> ControlNotices {
        // Keep only openings seen on both sides of the process query.
        // Even devices without an event supply a fresh baseline for mute.
        func sample(_ device: InputDevice, events: ControlNotices) -> ControlNotices {
            guard let baseline = quietInputs[device], owned.contains(device.uid) else { return [:] }
            let state = Self.inputControls(device.id, readSwitch: true, read: read)
            readings[device] = state
            guard state.opened(since: baseline) else { return [:] }
            var valid = ControlNotices()
            for (key, token) in events where key.device == device.id {
                guard let installed = deviceListeners[key], installed.uid == device.uid,
                      installed.lifetime.client == token, installed.lifetime.isCurrent(observationGeneration),
                      key.wasClosed(in: baseline), let value = read(device.id, key.address) else { continue }
                let open = key.selector == kAudioDevicePropertyMute
                    ? state.muteSwitch == 0 && value == 0
                    : state.gain == .audible && value > Double(MicMuteSupport.residualGainLimit)
                if open { valid[key] = token }
            }
            return valid
        }
        var first = [InputDevice: ControlNotices]()
        for input in inventory?.devices ?? [] {
            let valid = sample(input, events: notices)
            if !valid.isEmpty { first[input] = valid }
        }
        guard !first.isEmpty else { return [:] }
        let recording = Self.devicesCapturedByOtherProcesses()
        inventory = identifiedInventory()
        return (inventory?.devices ?? []).reduce(into: ControlNotices()) { accepted, input in
            guard recording.contains(input.id), let prior = first[input] else { return }
            accepted.merge(sample(input, events: prior)) { original, _ in original }
        }
    }

    // MARK: - Applying

    /// Only an explicit release can start these checks. Keep the identities
    /// observed during that mute, before retiring its control listeners.
    private struct ReleaseDiscovery {
        let inputs: Set<InputDevice>
        let audioGeneration: UInt64
        let attempt: Int
        var unconfirmed: Set<String> = []

        func retry(in inventory: InputInventory?, claims: [String], controls: [String: [String: Double]]?) -> Self? {
            guard attempt < 2, let controls else { return nil }
            if let inventory, inventory.unresolvedIDs.isEmpty { return nil }

            let owners = Set(claims)
            let byUID = Dictionary(grouping: inputs, by: \.uid)
            var deferred = Set<InputDevice>()
            for (uid, matches) in byUID where owners.contains(uid) {
                guard matches.count == 1, let input = matches.first,
                      let saved = controls[uid], !saved.isEmpty,
                      saved.keys.allSatisfy({ MicMuteService.controlAddress($0) != nil }) else { continue }
                // On a partial retry a readable device may still have a duplicate
                // UID among the unresolved inputs. A known disconnect can wait.
                if let inventory, !inventory.unresolvedIDs.contains(input.id) {
                    guard attempt > 0, inventory.devices.contains(input) else { continue }
                }
                deferred.insert(input)
            }
            guard !deferred.isEmpty else { return nil }
            return Self(inputs: deferred, audioGeneration: audioGeneration, attempt: attempt + 1)
        }
    }

    /// Main-thread intent captured before queueing any device work.
    private struct SweepRequest {
        let id: UUID
        let generation: Int
        let mute: Bool
        let fresh: Bool
        let manualRelease: Bool
        let announce: Bool
        let follow: Bool
        let wasMuted: Bool
        let discovery: ReleaseDiscovery?
    }

    private func setVolumeGate(_ blocked: Bool, request: UUID, renew: Bool) {
        inputVolumeLock.withLock {
            sweepRequest = request
            inputVolumeBlocked = blocked
            if renew { inputVolumeLifetime = request }
        }
    }

    private func apply(muted requestedMute: Bool, announce: Bool, followingCallApps: Bool = false,
                       newMuteRequest: Bool = false, discovery: ReleaseDiscovery? = nil) {
        let manual = announce && !requestedMute && wantsMute && !Self.releasePending
        applyInFlight = true
        reapplyPending = false
        let id = UUID()
        let mute = requestedMute && (newMuteRequest || !Self.releasePending)
        setVolumeGate(mute, request: id, renew: mute)
        wantsMute = mute
        applyGeneration += 1
        let serial = applyGeneration
        if newMuteRequest { UserDefaults.standard.set(id.uuidString, forKey: DefaultsKey.micMuteReleasePending) }
        if !requestedMute { Self.setReleasePending(true) }
        // Defaults observers can synchronously replace this request.
        guard serial == applyGeneration else { return }
        let job = SweepRequest(id: id, generation: serial, mute: mute, fresh: newMuteRequest,
                               manualRelease: manual, announce: announce, follow: followingCallApps,
                               wasMuted: isMuted && AppFeature.micMute.isAvailable, discovery: discovery)
        if !wantsSystemListeners && (mute || hasOutstandingClaims) { syncSystemListeners(wanted: true) }
        halQueue.async { [weak self] in self?.execute(job) }
    }

    private func execute(_ job: SweepRequest) {
        let connection = currentAudioGeneration
        var discovery = job.discovery
        if let old = discovery, old.audioGeneration != connection {
            DispatchQueue.main.async {
                if self.applyGeneration == job.generation { self.apply(muted: self.wantsMute, announce: false) }
            }
            return
        }
        let enforcing = job.mute && !Self.releasePending
        if enforcing && job.fresh && inputVolumeLock.withLock({ sweepRequest == job.id }) {
            Self.recoverControlRecords()
        }
        if enforcing || job.announce { attemptedRestores = [:] }
        if job.manualRelease {
            // Keep identities before replacing subscriptions.
            discovery = ReleaseDiscovery(inputs: claimedInputs, audioGeneration: connection, attempt: 0,
                                         unconfirmed: Set(unverifiedWrites.values.map(\.uid)))
        }
        if !enforcing { syncDeviceListeners(.restoring) }
        let retain = enforcing && job.wasMuted
        let first = enforcing && observedInputs == nil
        var result = sweep(muted: enforcing, audioGeneration: connection, request: job.id,
                           followingCallApps: job.follow, keepRetriesIfUnmuteFails: retain, discovery: discovery)
        let muted = enforcing && !result.followedCallApp
        let observe = result.applied ? muted : retain
        if syncDeviceListeners(observe ? .muted : .restoring) { result.checkNewInputs = true }
        if first && muted { verifyRegistration(&result, connection: connection, request: job.id) }
        DispatchQueue.main.async { [result] in
            self.finish(result, muted: muted, announce: job.announce, generation: job.generation,
                        audioGeneration: connection)
        }
    }

    private func verifyRegistration(_ result: inout MuteOutcome, connection: UInt64, request: UUID) {
        guard !Self.releasePending, !result.quietInputs.isEmpty || !Self.readingsStillHold(result),
              connection == currentAudioGeneration, inputVolumeLock.withLock({ sweepRequest == request }) else { return }
        let verified = sweep(muted: true, audioGeneration: connection, request: request)
        result.confirmedInputRevision = Self.readingsStillHold(verified) ? verified.confirmedInputRevision : nil
        result.failed = verified.failed
        if verified.checkNewInputs { result.checkNewInputs = true }
    }

    private typealias Levels = [String: Double]
    private typealias Snapshots = [String: Levels]

    // One transaction per serial sweep. Keep the initial state separate from
    // the journal that is updated around each potentially effective HAL write.
    private final class RestoreJournal {
        private let store = UserDefaults.standard
        let volumes: Levels?
        let channels: Snapshots?
        let controls: Snapshots?
        let protection: [String: [UInt32]]
        let owners: [String]?
        var checkpoints: [String: ReleaseCheckpoint]
        private var tracked: [String]?
        private var rollbackOwners: [String]?
        private var snapshots: Snapshots?
        private var checkpointed = false

        init() {
            volumes = store.dictionary(forKey: DefaultsKey.micMuteSavedVolumes) as? Levels
            channels = store.dictionary(forKey: DefaultsKey.micMuteSavedChannelVolumes) as? Snapshots
            let raw = store.dictionary(forKey: DefaultsKey.micMuteSavedControls)
            var live = [String: ReleaseCheckpoint]()
            controls = raw.map { records in
                var targets = Snapshots()
                for (uid, value) in records {
                    if let saved = ReleaseCheckpoint.decode(value) {
                        live[uid] = saved
                        targets[uid] = saved.controls
                    } else { targets[uid] = value as? Levels }
                }
                return targets
            }
            checkpoints = live
            protection = store.dictionary(forKey: DefaultsKey.micMuteProtectedChannels) as? [String: [UInt32]] ?? [:]
            owners = store.stringArray(forKey: DefaultsKey.micMuteMutedDevices)
            tracked = owners
            rollbackOwners = owners
            snapshots = controls
        }

        func checkpoint(_ value: Any, for uid: String, releasing id: String? = nil) {
            MicMuteService.setControlRecord(value, for: uid, releasing: id)
            checkpointed = true
        }

        private func publishOwners(_ list: [String]?) {
            // nil predates UID tracking. [] explicitly records no claims.
            guard list != tracked else { return }
            let key = DefaultsKey.micMuteMutedDevices
            if let list { store.set(list, forKey: key) }
            else { store.removeObject(forKey: key) }
            tracked = list
        }

        private func publishControls(_ updated: Snapshots?, force: Bool = false) {
            guard force || updated != snapshots else { return }
            let key = DefaultsKey.micMuteSavedControls
            let release = MicMuteService.releasedRequestID
            defer { snapshots = updated }
            guard updated != nil || release != nil else { return store.removeObject(forKey: key) }
            var records: [String: Any] = updated ?? [:]
            records[MicMuteService.callReleaseKey] = release
            for (uid, var saved) in checkpoints {
                guard let levels = updated?[uid], let pending = saved.unverified else { continue }
                let outstanding = pending.intersection(levels.keys)
                if outstanding.isEmpty { continue }
                saved.controls = levels
                saved.unverified = outstanding
                records[uid] = saved.storedValue
            }
            store.set(records, forKey: key)
        }

        func claim(_ uid: String, startingWith initial: [String]) {
            if tracked?.contains(uid) == true { return }
            let list = tracked ?? initial
            publishOwners(list.contains(uid) ? list : list + [uid])
        }

        func capture(_ device: InputDevice, levels: Levels, initial: [String], legacy: String?,
                     active: Bool, isCurrent: (InputDevice) -> Bool) -> Bool {
            let uid = device.uid
            if snapshots?[uid] == levels && tracked?.contains(uid) == true { return true }
            guard isCurrent(device) else { return false }
            if tracked == nil {
                rollbackOwners = initial
                if let legacy, !initial.contains(legacy) { rollbackOwners?.append(legacy) }
                publishOwners(rollbackOwners)
            }
            var next = snapshots ?? [:]
            next[uid] = levels
            publishControls(next)
            if active { claim(uid, startingWith: initial) }
            return true
        }

        func settle(_ result: MuteOutcome?, protection next: [String: [UInt32]]?,
                    previous: LegacyDefaultRestore?, pending: LegacyDefaultRestore?) {
            guard let result else {
                publishOwners(rollbackOwners)
                publishControls(controls, force: checkpointed)
                return
            }
            // A UID without a snapshot once meant a closed native switch.
            // Retire rejected provisional owners before removing snapshots.
            if let tracked, tracked != rollbackOwners {
                let keep = Set(rollbackOwners ?? []).union(result.mutedDevices)
                publishOwners(tracked.filter(keep.contains))
            }
            if let next, next != protection { store.set(next, forKey: DefaultsKey.micMuteProtectedChannels) }
            if !checkpointed { publishControls(result.savedControls) }
            if previous != pending {
                let key = DefaultsKey.micMutePendingLegacyControls
                if let pending {
                    if let data = try? JSONEncoder().encode(pending) { store.set(data, forKey: key) }
                } else { store.removeObject(forKey: key) }
            }
            publishOwners(result.mutedDevices)
            if volumes != result.savedVolumes { store.set(result.savedVolumes, forKey: DefaultsKey.micMuteSavedVolumes) }
            if channels != result.savedChannelVolumes {
                store.set(result.savedChannelVolumes, forKey: DefaultsKey.micMuteSavedChannelVolumes)
            }
            let obsolete = DefaultsKey.micMuteSavedVolume
            if store.object(forKey: obsolete) != nil { store.removeObject(forKey: obsolete) }
            // A restart before this point must still see the checkpoint.
            if checkpointed { publishControls(result.savedControls, force: true) }
        }

        func recoverClaims() -> (claims: [String], controls: Snapshots, manual: Bool) {
            var candidates = owners ?? []
            if let owners, store.bool(forKey: DefaultsKey.micMuteActive) {
                var known = Set((controls ?? [:]).keys)
                known.formUnion((channels ?? [:]).keys)
                known.formUnion((volumes ?? [:]).keys)
                candidates += known.subtracting(owners).sorted()
            }
            var recovered = controls ?? [:]
            var manual = false
            let claims = candidates.filter { uid in
                if var exact = controls?[uid] {
                    // An unqualified zero cannot distinguish the two master gains.
                    if exact.removeValue(forKey: "0") != nil {
                        manual = true
                        recovered[uid] = exact
                    }
                    return !exact.isEmpty
                }
                let scalar = volumes?[uid] != nil
                guard scalar || channels?[uid] != nil else { return true }
                if scalar { manual = true }
                let valid = (channels?[uid] ?? [:]).filter { key, value in
                    guard MicMuteService.legacyElement(key, level: value) != nil else {
                        manual = true
                        return false
                    }
                    return true
                }
                if valid.isEmpty { return false }
                recovered[uid] = valid
                return true
            }
            return (claims, recovered, manual)
        }
    }

    private static func legacyElement(_ key: String, level: Double) -> UInt32? {
        guard (0...1).contains(level), let element = UInt32(key), element != 0,
              String(element) == key else { return nil }
        return element
    }

    private func beginObservation(_ generation: UInt64, owners: [String]?) {
        guard observationGeneration != generation else { return }
        if callbackLock.withLock({ lastConfirmedReset }) > observationGeneration { attemptedRestores = [:] }
        quietInputs = [:]
        unverifiedWrites = [:]
        observedInputs = []
        claimedInputs = []
        topologyGaps = []
        observedDeviceListChange = nil
        updateRetries([:])
        observationGeneration = generation
        cancelInventoryRecovery()
        inventoryRetryIndex = 0
        missingInputUIDs = Set(owners ?? [])
        missingInputUIDs.formUnion(deviceListeners.values.map { $0.uid })
    }

    private func reconcileSilence(_ outcome: inout MuteOutcome, muted: Bool, retainOnFailure: Bool,
                                  inventory: InputInventory?, devices: [InputDevice], revision: UInt64,
                                  renewing: Bool) {
        if muted {
            if !outcome.applied && !outcome.mutedDevices.isEmpty {
                outcome.applied = true
                outcome.failed = true
            }
            if !outcome.failed, let inventory {
                outcome.failed = !Self.coversInventory(inventory, confirmed: outcome.confirmedInputs)
                if outcome.applied && !outcome.failed && inventory.unresolvedIDs.isEmpty {
                    outcome.confirmedInputRevision = revision
                }
            }
            outcome.checkNewInputs = renewing
            quietInputs = outcome.quietInputs.filter { observedInputs?.contains($0.key) == true }
            return
        }
        guard !outcome.applied && retainOnFailure else {
            quietInputs = [:]
            unverifiedWrites = [:]
            observedInputs = nil
            observedDeviceListChange = nil
            return
        }
        // A rejected call release may still have opened one channel.
        var silent = [InputDevice: InputControls]()
        for device in devices {
            let current = Self.inputControls(device.id, readSwitch: true)
            if current.isSilenced { silent[device] = current }
        }
        quietInputs = silent.filter { quietInputs[$0.key] != nil }
        guard let inventory, !devices.isEmpty, inventory.unresolvedIDs.isEmpty,
              Self.coversInventory(inventory, confirmed: Set(silent.keys)) else { return }
        outcome.confirmedInputRevision = revision
    }

    /// Always read preferences on the serial queue after earlier writes have settled.
    private func sweep(muted requestedMute: Bool, audioGeneration: UInt64, request: UUID,
                       followingCallApps: Bool = false, keepRetriesIfUnmuteFails: Bool = false,
                       discovery: ReleaseDiscovery? = nil,
                       canRescan: Bool = true) -> MuteOutcome {
        let defaults = UserDefaults.standard
        let muteRequestID = followingCallApps ? Self.muteRequestID : nil
        let journal = RestoreJournal()
        let mutedDevices = journal.owners
        let owners = mutedDevices.map(Set.init)
        let savedControls = journal.controls
        beginObservation(audioGeneration, owners: mutedDevices)
        let (revision, notices) = callbackLock.withLock {
            let batch = pendingNotices
            pendingNotices = InputNotices(topology: requestedMute ? [] : batch.topology)
            return (topologyRevision, batch)
        }
        let protectClaims = !requestedMute && discovery?.attempt != 0
        var inventory = identifiedInventory(deferredClaims: protectClaims ? owners ?? [] : [])
        let renewingListeners = requestedMute && observeTopology(revision: revision, objects: notices.topology)
        // Re-evaluate after each process query, which can replace the inventory.
        var devices: [InputDevice] {
            let live = inventory?.devices ?? []
            guard let discovery, discovery.attempt > 0 else { return live }
            guard inventory?.unresolvedIDs.isEmpty == true else { return [] }
            return live.filter {
                owners?.contains($0.uid) == true && savedControls?[$0.uid]?.isEmpty == false
                    && discovery.inputs.contains($0)
            }
        }
        let trackControls = requestedMute && defaults.bool(forKey: DefaultsKey.micMuteFollowCallApps)
            && canFollowCallApps(in: audioGeneration)
        var (initialClaims, recovered, requiresManualCheck) = journal.recoverClaims()
        let eligible = owners == nil ? nil : Set(initialClaims)
        func claimed<Value>(_ records: [String: Value]?) -> [String: Value] {
            let entries = records ?? [:]
            guard let eligible else { return entries }
            return entries.filter { eligible.contains($0.key) }
        }
        let initialVolumes = claimed(journal.volumes)
        let initialChannelVolumes = claimed(journal.channels)
        var protectedChannels = claimed(journal.protection)
        var initialControls = claimed(recovered)
        let pending = Self.pendingLegacyRestore
        var remaining = pending
        // Never associate a pre-UID default with the first device seen today.
        if let uid = pending?.uid {
            if owners?.contains(uid) == false {
                remaining = nil
            } else if var legacy = pending, let input = devices.first(where: { $0.uid == uid }) {
                let resolved = legacy.resolve(on: input.id)
                if Self.inputUID(of: input.id) == uid {
                    remaining = legacy.isPending ? legacy : nil
                    for (key, value) in resolved where initialControls[uid]?[key] == nil {
                        initialControls[uid, default: [:]][key] = value
                    }
                    if remaining == nil && initialControls[uid] == nil { initialClaims.removeAll { $0 == uid } }
                    else if !initialClaims.contains(uid) { initialClaims.append(uid) }
                }
            }
        } else if pending != nil || (owners == nil && defaults.bool(forKey: DefaultsKey.micMuteActive)) {
            remaining = nil
            requiresManualCheck = true
        }
        var evidence = notices.controls
        var checksLeft = trackControls && followingCallApps && observedInputs?.isEmpty == false ? 3 : 0
        var invalidated = false
        var follow = false
        func sameConnection(_ input: InputDevice) -> Bool {
            guard Self.inputUID(of: input.id) == input.uid else { return false }
            return callbackLock.withLock { self.audioGeneration == audioGeneration && topologyRevision == revision }
        }
        func isCurrent(_ input: InputDevice) -> Bool {
            if invalidated { return false }
            let permitted = !requestedMute || follow || !Self.releasePending
            let valid = permitted && sameConnection(input) && inputVolumeLock.withLock { sweepRequest == request }
            invalidated = !valid
            return valid
        }

        // Paused tokens belong to this sweep only. Newly installed tokens
        // must wait for their own verified read before supplying evidence.
        var suspended = ControlNotices()
        var writeObservers: [InputDevice: Set<UnsafeMutableRawPointer>]?
        var checking = false
        func confirmSilence(_ key: DeviceListener) {
            callbackLock.withLock {
                guard audioGeneration == self.audioGeneration, topologyRevision == revision,
                      audioGeneration == listObservationGeneration, !resetObservationMissing else { return }
                unverifiedWrites[key] = nil
                if !checking || unverifiedWrites.keys.contains(where: { $0.device == key.device }) { return }
                if let token = suspended.removeValue(forKey: key), callbackBindings[token] == key {
                    confirmedControlClients.insert(token)
                }
            }
        }
        func readForMute(_ id: AudioDeviceID, _ address: AudioObjectPropertyAddress) -> Double? {
            guard let value = Self.controlValue(of: id, at: address) else { return nil }
            if !suspended.isEmpty || !unverifiedWrites.isEmpty {
                let key = Self.listener(id, address)
                if key.isClosed(value), suspended[key] != nil || unverifiedWrites[key] != nil { confirmSilence(key) }
            }
            return value
        }
        // Caller holds callbackLock. A master setter can affect every alias.
        func pause(_ id: AudioDeviceID, except quiet: Set<DeviceListener>) {
            for token in confirmedControlClients {
                guard let key = callbackBindings[token] else {
                    confirmedControlClients.remove(token)
                    continue
                }
                if key.device == id && !quiet.contains(key) {
                    suspended[key] = token
                    confirmedControlClients.remove(token)
                }
            }
        }
        func didWrite(_ key: DeviceListener, matchedTarget: Bool) {
            if matchedTarget {
                if suspended[key] != nil || unverifiedWrites[key] != nil { confirmSilence(key) }
                return
            }
            if let input = devices.first(where: { $0.id == key.device }) {
                if writeObservers == nil { writeObservers = installedControlClients() }
                unverifiedWrites[key] = UnverifiedWrite(uid: input.uid, observers: writeObservers?[input] ?? [])
            }
            callbackLock.withLock {
                pause(key.device, except: [])
                pendingNotices.controls = pendingNotices.controls.filter { $0.key.device != key.device }
            }
        }
        func verifiedQuiet(_ input: InputDevice, _ state: InputControls) -> Bool {
            // A closed master can short-circuit the normal channel read.
            for (key, pending) in unverifiedWrites where key.device == input.id && pending.uid == input.uid {
                _ = readForMute(input.id, key.address)
                guard unverifiedWrites[key] == nil else { return false }
            }
            guard observedInputs?.contains(input) == true, quietInputs[input] == nil || !checking else { return true }
            quietInputs[input] = state
            confirmQuietControls(revision: revision, adding: input)
            return true
        }
        func takeLateNotices(beforeWriting key: DeviceListener? = nil, quiet: Set<DeviceListener>? = nil,
                             checking: Bool = true) -> ControlNotices {
            let token = key.flatMap { deviceListeners[$0]?.lifetime.client }
            return callbackLock.withLock {
                if key != nil && (self.audioGeneration != audioGeneration || topologyRevision != revision) {
                    invalidated = true
                    return [:]
                }
                guard checking else { return [:] }
                let events = pendingNotices.controls
                pendingNotices.controls = [:]
                if !events.isEmpty {
                    // At the budget limit, re-establish silence from fresh readings.
                    if checksLeft == 0 { confirmedControlClients.removeAll() }
                    return events
                }
                if let key {
                    if let quiet { pause(key.device, except: quiet) }
                    if let token, confirmedControlClients.remove(token) != nil { suspended[key] = token }
                }
                return [:]
            }
        }
        var partial: MuteOutcome?
        var callOpenings: Set<DeviceListener> = []
        var committedCallRelease = false

        func acceptCallRelease() -> String? {
            guard follow && !committedCallRelease, let muteRequestID else { return nil }
            return inputVolumeLock.withLock {
                guard sweepRequest == request else { return nil }
                inputVolumeBlocked = false
                committedCallRelease = true
                return muteRequestID
            }
        }
        func recordReleaseProgress(_ uid: String, _ residual: [String: Double], _ protection: [UInt32]?,
                                   _ unverified: Set<String>, _ wrote: Bool, _ opened: Bool) {
            let released = opened ? acceptCallRelease() : nil
            let changed = residual != savedControls?[uid] || protection != journal.protection[uid]
                || unverified != (journal.checkpoints[uid]?.unverified ?? [])
                || (pending?.uid == uid && remaining != pending)
            guard wrote || changed || released != nil else { return }
            let entry = ReleaseCheckpoint(controls: residual, protectedChannels: protection ?? [],
                                          legacy: remaining?.uid == uid ? remaining : nil,
                                          unverified: unverified.isEmpty ? nil : unverified)
            journal.checkpoints[uid] = unverified.isEmpty ? nil : entry
            journal.checkpoint(entry.storedValue, for: uid, releasing: released)
        }
        var outcome: MuteOutcome
        let continuingMute = defaults.bool(forKey: DefaultsKey.micMuteActive)
        func claimCapture(_ device: InputDevice) {
            journal.claim(device.uid, startingWith: initialClaims)
        }
        func captureControls(_ device: InputDevice, _ snapshot: Levels) -> Bool {
            journal.capture(device, levels: snapshot, initial: initialClaims, legacy: remaining?.uid,
                            active: continuingMute, isCurrent: isCurrent)
        }
        let initial = MuteOutcome(applied: false, savedVolumes: initialVolumes,
                                  savedChannelVolumes: initialChannelVolumes, savedControls: initialControls,
                                  mutedDevices: initialClaims)
        let authorization = MuteAuthorization(
            isCurrent: isCurrent, capture: captureControls, claim: claimCapture,
            beforeWrite: { property, quiet in
                evidence = takeLateNotices(beforeWriting: property, quiet: quiet, checking: checking)
                return evidence.isEmpty && !invalidated
            }, didWrite: didWrite, verifiedQuiet: verifiedQuiet
        )

        // One budget covers both detection and deliveries racing a setter.
        // With the budget exhausted a final pass enforces mute unconditionally.
        while true {
            var readings = [InputDevice: InputControls]()
            checking = checksLeft > 0
            if checking {
                checksLeft -= 1
                let candidates = callAppOpenings(in: &inventory, owned: owners ?? [], notices: evidence,
                                                 read: readForMute, readings: &readings)
                evidence = takeLateNotices()
                guard evidence.isEmpty else {
                    evidence.merge(candidates) { newer, _ in newer }
                    continue
                }
                if !candidates.isEmpty, defaults.bool(forKey: DefaultsKey.micMuteFollowCallApps),
                   inputVolumeLock.withLock({ sweepRequest == request }),
                   canFollowCallApps(in: audioGeneration, revision: revision) {
                    follow = true
                    callOpenings = Set(candidates.keys)
                }
            }
            var source = partial ?? initial
            let currentDevices = devices
            if source.classify(currentDevices, pendingUID: remaining?.uid, isCurrent: isCurrent) {
                requiresManualCheck = true
            }
            if requiresManualCheck && defaults.object(forKey: DefaultsKey.micMuteManualCheckNeeded) as? Bool != true {
                defaults.set(true, forKey: DefaultsKey.micMuteManualCheckNeeded)
            }

            if requestedMute && !follow {
                // A pending legacy master may still alias the modern gains.
                let inputs = currentDevices.filter { $0.uid != remaining?.uid }
                outcome = Self.mute(inputs, retries: partial?.retries ?? retries, now: uptime(),
                                    savedVolumes: source.savedVolumes, savedChannelVolumes: source.savedChannelVolumes,
                                    savedControls: source.savedControls, mutedDevices: source.mutedDevices,
                                    trackControls: trackControls, readings: readings,
                                    read: readForMute, authorize: authorization)
                if invalidated {
                    partial = outcome
                    break
                }
                guard checking else { break }
                if evidence.isEmpty { evidence = takeLateNotices() }
                guard !evidence.isEmpty else { break }
                partial = outcome
                continue
            }

            // Drop budgets only for confirmed removals.
            if let inventory {
                let connected = Set(inventory.devices)
                attemptedRestores = attemptedRestores.filter { device, _ in
                    inventory.unresolvedIDs.contains(device.id) || connected.contains(device)
                }
            }
            let inputs = currentDevices.filter { $0.uid != remaining?.uid || source.savedControls[$0.uid] != nil }
            outcome = Self.unmute(inputs, savedVolumes: source.savedVolumes,
                                  savedChannelVolumes: source.savedChannelVolumes, savedControls: source.savedControls,
                                  mutedDevices: source.mutedDevices, protectedChannels: &protectedChannels,
                                  attempts: &attemptedRestores, now: uptime(), callOpenings: callOpenings,
                                  unverifiedControls: journal.checkpoints.compactMapValues(\.unverified),
                                  willWrite: { journal.checkpoint(Self.changingControls, for: $0) },
                                  didCheck: recordReleaseProgress, isCurrent: isCurrent, canVerify: sameConnection)
            if follow && !outcome.applied && inputVolumeLock.withLock({ sweepRequest == request }) {
                // Keep the pre-mute mix for a rejected call release.
                outcome.savedControls.merge(source.savedControls) { _, saved in saved }
            }
            outcome.followedCallApp = follow
            break
        }
        let muted = requestedMute && !follow
        outcome.requiresManualLegacyRestore = requiresManualCheck
        if let uid = remaining?.uid {
            if !outcome.mutedDevices.contains(uid) { outcome.mutedDevices.append(uid) }
            outcome.failed = true
            if muted { outcome.applied = true }
        }
        reconcileSilence(&outcome, muted: muted, retainOnFailure: keepRetriesIfUnmuteFails,
                         inventory: inventory, devices: devices, revision: revision, renewing: renewingListeners)
        if outcome.applied && !invalidated && audioGeneration == currentAudioGeneration, let id = acceptCallRelease() {
            journal.checkpoint(id, for: Self.callReleaseKey)
        }
        let releaseInterrupted = follow && !committedCallRelease && !outcome.applied
            && (invalidated || audioGeneration != currentAudioGeneration) && inputVolumeLock.withLock({ sweepRequest == request })
        let restored = !muted && (outcome.savedControls != (savedControls ?? [:]) || protectedChannels != journal.protection)
        let keep = outcome.applied || partial != nil || remaining != pending || requiresManualCheck || restored
        let record = !releaseInterrupted && keep ? outcome : partial
        if let record {
            let owed = Set(record.mutedDevices)
            if muted, let inventory {
                let uncertain = inventory.unresolvedIDs.union(inventory.inactiveIDs)
                claimedInputs = claimedInputs.filter { uncertain.contains($0.id) && owed.contains($0.uid) }
                claimedInputs.formUnion(inventory.devices.filter { owed.contains($0.uid) })
            } else {
                claimedInputs = claimedInputs.filter { owed.contains($0.uid) }
            }
        }
        journal.settle(record, protection: releaseInterrupted ? nil : protectedChannels,
                       previous: pending, pending: remaining)
        // The old UID's snapshot is durable before the replacement is enumerated.
        // Limit this immediate retry even when a driver keeps changing its identity.
        if invalidated, canRescan, audioGeneration == currentAudioGeneration,
           inputVolumeLock.withLock({ sweepRequest == request }) {
            if requestedMute && !follow { updateRetries(outcome.retries) }
            var fresh = sweep(muted: requestedMute && !committedCallRelease && !Self.releasePending,
                              audioGeneration: audioGeneration, request: request,
                              followingCallApps: followingCallApps,
                              keepRetriesIfUnmuteFails: keepRetriesIfUnmuteFails, discovery: discovery, canRescan: false)
            if committedCallRelease {
                fresh.followedCallApp = true
                fresh.applied = true
            } else if !follow && !fresh.followedCallApp && outcome.applied {
                fresh.applied = true
            }
            return fresh
        }
        if releaseInterrupted {
            outcome.followedCallApp = false
            return outcome
        }
        if let discovery {
            reconcileDiscovery(discovery, present: devices, outcome: &outcome)
        }
        let rejected = !muted && !outcome.applied && keepRetriesIfUnmuteFails
        if rejected {
            if follow { scheduleReapply() }
        } else {
            let retry = outcome.applied || keepRetriesIfUnmuteFails
            updateRetries(retry ? outcome.retries : [:], restoreDeadline: outcome.restoreRetryDeadline)
        }
        guard audioGeneration == currentAudioGeneration else { return outcome }
        let wanted = muted || !outcome.mutedDevices.isEmpty
        updateInventoryRecovery(inventory, wanted: wanted, generation: audioGeneration)
        if inventoryRetryWork == nil {
            outcome.discovery = discovery?.retry(in: inventory, claims: outcome.mutedDevices, controls: savedControls)
        }
        return outcome
    }

    private func reconcileDiscovery(_ discovery: ReleaseDiscovery, present: [InputDevice],
                                    outcome: inout MuteOutcome) {
        // An ignored setter and a user-closed control look identical after
        // a disconnect. Require a manual check instead of opening either.
        let missing = discovery.unconfirmed.subtracting(present.map(\.uid)).intersection(outcome.mutedDevices)
        if !missing.isEmpty {
            missing.forEach { Self.requireManualRestore(for: $0) }
            outcome.mutedDevices.removeAll(where: missing.contains)
            claimedInputs = claimedInputs.filter { !missing.contains($0.uid) }
        }
        guard discovery.attempt > 0, let pending = retryDeadline, !attemptedRestores.isEmpty else { return }
        outcome.restoreRetryDeadline = min(pending, outcome.restoreRetryDeadline ?? pending)
    }

    private func updateInventoryRecovery(_ inventory: InputInventory?, wanted: Bool, generation: UInt64) {
        guard let index = inventoryRetryIndex else { return }
        if let inventory { missingInputUIDs.subtract(inventory.devices.map(\.uid)) }
        let complete = inventory?.devices.isEmpty == false && inventory?.unresolvedIDs.isEmpty == true
            && missingInputUIDs.isEmpty
        if complete || !wanted { return cancelInventoryRecovery() }
        if inventoryRetryWork != nil { return }
        guard Self.recoveryDelays.indices.contains(index) else { return cancelInventoryRecovery() }
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.inventoryRetryWork = nil
            if generation == self.currentAudioGeneration { self.scheduleReapply() }
        }
        inventoryRetryIndex = index + 1
        inventoryRetryWork = timer
        halQueue.asyncAfter(deadline: .now() + Self.recoveryDelays[index], execute: timer)
    }

    private func cancelInventoryRecovery() {
        inventoryRetryWork?.cancel()
        inventoryRetryWork = nil
        inventoryRetryIndex = nil
        missingInputUIDs.removeAll()
    }

    /// A driver may become writable without another notification. Retry on
    /// the audio queue, keeping a single timer for the earliest due device.
    private func updateRetries(_ updated: ControlRetries, restoreDeadline: TimeInterval? = nil) {
        retries = updated
        let earliest = restoreDeadline ?? updated.values.lazy.flatMap { $0.values }.compactMap(\.scheduledDeadline).min()
        if retryDeadline == earliest { return }
        retryWork?.cancel()
        retryDeadline = earliest
        retryWork = earliest.map { _ in
            DispatchWorkItem { [weak self] in
                self?.retryDeadline = nil
                self?.retryWork = nil
                self?.scheduleReapply()
            }
        }
        if let earliest, let retryWork {
            halQueue.asyncAfter(deadline: .now() + max(0, earliest - uptime()), execute: retryWork)
        }
    }

    private func scheduleDiscovery(_ check: ReleaseDiscovery, connection: UInt64) {
        guard let lifetime = inputVolumeAdjustmentLifetime else { return }
        let delay = Self.recoveryDelays[check.attempt - 1]
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let retry = { [weak self] in
                guard let self, !self.wantsMute, Self.releasePending, self.hasOutstandingClaims,
                      connection == self.currentAudioGeneration, lifetime == self.inputVolumeAdjustmentLifetime else { return }
                self.apply(muted: false, announce: false, discovery: check)
            }
            if self.applyInFlight { self.pendingDiscovery = retry }
            else { retry() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func publish(_ outcome: MuteOutcome, muted: Bool, generation: Int, connection: UInt64) -> Bool {
        let accepted = outcome.applied || (!muted && !outcome.followedCallApp)
        let active = accepted ? muted : isMuted
        wantsMute = active
        inputVolumeLock.withLock { inputVolumeBlocked = active }
        if !accepted {
            if active { return true }
            guard publishActive(false, generation: generation) else { return false }
            if hasOutstandingClaims { reapplyPending = true }
            else { syncSystemListeners(wanted: false) }
            return true
        }
        if active != isMuted { isMuted = active }
        guard publishActive(active, generation: generation) else { return false }
        if outcome.followedCallApp { halQueue.async { Self.setControlRecord(nil, for: Self.callReleaseKey) } }
        syncListeners()
        if let check = outcome.discovery { scheduleDiscovery(check, connection: connection) }
        return true
    }

    private func warningFor(_ outcome: MuteOutcome, muted: Bool, confirmed: Bool) -> Warning? {
        if isMuted { return confirmed ? nil : .muteUnconfirmed }
        if outcome.requiresManualLegacyRestore || Self.needsManualCheck { return .manualRestore }
        if outcome.restoreAttemptsExhausted { return .restoreExhausted }
        return (!muted && outcome.failed) || hasOutstandingClaims ? .restoreUnconfirmed : nil
    }

    private func report(_ outcome: MuteOutcome, muted: Bool, confirmed: Bool, announce: Bool) {
        let failed = outcome.failed || (muted && !confirmed)
        let next = warningFor(outcome, muted: muted, confirmed: confirmed)
        let changed = warning != next
        if changed { warning = next }
        if (changed && warning != nil) || (failed && announce) { NotchService.shared.retractMicrophoneNotice() }
        let actionable = warning == .restoreExhausted || warning == .manualRestore
        guard announce || (changed && actionable) else { return }
        if failed || warning != nil {
            let releaseWarning = actionable ? warning : nil
            let notice: Warning = muted ? .muteUnconfirmed : (releaseWarning ?? .restoreUnconfirmed)
            notice.showHUD()
        } else if outcome.applied {
            let notch = NotchService.shared
            let displayed = notch.showMicrophone(muted: muted)
            notch.reactMascot(muted ? .hush : .perk)
            if !displayed {
                QuickToolHUD.show(icon: muted ? "mic.slash.fill" : "mic.fill",
                                  message: muted ? L10n.shared.s.micMutedHUD : L10n.shared.s.micUnmutedHUD)
            }
        }
    }

    private func finish(_ outcome: MuteOutcome, muted: Bool, announce: Bool, generation: Int,
                        audioGeneration: UInt64) {
        guard generation == applyGeneration else { return }
        if muted && Self.releasePending { return apply(muted: false, announce: announce) }
        let notify = announce || outcome.followedCallApp
        if currentAudioGeneration != audioGeneration {
            // Publish completed user actions even if the server restarted.
            guard outcome.applied && notify else { return apply(muted: wantsMute, announce: announce) }
            reapplyPending = true
        }
        applyInFlight = false
        let confirmed = callbackLock.withLock {
            self.audioGeneration == audioGeneration && topologyRevision == outcome.confirmedInputRevision
        }
        if publish(outcome, muted: muted, generation: generation, connection: audioGeneration) {
            report(outcome, muted: muted, confirmed: confirmed, announce: notify)
        }
        if generation == applyGeneration && (reapplyPending || outcome.checkNewInputs) {
            reapplyPending = false
            reapplyIfNeeded()
        }
        if !applyInFlight, let next = pendingDiscovery {
            pendingDiscovery = nil
            next()
        }
    }

    // MARK: - CoreAudio

    private struct InputDevice: Hashable {
        let id: AudioDeviceID
        let uid: String
    }

    private struct MuteOutcome {
        var applied: Bool
        var savedVolumes: [String: Double]
        /// Channel levels by device and element, so an unmute puts back the
        /// balance between channels instead of one level everywhere.
        var savedChannelVolumes: [String: [String: Double]]
        /// Exact values of the controls this app may have changed. Zero gain
        /// and an existing mute are user choices, not missing restore data.
        /// Bare legacy stereo elements await classification before any write.
        var savedControls: [String: [String: Double]]
        var mutedDevices: [String]
        /// A device this sweep had to reach and could not, next to ones it did.
        var failed = false
        var requiresManualLegacyRestore = false
        var restoreRetryDeadline: TimeInterval?
        var discovery: ReleaseDiscovery?
        var restoreAttemptsExhausted = false
        var confirmedInputs: Set<InputDevice> = []
        /// A mute reading is valid only for the topology it covered.
        var confirmedInputRevision: UInt64?
        var followedCallApp = false
        var checkNewInputs = false

        // Reconcile legacy channel and switch claims after call detection
        // has finished refreshing device identities for this pass.
        mutating func classify(_ inputs: [InputDevice], pendingUID: String?,
                               isCurrent: (InputDevice) -> Bool) -> Bool {
            var manual = false
            for input in inputs {
                let uid = input.uid
                guard mutedDevices.contains(uid) else { continue }
                if let channels = MicMuteService.classifyLegacyChannels(savedControls[uid], on: input.id) {
                    if !isCurrent(input) { break }
                    savedControls[uid] = channels.controls
                    manual = manual || channels.needsManualCheck
                } else if uid != pendingUID && savedControls[uid] == nil
                            && savedVolumes[uid] == nil && savedChannelVolumes[uid] == nil {
                    // A UID alone can represent an old master switch mute.
                    let native = MicMuteService.legacySwitchSnapshot(input)
                    if !isCurrent(input) { break }
                    savedControls[uid] = native
                    if native == nil {
                        mutedDevices.removeAll { $0 == uid }
                        manual = true
                    }
                }
            }
            return manual
        }

        var quietInputs: [InputDevice: InputControls] = [:]
        var retries: ControlRetries = [:]

        mutating func discardSnapshot(_ uid: String) {
            savedVolumes[uid] = nil
            savedChannelVolumes[uid] = nil
            savedControls[uid] = nil
        }

        mutating func remember(_ plan: MutePlan) {
            let uid = plan.input.uid
            applied = true
            mutedDevices.append(uid)
            if let volume = plan.volume,
               MicMuteSupport.shouldReplaceSavedVolume(existing: savedVolumes[uid], current: volume) {
                savedVolumes[uid] = Double(volume)
            }
            if !plan.channels.isEmpty && savedChannelVolumes[uid] == nil { savedChannelVolumes[uid] = plan.channels }
            if !plan.original.isEmpty { savedControls[uid] = plan.original }
        }

        mutating func scheduleRestores(_ outstanding: [String: RestoreAttempt], now: TimeInterval) {
            for retry in outstanding.values {
                guard let date = retry.deadline else {
                    restoreAttemptsExhausted = true
                    continue
                }
                if date > now { restoreRetryDeadline = min(date, restoreRetryDeadline ?? date) }
            }
        }
    }

    private struct DeviceListener: Hashable {
        let device: AudioDeviceID
        let selector: AudioObjectPropertySelector
        let scope: AudioObjectPropertyScope
        let element: AudioObjectPropertyElement

        func matches(_ address: AudioObjectPropertyAddress) -> Bool {
            selector == address.mSelector && scope == address.mScope && element == address.mElement
        }

        func isClosed(_ value: Double) -> Bool {
            selector == kAudioDevicePropertyMute ? value == 1 : value == 0
        }

        func wasClosed(in controls: InputControls) -> Bool {
            if selector == kAudioDevicePropertyMute { return controls.mutedElements.contains(element) }
            return controls.silentGains.contains(MicMuteService.controlKey(address))
        }

        var address: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        }
    }

    private struct MuteAuthorization {
        let isCurrent: (InputDevice) -> Bool
        let capture: (InputDevice, [String: Double]) -> Bool
        let claim: (InputDevice) -> Void
        let beforeWrite: (DeviceListener, Set<DeviceListener>?) -> Bool
        let didWrite: (DeviceListener, Bool) -> Void
        let verifiedQuiet: (InputDevice, InputControls) -> Bool
    }

    private static func listener(_ id: AudioDeviceID, _ property: AudioObjectPropertyAddress) -> DeviceListener {
        DeviceListener(device: id, selector: property.mSelector, scope: property.mScope, element: property.mElement)
    }

    // Build the entire write list before changing an aliased gain. The
    // original values survive reapplication and partial interruption.
    private struct MutePlan {
        let input: InputDevice
        let idle: Bool
        let volume: Float?
        let channels: Levels
        var original: Levels
        var writes: [AudioObjectPropertyAddress] = []
        var quiet: Set<DeviceListener>?
        var pending: [String: MicMuteSupport.Retry] = [:]
        var submitted: [String: (address: AudioObjectPropertyAddress, small: Bool)] = [:]
        var changed = false

        init(_ device: InputDevice, snapshot: Levels, tracking: Bool, read: ControlReader) {
            input = device
            idle = isVirtualInput(device) && isIdleInput(device.id)
            volume = inputVolume(of: device.id, read: read)
            channels = channelVolumes(of: device.id, read: read)
            original = snapshot
            quiet = tracking ? [] : nil
        }

        mutating func inspect(_ previous: [String: MicMuteSupport.Retry], now: TimeInterval, read: ControlReader) {
            let id = input.id
            for var address in muteAddresses(of: id) + volumeAddresses(of: id) {
                guard AudioObjectHasProperty(id, &address) else { continue }
                let writable = controlAccess(id, at: address) == .writable
                let key = controlKey(address)
                let history = previous[key]
                guard writable || quiet != nil, let level = read(id, address) else {
                    pending[key] = history?.waitingForReadableControl(now: now)
                    continue
                }
                let binding = listener(id, address)
                let closed = binding.isClosed(level)
                if closed {
                    quiet?.insert(binding)
                    pending[key] = history?.observingZero(now: now)
                } else if !writable {
                    pending[key] = history?.waitingForReadableControl(now: now)
                }
                if !writable { continue }
                if original[key] == nil { original[key] = level }
                if !closed, let history, history.defers(level, idle: idle, now: now) {
                    pending[key] = history.observingOpen()
                    continue
                }
                writes.append(address)
            }
        }

        mutating func submit(read: ControlReader, authorization: MuteAuthorization) -> Bool {
            var captured = false
            for address in writes {
                let target: Double = address.mSelector == kAudioDevicePropertyMute ? 1 : 0
                let result = writeControl(target, of: input, at: address, isCurrent: authorization.isCurrent,
                                          prepare: {
                    captured = captured || authorization.capture(input, original)
                    return captured ? nil : .interrupted
                }, quietBeforeWrite: quiet, read: read, authorize: authorization)
                switch result {
                case .interrupted: return false
                case let .submitted(affected, small):
                    if affected && !changed {
                        authorization.claim(input)
                        changed = true
                    }
                    quiet = nil
                    submitted[controlKey(address)] = (address, small)
                default: continue
                }
            }
            return true
        }

        mutating func verify(_ previous: [String: MicMuteSupport.Retry], now: TimeInterval, track: Bool,
                             read: ControlReader, record: (InputControls) -> Void) {
            // The final channel write may have changed earlier controls.
            var closed = [String: Bool]()
            func sample(_ id: AudioDeviceID, _ address: AudioObjectPropertyAddress) -> Double? {
                let level = read(id, address)
                closed[controlKey(address)] = level.map { listener(id, address).isClosed($0) } ?? false
                return level
            }
            let state = inputControls(input.id, readSwitch: track, read: sample)
            record(state)
            for (key, write) in submitted {
                if closed[key] == nil { _ = sample(input.id, write.address) }
                let reason: MicMuteSupport.Retry.Reason
                switch (state.isSilenced, closed[key] == true, write.small) {
                case (false, false, _): reason = .unconfirmed
                case (_, _, true): reason = .smallRebound
                case (true, _, _) where idle: reason = .idleVirtual
                default:
                    pending[key] = nil
                    continue
                }
                pending[key] = .init(reason: reason, smallGain: write.small, idleVirtual: idle,
                                     previous: previous[key], now: now)
            }
        }
    }

    private static func mute(_ devices: [InputDevice],
                             retries: ControlRetries, now: TimeInterval,
                             savedVolumes: [String: Double],
                             savedChannelVolumes: [String: [String: Double]],
                             savedControls: [String: [String: Double]],
                             mutedDevices: [String]?,
                             trackControls: Bool,
                             readings: [InputDevice: InputControls],
                             read: ControlReader, authorize: MuteAuthorization) -> MuteOutcome {
        let claims = mutedDevices ?? []
        let owned = Set(claims)
        var result = MuteOutcome(applied: false, savedVolumes: savedVolumes, savedChannelVolumes: savedChannelVolumes,
                                 savedControls: savedControls,
                                 mutedDevices: MicMuteSupport.absentClaims(recorded: claims, present: devices.map(\.uid)))
        for (offset, device) in devices.enumerated() {
            let history = retries[device] ?? [:]
            let known = owned.contains(device.uid)
            let state = readings[device] ?? inputControls(device.id, readSwitch: trackControls, read: read)
            if state.isSilenced {
                result.confirmedInputs.insert(device)
                result.applied = true
                guard known else { continue } // Never take ownership of a user's silence.
                let settling = history.compactMapValues { $0.observingZero(now: now) }
                if !settling.isEmpty { result.retries[device] = settling }
                if trackControls && authorize.verifiedQuiet(device, state) { result.quietInputs[device] = state }
                result.mutedDevices.append(device.uid)
                continue
            }

            var plan = MutePlan(device, snapshot: savedControls[device.uid] ?? [:],
                                tracking: readings[device] != nil, read: read)
            plan.inspect(history, now: now, read: read)
            guard plan.submit(read: read, authorization: authorize) else {
                if plan.changed { result.remember(plan) }
                let retained = Set(result.mutedDevices)
                result.mutedDevices.append(contentsOf: claims.filter { !retained.contains($0) })
                for untouched in devices[offset...] { result.retries[untouched] = retries[untouched] }
                return result
            }
            let claimed = plan.changed || known
            if claimed { result.remember(plan) }
            else { result.discardSnapshot(device.uid) }
            plan.verify(history, now: now, track: trackControls, read: read) { final in
                guard final.isSilenced else {
                    if claimed { result.failed = true }
                    return
                }
                result.applied = true
                result.confirmedInputs.insert(device)
                if claimed && trackControls && authorize.verifiedQuiet(device, final) {
                    result.quietInputs[device] = final
                }
            }
            if !plan.pending.isEmpty { result.retries[device] = plan.pending }
        }
        return result
    }

    private static func unmute(_ devices: [InputDevice],
                               savedVolumes: [String: Double],
                               savedChannelVolumes: [String: [String: Double]],
                               savedControls: [String: [String: Double]],
                               mutedDevices: [String], protectedChannels: inout [String: [UInt32]],
                               attempts: inout [InputDevice: [String: RestoreAttempt]], now: TimeInterval,
                               callOpenings: Set<DeviceListener>, unverifiedControls: [String: Set<String>],
                               willWrite: (String) -> Void,
                               didCheck: (String, [String: Double], [UInt32]?, Set<String>, Bool, Bool) -> Void,
                               isCurrent: (InputDevice) -> Bool, canVerify: (InputDevice) -> Bool) -> MuteOutcome {
        let owned = Set(mutedDevices)
        let targets = devices.filter { owned.contains($0.uid) }
        var result = MuteOutcome(applied: false, savedVolumes: savedVolumes, savedChannelVolumes: savedChannelVolumes,
                                 savedControls: savedControls,
                                 mutedDevices: MicMuteSupport.absentClaims(recorded: mutedDevices, present: devices.map(\.uid)))
        attempts = attempts.filter { owned.contains($0.key.uid) }
        let byDevice = Dictionary(grouping: callOpenings, by: \.device)
        var checked = 0
        for device in targets {
            let uid = device.uid
            guard let snapshot = savedControls[uid] else {
                result.mutedDevices.append(uid)
                continue
            }
            checked += 1
            var protected = Set(protectedChannels[uid] ?? [])
            var opened = Set((byDevice[device.id] ?? []).map { controlKey($0.address) })
            var pending = attempts[device] ?? [:]
            var uncertain = unverifiedControls[uid] ?? []
            var wrote = false
            let (residual, current) = restoreControls(
                snapshot, on: device, protecting: &protected, openings: &opened, unverified: &uncertain,
                attempts: &pending, now: now, recordedLevels: savedChannelVolumes[uid],
                willWrite: {
                    if !wrote { willWrite(uid) }
                    wrote = true
                }, isCurrent: isCurrent, canVerify: canVerify)
            pending = pending.filter { residual[$0.key] == $0.value.target }
            attempts[device] = pending.isEmpty ? nil : pending
            result.scheduleRestores(pending, now: now)
            let masterPending = residual.keys.contains { key in
                key == "0" || controlAddress(key).map(isMasterGain) == true
            }
            protectedChannels[uid] = masterPending && !protected.isEmpty ? protected.sorted() : nil

            let complete = current && residual.isEmpty
            let released = complete || opened.contains { key in
                guard residual[key] == nil, let target = snapshot[key], let address = controlAddress(key) else { return false }
                return address.mSelector == kAudioDevicePropertyMute ? target == 0 : target > 0
            }
            if current || wrote { didCheck(uid, residual, protectedChannels[uid], uncertain, wrote, released) }
            result.applied = result.applied || released
            if complete {
                result.discardSnapshot(uid)
            } else {
                result.failed = true
                result.mutedDevices.append(uid)
                result.savedControls[uid] = residual
            }
        }
        if checked == 0 { result.applied = true }
        return result
    }

    private static func inputControls(_ device: AudioDeviceID, readSwitch: Bool = false,
                                      read: ControlReader = MicMuteService.controlValue) -> InputControls {
        let count = readInputChannelCount(of: device)
        var zeros = Set<UInt32>()
        var keys = Set<String>()
        var unknown = (count ?? 0) == 0
        var audible = false
        for var gain in volumeAddresses(of: device, channelCount: count ?? MicMuteSupport.minimumChannelCount) {
            guard AudioObjectHasProperty(device, &gain) else { continue }
            guard let level = read(device, gain) else {
                unknown = true
                continue
            }
            guard Float(level) == 0 else {
                audible = true
                break
            }
            zeros.insert(gain.mElement)
            if readSwitch { keys.insert(controlKey(gain)) }
        }
        // A live gain overrides any other evidence. Silence requires full
        // gain coverage or switches for the remaining channels.
        var status: InputControls.Gain
        var missing = Set<UInt32>()
        if audible { status = .audible }
        else if unknown { status = .unreadable }
        else if zeros.isEmpty { status = .unavailable }
        else {
            status = .silent
            if !zeros.contains(kAudioObjectPropertyElementMain), let count, count > 0 {
                missing = Set(1...UInt32(count)).subtracting(zeros)
            }
        }
        guard readSwitch || status == .unavailable || !missing.isEmpty else {
            return InputControls(gain: status, muteSwitch: nil, silentGains: keys)
        }
        let switches = readMuteSwitch(of: device, channelCount: count, read: read)
        let complete = switches.value == 1
        let covered = complete || missing.isSubset(of: switches.mutedElements)
        return InputControls(gain: covered ? status : .unreadable, muteSwitch: switches.value, silentGains: keys,
                             mutedElements: complete ? switches.mutedElements : missing.intersection(switches.mutedElements))
    }

    private static func isVirtualInput(_ device: InputDevice) -> Bool {
        // This is the loopback UID from the Teams report. Other drivers must
        // identify their transport as virtual for the idle-device cooldown.
        if device.uid == "MSLoopbackDriverDevice_UID" { return true }
        var transport: UInt32 = 0
        return read(device.id, kAudioDevicePropertyTransportType, &transport)
            && transport == kAudioDeviceTransportTypeVirtual
    }

    private static func isIdleInput(_ device: AudioDeviceID) -> Bool {
        var running: UInt32 = 0
        return read(device, kAudioDevicePropertyDeviceIsRunningSomewhere, &running) && running == 0
    }

    /// Recheck the same inputs and any aggregate that depended on them.
    private static func readingsStillHold(_ outcome: MuteOutcome) -> Bool {
        guard !outcome.confirmedInputs.isEmpty else { return true }
        guard let inventory = inputInventory(), outcome.confirmedInputs.isSubset(of: inventory.devices),
              outcome.confirmedInputs.allSatisfy({ inputControls($0.id).isSilenced }) else { return false }
        return outcome.confirmedInputRevision == nil
            || (inventory.unresolvedIDs.isEmpty && coversInventory(inventory, confirmed: outcome.confirmedInputs))
    }

    /// A control-less aggregate can report coverage only through active input
    /// members accounted for in this sweep. Resolve nested aggregates from the
    /// inside out; missing members and cycles cannot establish coverage.
    private static func coversInventory(_ inventory: InputInventory, confirmed: Set<InputDevice>) -> Bool {
        var covered = confirmed
        var pending = Set(inventory.devices).subtracting(covered)
        while !pending.isEmpty {
            let resolved = pending.filter { aggregate($0.id, isCoveredBy: covered, inactiveIDs: inventory.inactiveIDs) }
            guard !resolved.isEmpty else { return false }
            pending.subtract(resolved)
            covered.formUnion(resolved)
        }
        return true
    }

    private static func aggregate(_ device: AudioDeviceID, isCoveredBy inputs: Set<InputDevice>,
                                  inactiveIDs: Set<AudioDeviceID>) -> Bool {
        var transport: UInt32 = 0
        guard read(device, kAudioDevicePropertyTransportType, &transport),
              transport == kAudioDeviceTransportTypeAggregate,
              let count = readInputChannelCount(of: device), count > 0 else { return false }
        let properties = muteAddresses(of: device, channelCount: count) + volumeAddresses(of: device, channelCount: count)
        guard !properties.contains(where: { property in
            var address = property
            return AudioObjectHasProperty(device, &address)
        }) else { return false }

        // Aggregate subdevices and active HAL inputs can have different IDs.
        let live = Dictionary(grouping: inputs, by: \.uid)
        let members = objectIDs(of: device, selector: kAudioAggregateDevicePropertyActiveSubDeviceList,
                                scope: kAudioObjectPropertyScopeGlobal)
        var seen = Set<String>()
        var remaining = count
        for member in members {
            guard let uid = inputUID(of: member), seen.insert(uid).inserted else { return false }
            if let id = live[uid]?.first?.id, let width = readInputChannelCount(of: id), width > 0 {
                remaining -= width
                continue
            }
            let outputOnly = inactiveIDs.contains { inputUID(of: $0) == uid && hasInputStreams($0) == false }
            if !outputOnly { return false }
        }
        return remaining == 0
    }

    private struct InputInventory {
        var devices: [InputDevice] = []
        var unresolvedIDs: Set<AudioDeviceID> = []
        var inactiveIDs: Set<AudioDeviceID> = []
    }

    /// Mute, manual release and both reads around call detection must agree
    /// on identity. A partial list cannot transfer a claim to a new object.
    private func identifiedInventory(deferredClaims: Set<String> = []) -> InputInventory? {
        guard let original = Self.inputInventory() else { return nil }
        var excluded = Set<String>()
        var seen = Set<String>()
        for input in original.devices where !seen.insert(input.uid).inserted { excluded.insert(input.uid) }
        let reserved = original.inactiveIDs.union(original.unresolvedIDs)
        for claim in claimedInputs where reserved.contains(claim.id) { excluded.insert(claim.uid) }
        let deferred = original.unresolvedIDs.isEmpty ? [] : deferredClaims
        var result = InputInventory(unresolvedIDs: original.unresolvedIDs, inactiveIDs: original.inactiveIDs)
        for input in original.devices {
            let moved = deferred.contains(input.uid) && !claimedInputs.contains(input)
            if moved || excluded.contains(input.uid) { result.unresolvedIDs.insert(input.id) }
            else { result.devices.append(input) }
        }
        return result
    }

    private static func audioDeviceIDs() -> [AudioDeviceID]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var capacity: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &capacity) == noErr else { return nil }
        if capacity == 0 { return [] }

        // A disconnect between calls can shorten the list. Never manufacture
        // device zero for the unused tail, or accept a partial device ID.
        let stride = MemoryLayout<AudioDeviceID>.stride
        guard Int(capacity).isMultiple(of: stride) else { return nil }
        return withUnsafeTemporaryAllocation(of: AudioDeviceID.self, capacity: Int(capacity) / stride) { ids in
            var used = capacity
            guard let base = ids.baseAddress,
                  AudioObjectGetPropertyData(system, &devices, 0, nil, &used, base) == noErr,
                  used <= capacity, Int(used).isMultiple(of: stride) else { return nil }
            return Array(ids.prefix(Int(used) / stride))
        }
    }

    private static func inputInventory() -> InputInventory? {
        guard let ids = audioDeviceIDs() else { return nil }
        return ids.reduce(into: InputInventory()) { inventory, id in
            guard let streams = hasInputStreams(id) else {
                inventory.unresolvedIDs.insert(id)
                return
            }
            var alive: UInt32 = 1
            guard streams, !read(id, kAudioDevicePropertyDeviceIsAlive, &alive) || alive != 0 else {
                inventory.inactiveIDs.insert(id)
                return
            }
            guard let uid = inputUID(of: id) else {
                inventory.unresolvedIDs.insert(id)
                return
            }
            var label = "" as CFString
            let name = read(id, kAudioObjectPropertyName, &label) ? label as String : uid
            if !MicMuteSupport.isOwnDevice(name: name) { inventory.devices.append(InputDevice(id: id, uid: uid)) }
        }
    }

    private static func inputUID(of device: AudioDeviceID) -> String? {
        var uidRef: CFString = "" as CFString
        guard read(device, kAudioDevicePropertyDeviceUID, &uidRef) else { return nil }
        let uid = uidRef as String
        return uid.isEmpty ? nil : uid
    }

    /// Input devices some process other than this app is recording from right
    /// now. Needs the per-process audio objects; without them nothing is
    /// reported and the mute is simply held as it always was.
    private static func devicesCapturedByOtherProcesses() -> Set<AudioDeviceID> {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devices = Set<AudioDeviceID>()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for process in objectIDs(of: system, selector: kAudioHardwarePropertyProcessObjectList,
                                 scope: kAudioObjectPropertyScopeGlobal) {
            var pid: pid_t = 0
            var running: UInt32 = 0
            guard read(process, kAudioProcessPropertyPID, &pid), pid != ownPID,
                  read(process, kAudioProcessPropertyIsRunningInput, &running), running != 0 else { continue }
            devices.formUnion(objectIDs(of: process, selector: kAudioProcessPropertyDevices,
                                        scope: kAudioObjectPropertyScopeInput))
        }
        return devices
    }

    private static func objectIDs(of object: AudioObjectID, selector: AudioObjectPropertySelector,
                                  scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let stride = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
              size > 0, size.isMultiple(of: stride) else { return [] }
        let capacity = size
        var ids = [AudioObjectID](repeating: 0, count: Int(capacity / stride))
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr,
              size <= capacity, size.isMultiple(of: stride) else { return [] }
        return Array(ids.prefix(Int(size / stride)))
    }

    private static func hasInputStreams(_ deviceID: AudioDeviceID) -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else { return nil }
        return size >= MemoryLayout<AudioObjectID>.size
    }

    /// How many input channels the device actually has. Used so a mic array
    /// is muted on every element, not just the stereo pair.
    private static func inputChannelCount(of device: AudioDeviceID) -> Int {
        readInputChannelCount(of: device) ?? MicMuteSupport.minimumChannelCount
    }

    private static func readInputChannelCount(of device: AudioDeviceID) -> Int? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var capacity: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &capacity) == noErr,
              capacity >= MemoryLayout<AudioBufferList>.size else { return nil }

        return withUnsafeTemporaryAllocation(
            byteCount: Int(capacity), alignment: MemoryLayout<AudioBufferList>.alignment
        ) { bytes -> Int? in
            var received = capacity
            guard let base = bytes.baseAddress,
                  AudioObjectGetPropertyData(device, &address, 0, nil, &received, base) == noErr,
                  received <= capacity else { return nil }
            // The layout can shrink to just its header between the two calls.
            guard let header = MemoryLayout<AudioBufferList>.offset(of: \.mBuffers),
                  Int(received) >= header else { return nil }
            let slots = (Int(received) - header) / MemoryLayout<AudioBuffer>.stride
            let list = base.assumingMemoryBound(to: AudioBufferList.self)
            guard Int(list.pointee.mNumberBuffers) <= slots else { return nil }
            return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
        }
    }

    private static func muteAddresses(of device: AudioDeviceID, channelCount: Int? = nil) -> [AudioObjectPropertyAddress] {
        MicMuteSupport.inputChannelElements(channelCount: channelCount ?? inputChannelCount(of: device)).map { element in
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                       mScope: kAudioDevicePropertyScopeInput,
                                       mElement: element)
        }
    }

    private static func readMuteSwitch(of device: AudioDeviceID, channelCount: Int?,
                                       read: ControlReader = MicMuteService.controlValue)
        -> (value: UInt32?, mutedElements: Set<UInt32>) {
        var open = false
        var uncertain = false
        var muted = Set<UInt32>()
        let last = UInt32(clamping: channelCount ?? 0)
        for element in 0...last {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                     mScope: kAudioDevicePropertyScopeInput, mElement: element)
            guard AudioObjectHasProperty(device, &address) else { continue }
            guard let value = read(device, address) else {
                uncertain = true
                continue
            }
            if element == kAudioObjectPropertyElementMain {
                if value == 1 { return (1, [element]) }
                open = true
            } else if value != 0 {
                muted.insert(element)
            } else {
                open = true
            }
        }
        if last > 0 && muted.count == channelCount { return (1, muted) }
        return (open && !uncertain ? 0 : nil, muted)
    }

    private static func volumeAddresses(of device: AudioDeviceID, channelCount: Int? = nil) -> [AudioObjectPropertyAddress] {
        let elements = MicMuteSupport.inputChannelElements(channelCount: channelCount ?? inputChannelCount(of: device))
        var addresses = [
            AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                       mScope: kAudioDevicePropertyScopeInput,
                                       mElement: kAudioObjectPropertyElementMain)
        ]
        addresses.append(contentsOf: elements.map { element in
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                       mScope: kAudioDevicePropertyScopeInput,
                                       mElement: element)
        })
        return addresses
    }

    private static func inputVolume(of device: AudioDeviceID, read: ControlReader = MicMuteService.controlValue) -> Float? {
        for var address in volumeAddresses(of: device) where AudioObjectHasProperty(device, &address) {
            if let volume = read(device, address) {
                return Float(volume)
            }
        }
        return nil
    }

    /// Per-channel levels, keyed by element. A mute lowers them with the main
    /// level, and an unmute that wrote the main level into every channel would
    /// flatten the balance between them.
    private static func channelVolumes(of device: AudioDeviceID, read: ControlReader) -> [String: Double] {
        var levels: [String: Double] = [:]
        for var address in volumeAddresses(of: device) where address.mElement != kAudioObjectPropertyElementMain
            && AudioObjectHasProperty(device, &address) {
            if let volume = read(device, address) {
                levels[String(address.mElement)] = volume
            }
        }
        return levels
    }

    /// Gain records predating per-control snapshots addressed these three
    /// scalars, including the releases that saved the stereo balance.
    private static var legacyGainAddresses: [AudioObjectPropertyAddress] {
        [kAudioObjectPropertyElementMain, 1, 2].map {
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                       mScope: kAudioDevicePropertyScopeInput, mElement: $0)
        }
    }

    /// Older captures stored channel readings before checking write access.
    /// Keep a missing channel by its element until it can be classified.
    private static func classifyLegacyChannels(_ existing: [String: Double]?, on device: AudioDeviceID)
        -> (controls: [String: Double], needsManualCheck: Bool)? {
        guard let existing else { return nil }
        var converted = existing
        var found = false
        var manual = false
        for (key, level) in existing where UInt32(key) != nil {
            found = true
            converted[key] = nil
            guard let channel = legacyElement(key, level: level) else {
                manual = true
                continue
            }
            var address = scalarAddress(channel)
            let exact = controlKey(address)
            guard existing[exact] == nil else { continue }
            guard AudioObjectHasProperty(device, &address) else {
                converted[key] = level
                continue
            }
            switch controlAccess(device, at: address) {
            case .writable: converted[exact] = level
            case .readOnly: continue
            case .unknown: manual = true
            }
        }
        return found ? (converted, manual) : nil
    }

    private static func scalarAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                   mScope: kAudioDevicePropertyScopeInput, mElement: element)
    }

    private static func controlKey(_ address: AudioObjectPropertyAddress) -> String {
        "\(address.mSelector):\(address.mElement)"
    }

    private static func controlAddress(_ key: String) -> AudioObjectPropertyAddress? {
        let parts = key.split(separator: ":")
        guard parts.count == 2, let selector = UInt32(parts[0]), let element = UInt32(parts[1]),
              selector == kAudioDevicePropertyMute || selector == kAudioDevicePropertyVolumeScalar
                || selector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume else { return nil }
        return AudioObjectPropertyAddress(mSelector: selector,
                                           mScope: kAudioDevicePropertyScopeInput,
                                           mElement: element)
    }

    private static func controlRestoreOrder(_ address: AudioObjectPropertyAddress) -> Int {
        if address.mSelector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume { return 0 }
        return address.mSelector == kAudioDevicePropertyVolumeScalar ? 1 : 2
    }

    private static func isMasterGain(_ address: AudioObjectPropertyAddress) -> Bool {
        address.mElement == kAudioObjectPropertyElementMain && address.mSelector != kAudioDevicePropertyMute
    }

    /// Keep confirmed writable elements across attempts. A failed access
    /// query needs another check while that property is still present.
    private static func observeWritableChannels(on device: AudioDeviceID, into channels: inout Set<UInt32>,
                                                excluding known: Set<UInt32> = []) -> Set<UInt32> {
        var unknown: Set<UInt32> = []
        for var address in volumeAddresses(of: device) {
            let element = address.mElement
            guard element != 0, !known.contains(element), AudioObjectHasProperty(device, &address) else { continue }
            switch controlAccess(device, at: address) {
            case .writable: channels.insert(element)
            case .unknown: unknown.insert(element)
            case .readOnly: continue
            }
        }
        return unknown
    }

    /// A master write can move other controls. Only adopt compensating
    /// targets if the write was actually submitted.
    private struct MasterEffects {
        var compensation: Levels = [:]
        var previous: [String: Double?] = [:]
        var exposed: Set<String> = []

        mutating func measure(on id: AudioDeviceID, master: String, targets: Levels,
                              candidates: Set<UInt32>, knownWritable: Set<UInt32>,
                              retrying: Set<String>, channels: inout Set<UInt32>,
                              unknown: inout Set<UInt32>) -> ControlWrite? {
            for channel in candidates where channel != 0 {
                var gain = scalarAddress(channel)
                let key = controlKey(gain)
                if targets[key] != nil {
                    if retrying.contains(key) { previous.updateValue(controlValue(of: id, at: gain), forKey: key) }
                    continue
                }
                let access: ControlAccess
                if !AudioObjectHasProperty(id, &gain) {
                    access = .readOnly
                } else if unknown.contains(channel) {
                    return .unclassifiedChannels(unknown)
                } else {
                    access = knownWritable.contains(channel) ? .writable : controlAccess(id, at: gain)
                }
                switch access {
                case .unknown:
                    unknown.insert(channel)
                    return .unclassifiedChannels(unknown)
                case .readOnly:
                    if channels.contains(channel) { return .interrupted }
                case .writable:
                    channels.insert(channel)
                    guard let level = controlValue(of: id, at: gain) else { return .unavailable(.writable) }
                    compensation[key] = level
                }
            }
            exposed = Set(targets.keys.filter { key in
                guard key != master, var gain = UInt32(key).map(scalarAddress) ?? controlAddress(key),
                      gain.mSelector != kAudioDevicePropertyMute else { return false }
                return AudioObjectHasProperty(id, &gain)
            })
            exposed.formUnion(compensation.keys)
            return nil
        }
    }

    private static func restoreOrder(_ targets: Levels) -> [AudioObjectPropertyAddress] {
        targets.keys.compactMap(controlAddress).sorted {
            (controlRestoreOrder($0), $0.mElement) < (controlRestoreOrder($1), $1.mElement)
        }
    }

    /// Each control spends its own attempts. A disappearing property or
    /// confirmed read-only meter must not spend a retry.
    private static func restoreStep(_ address: AudioObjectPropertyAddress, target: Double, on device: InputDevice,
                                    now: TimeInterval, attempts: inout [String: RestoreAttempt],
                                    isCurrent: (InputDevice) -> Bool, prepare: () -> ControlWrite?) -> Bool? {
        let key = controlKey(address)
        var property = address
        guard AudioObjectHasProperty(device.id, &property) else {
            attempts[key] = nil
            return nil
        }
        let prior = attempts[key].flatMap { $0.target == target ? $0 : nil }
        let cooling = prior?.defersWrite(at: now) == true
        if cooling && prior?.unknownAccessElements.isEmpty == false { return nil }
        let response = writeControl(target, of: device, at: address, isCurrent: isCurrent,
                                    prepare: prepare, deferRestore: cooling)
        var unknown: Set<UInt32> = []
        var submitted: Bool?
        var due = prior?.deadline.map { now >= $0 } ?? false
        switch response {
        case .interrupted: return nil
        case .unchanged: break
        case let .submitted(affected, _):
            submitted = affected
        case .unclassifiedChannels(let channels):
            unknown = channels
            if prior == nil { due = isCurrent(device) }
        case .unavailable(let status):
            switch status ?? controlAccess(device.id, at: address) {
            case .readOnly:
                attempts[key] = nil
                return nil
            case .unknown: unknown.insert(address.mElement)
            case .writable: break
            }
            if prior == nil { due = isCurrent(device) }
        }
        if submitted != nil || due {
            attempts[key] = RestoreAttempt(target: target, previous: prior, submitted: submitted != nil, now: now)
        }
        if !unknown.isEmpty { attempts[key]?.unknownAccessElements = unknown }
        // nil means no submission. A submitted setter may report no change.
        return submitted
    }

    /// Capture live channel values only immediately before writing a master.
    private static func restoreControls(_ saved: [String: Double], on device: InputDevice,
                                        protecting channels: inout Set<UInt32>, openings: inout Set<String>,
                                        unverified: inout Set<String>,
                                        attempts: inout [String: RestoreAttempt], now: TimeInterval,
                                        recordedLevels: [String: Double]?,
                                        willWrite: () -> Void, isCurrent: (InputDevice) -> Bool,
                                        canVerify: (InputDevice) -> Bool) -> (outstanding: [String: Double], sameInput: Bool) {
        let originalProtection = channels
        var targets = saved
        var submitted = Set<String>()
        var priorLevels = [String: Double?]()
        var movedMaster = false

        func send(_ address: AudioObjectPropertyAddress, value: Double, prepare: () -> ControlWrite? = { nil }) -> Bool {
            let affected = restoreStep(address, target: value, on: device, now: now,
                                       attempts: &attempts, isCurrent: isCurrent) {
                if let error = prepare() { return error }
                guard isCurrent(device) else { return .interrupted }
                willWrite()
                return nil
            }
            guard let affected else { return false }
            let key = controlKey(address)
            submitted.insert(key)
            openings.insert(key)
            if affected { unverified.insert(key) }
            return true
        }

        let ordered = restoreOrder(saved)
        let masters = ordered.filter(isMasterGain)
        if saved["0"] != nil || !masters.isEmpty {
            for gain in ordered where gain.mSelector == kAudioDevicePropertyVolumeScalar && gain.mElement > 0 {
                channels.insert(gain.mElement)
            }
            var skip = channels
            for master in masters {
                let key = controlKey(master)
                guard let retry = attempts[key], retry.target == saved[key], retry.defersWrite(at: now) else { continue }
                skip.formUnion(retry.unknownAccessElements)
            }
            var unknown = observeWritableChannels(on: device.id, into: &channels, excluding: skip)
            let fresh = channels.subtracting(skip)
            let candidates = channels.union(unknown).union(skip).union(recordedLevels?.keys.compactMap(UInt32.init) ?? [])
            for master in masters {
                let key = controlKey(master)
                guard let level = saved[key] else { continue }
                let retrying = Set(attempts.keys).subtracting(priorLevels.keys)
                var effects = MasterEffects()
                let sent = send(master, value: level) {
                    effects.measure(on: device.id, master: key, targets: targets, candidates: candidates,
                                    knownWritable: movedMaster ? [] : fresh, retrying: retrying,
                                    channels: &channels, unknown: &unknown)
                }
                if sent {
                    movedMaster = true
                    priorLevels.merge(effects.previous) { first, _ in first }
                    targets.merge(effects.compensation) { original, _ in original }
                    unverified.formUnion(effects.exposed)
                }
                if attempts[key]?.unknownAccessElements.isEmpty == false {
                    attempts[key]?.unknownAccessElements.formUnion(unknown)
                }
            }
        }

        let orderedTargets = restoreOrder(targets)
        for property in orderedTargets where !isMasterGain(property) {
            let key = controlKey(property)
            guard let level = targets[key] else { continue }
            if let prior = priorLevels[key], let live = controlValue(of: device.id, at: property), live != prior {
                // A master moved the channel, so its old cooldown no longer applies.
                attempts[key] = nil
            }
            _ = send(property, value: level)
        }

        var residual = targets
        var readable = Set<String>()
        for property in orderedTargets {
            let key = controlKey(property)
            guard let expected = targets[key], let actual = controlValue(of: device.id, at: property) else { continue }
            readable.insert(key)
            if controlValuesMatch(actual, expected) { residual[key] = nil }
        }
        unverified.formIntersection(targets.keys)
        if isCurrent(device) || canVerify(device) {
            unverified.subtract(readable)
            return (residual, true)
        }
        // A replacement's readings cannot retire the disconnected input.
        unverified.formUnion(submitted)
        if movedMaster { return (targets, false) }
        channels = originalProtection
        return (saved, false)
    }

    private static func controlValuesMatch(_ left: Double, _ right: Double) -> Bool {
        guard left.isFinite, right.isFinite else { return false }
        if left == 0 || right == 0 { return left == right }
        let target = Float(right)
        if left == Double(target) { return true }
        // A driver's scalar conversion can return the adjacent Float. Keep
        // this allowance proportional even for tiny gains, and zero exact.
        return left > 0 && target > 0 && (left == Double(target.nextUp) || left == Double(target.nextDown))
    }

    private static func controlValue(of device: AudioDeviceID,
                                     at address: AudioObjectPropertyAddress) -> Double? {
        var property = address
        guard AudioObjectHasProperty(device, &property) else { return nil }
        func fetch<T>(_ initial: T) -> T? {
            var payload = initial
            let expected = UInt32(MemoryLayout<T>.size)
            var size = expected
            let status = withUnsafeMutablePointer(to: &payload) { pointer in
                AudioObjectGetPropertyData(device, &property, 0, nil, &size, UnsafeMutableRawPointer(pointer))
            }
            return status == noErr && size == expected ? payload : nil
        }
        let value = address.mSelector == kAudioDevicePropertyMute
            ? fetch(UInt32.zero).map(Double.init) : fetch(Float.zero).map(Double.init)
        guard let value, (0...1).contains(value) else { return nil }
        return value
    }

    private enum ControlAccess { case writable, readOnly, unknown }

    private static func controlAccess(_ device: AudioDeviceID, at address: AudioObjectPropertyAddress) -> ControlAccess {
        var address = address
        var settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr else { return .unknown }
        return settable.boolValue ? .writable : .readOnly
    }

    private enum ControlWrite {
        case unavailable(ControlAccess?), unchanged, interrupted
        case unclassifiedChannels(Set<UInt32>)
        case submitted(possiblyChanged: Bool, correctedSmallGain: Bool)
    }

    /// Reports a possible change, not proof of the requested state. A driver
    /// may accept and ignore a write, or make the control unreadable afterwards.
    /// Callers keep the snapshot and verify the final state separately.
    private static func writeControl(_ value: Double, of input: InputDevice,
                                      at address: AudioObjectPropertyAddress,
                                      isCurrent: (InputDevice) -> Bool,
                                      prepare: () -> ControlWrite? = { nil },
                                      deferRestore: Bool = false,
                                      quietBeforeWrite: Set<DeviceListener>? = nil,
                                      read: ControlReader = MicMuteService.controlValue,
                                      authorize: MuteAuthorization? = nil) -> ControlWrite {
        let isSwitch = address.mSelector == kAudioDevicePropertyMute
        guard (0...1).contains(value), !isSwitch || value == 0 || value == 1,
              let before = read(input.id, address) else { return .unavailable(nil) }
        if before == Double(Float(value)) { return .unchanged }
        let access = controlAccess(input.id, at: address)
        guard access == .writable else { return .unavailable(access) }
        if deferRestore { return .unchanged }

        // Preparation may synchronously replace the input. Revalidate even
        // when preparation failed, before processing any further controls.
        let failure = prepare()
        guard isCurrent(input) else { return .interrupted }
        if let failure { return failure }
        let binding = listener(input.id, address)
        if authorize?.beforeWrite(binding, quietBeforeWrite) == false { return .interrupted }

        var property = address
        func submit<T>(_ target: T) -> OSStatus {
            withUnsafePointer(to: target) { pointer in
                AudioObjectSetPropertyData(input.id, &property, 0, nil, UInt32(MemoryLayout<T>.size),
                                           UnsafeRawPointer(pointer))
            }
        }
        let result = isSwitch ? submit(UInt32(value)) : submit(Float(value))
        let actual = controlValue(of: input.id, at: property)
        authorize?.didWrite(binding, actual.map { controlValuesMatch($0, value) } ?? false)
        let correction = !isSwitch && value == 0 && MicMuteSupport.Retry.isSmallGain(before)
        return .submitted(possiblyChanged: result == noErr || before != actual, correctedSmallGain: correction)
    }

    private static var pendingLegacyRestore: LegacyDefaultRestore? {
        UserDefaults.standard.data(forKey: DefaultsKey.micMutePendingLegacyControls)
            .flatMap { try? JSONDecoder().decode(LegacyDefaultRestore.self, from: $0) }
    }

    /// Before 3.2 only the default input was touched. A successful master
    /// mute ended the operation. Its fallback wrote scalar elements 0, 1, 2.
    private struct LegacyDefaultRestore: Codable, Equatable {
        let uid: String?
        let gain: Double?
        var checkSwitch = false
        var firstScalar: UInt32?
        var unreadScalars: Set<UInt32> = []
        var residualScalars: Set<UInt32> = []
        private static var mainSwitch: AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
                                       mElement: kAudioObjectPropertyElementMain)
        }

        var isPending: Bool { checkSwitch || firstScalar != nil || !unreadScalars.isEmpty }

        mutating func resolve(on device: AudioDeviceID) -> [String: Double] {
            if let result = resolveSwitch(on: device) { return result }
            let limit = gain == nil ? 0 : Double(MicMuteSupport.residualGainLimit)
            for var address in legacyGainAddresses {
                let element = address.mElement
                let first = firstScalar == element
                guard first || unreadScalars.contains(element) || residualScalars.contains(element),
                      AudioObjectHasProperty(device, &address),
                      let level = controlValue(of: device, at: address) else { continue }
                if first {
                    firstScalar = nil
                    if level > limit {
                        unreadScalars = []
                        residualScalars = []
                        break
                    }
                }
                let access = controlAccess(device, at: address)
                if access == .unknown { continue }
                unreadScalars.remove(element)
                residualScalars.remove(element)
                if access == .writable && level <= limit { residualScalars.insert(element) }
            }
            guard firstScalar == nil, !checkSwitch else { return [:] }
            let target = gain ?? Double(MicMuteSupport.fallbackVolume)
            defer { residualScalars.removeAll() }
            return legacyGainAddresses.reduce(into: Levels()) { result, address in
                if residualScalars.contains(address.mElement) { result[controlKey(address)] = target }
            }
        }

        private mutating func resolveSwitch(on device: AudioDeviceID) -> Levels? {
            var address = Self.mainSwitch
            guard checkSwitch, AudioObjectHasProperty(device, &address) else { return nil }
            switch controlAccess(device, at: address) {
            case .unknown: return nil
            case .readOnly:
                checkSwitch = false
                return nil
            case .writable:
                guard let level = controlValue(of: device, at: address) else { return nil }
                checkSwitch = false
                guard level == 1 || gain == nil else { return nil }
                clear()
                return level == 1 ? [controlKey(address): 0] : [:]
            }
        }

        private mutating func clear() {
            checkSwitch = false
            firstScalar = nil
            unreadScalars.removeAll()
            residualScalars.removeAll()
        }
    }

    /// A UID without recorded gains can release an identifiable native
    /// master switch. An already open switch only needs a verified reading.
    private static func legacySwitchSnapshot(_ device: InputDevice) -> [String: Double]? {
        var main = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                              mScope: kAudioDevicePropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard let value = controlValue(of: device.id, at: main) else { return nil }
        var settable = DarwinBoolean(false)
        guard value == 0 || (AudioObjectIsPropertySettable(device.id, &main, &settable) == noErr && settable.boolValue)
        else { return nil }
        return [controlKey(main): 0]
    }

    @discardableResult
    private static func read<T>(_ object: AudioObjectID,
                                _ selector: AudioObjectPropertySelector,
                                _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size,
                                       UnsafeMutableRawPointer(pointer)) == noErr
        }
    }

    // MARK: - Listeners

    /// Two changes can defeat an active mute: a device arriving (a headset
    /// connecting mid call) and the default input moving. Both re-assert it,
    /// and both are how a device still owed its level back announces itself.
    private static let watchedSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwarePropertyServiceRestarted,
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultInputDevice,
    ]

    private func canFollowCallApps(in generation: UInt64, revision: UInt64? = nil) -> Bool {
        callbackLock.withLock {
            audioGeneration == generation && listObservationGeneration == generation && !resetObservationMissing
                && (revision == nil || revision == topologyRevision)
        }
    }

    /// The opaque client names one HAL add, even when the address and server
    /// generation are reused. Keep its number for removal if the HAL refuses.
    /// A failed add or a disappearing owner also releases the registry entry.
    private final class ListenerLifetime {
        let client: UnsafeMutableRawPointer
        var start: UInt64
        var end: UInt64
        var retiring = false

        init(owner: MicMuteService, generation: UInt64) {
            client = AudioListenerClients.reserve(for: owner)
            start = generation
            end = generation
        }

        deinit { AudioListenerClients.forget(client) }

        func belongsTo(_ generation: UInt64) -> Bool { start == generation && end == generation }
        func isCurrent(_ generation: UInt64) -> Bool { !retiring && belongsTo(generation) }
    }

    private func addListener(_ object: AudioObjectID, _ address: inout AudioObjectPropertyAddress,
                             generation: UInt64) -> ListenerLifetime? {
        let lifetime = ListenerLifetime(owner: self, generation: generation)
        let binding = Self.listener(object, address)
        // A restart may already be delivered from inside the HAL's add.
        let current = callbackLock.withLock {
            guard generation == audioGeneration else { return false }
            callbackBindings[lifetime.client] = binding
            return true
        }
        guard current else { return nil }
        guard AudioObjectAddPropertyListener(object, &address, Self.listenerCallback, lifetime.client) == noErr else {
            callbackLock.withLock { callbackBindings[lifetime.client] = nil }
            return nil
        }
        lifetime.end = currentAudioGeneration
        return lifetime
    }

    private func retireListener(_ lifetime: ListenerLifetime, on object: AudioObjectID,
                                at address: inout AudioObjectPropertyAddress) -> Bool {
        lifetime.retiring = true
        let resetRemovedIt = callbackLock.withLock {
            if let binding = callbackBindings.removeValue(forKey: lifetime.client),
               pendingNotices.controls[binding] == lifetime.client {
                pendingNotices.controls[binding] = nil
            }
            confirmedControlClients.remove(lifetime.client)
            return lifetime.end < lastConfirmedReset
        }
        AudioListenerClients.forget(lifetime.client)
        if resetRemovedIt { return true }
        let status = AudioObjectRemovePropertyListener(object, &address, Self.listenerCallback, lifetime.client)
        // A transient error can leave the registration live. Keep it tracked
        // until the HAL accepts removal or confirms its object/property is gone.
        return status == noErr || status == kAudioHardwareBadObjectError
            || status == kAudioHardwareBadDeviceError || status == kAudioHardwareUnknownPropertyError
    }

    private func syncSystemListeners(wanted: Bool) {
        let previous = callbackLock.withLock {
            defer { wantsSystemListeners = wanted }
            return wantsSystemListeners
        }
        var generation = currentAudioGeneration
        for selector in Self.watchedSelectors {
            syncSystemListener(selector, wanted: wanted, generation: generation)
            guard wanted, selector == kAudioHardwarePropertyServiceRestarted,
                  let next = recoverResetObservation(in: generation) else { continue }
            // This registration belongs to the new observation period.
            let token = installedListeners[selector]
            token?.start = next
            token?.end = next
            generation = next
            scheduleReapply()
        }
        let subscribed = wanted && installedListeners[kAudioHardwarePropertyDevices]?.isCurrent(generation) == true
        let resumed = callbackLock.withLock {
            guard subscribed && generation == audioGeneration else {
                listObservationGeneration = nil
                return false
            }
            guard listObservationGeneration != generation else { return false }
            listObservationGeneration = generation
            topologyRevision &+= 1
            pendingNotices.topology.insert(AudioObjectID(kAudioObjectSystemObject))
            return true
        }
        if previous && resumed { scheduleReapply() }
        let needsRetry = wanted && !canFollowCallApps(in: generation)
        updateSystemListenerRetry(generation: needsRetry ? generation : nil)
    }

    /// Retry only during an observation gap. After the bounded attempts,
    /// hardware callbacks and preference changes can still recover without polling.
    private func updateSystemListenerRetry(generation: UInt64?) {
        if systemListenerRetryGeneration != generation {
            systemListenerRetry?.cancel()
            systemListenerRetry = nil
            systemListenerRetryIndex = 0
            systemListenerRetryGeneration = generation
        }
        guard generation != nil, systemListenerRetry == nil, systemListenerRetryIndex < Self.recoveryDelays.count else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wantsSystemListeners else { return }
            self.systemListenerRetry = nil
            self.syncSystemListeners(wanted: true)
            self.scheduleReapply()
        }
        systemListenerRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.recoveryDelays[systemListenerRetryIndex], execute: work)
        systemListenerRetryIndex += 1
    }

    private func syncSystemListener(_ selector: AudioObjectPropertySelector, wanted: Bool, generation: UInt64) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        if let lifetime = installedListeners[selector] {
            if wanted && lifetime.isCurrent(generation) { return }
            guard retireListener(lifetime, on: system, at: &address) else { return }
            installedListeners.removeValue(forKey: selector)
        }
        if wanted, let lifetime = addListener(system, &address, generation: generation) {
            installedListeners[selector] = lifetime
        }
    }

    /// A reset may have gone undelivered while registration failed. Treat
    /// observations as new, but retire old listeners explicitly: the server
    /// may still have them when no reset actually happened.
    private func recoverResetObservation(in generation: UInt64) -> UInt64? {
        let listening = installedListeners[kAudioHardwarePropertyServiceRestarted]?.isCurrent(generation) == true
        return callbackLock.withLock {
            guard generation == audioGeneration else { return nil }
            let recovered = resetObservationMissing && listening
            resetObservationMissing = !listening
            guard recovered else { return nil }
            audioGeneration &+= 1
            return audioGeneration
        }
    }

    /// The controls an app can move to raise gain again while we are muted.
    /// The virtual main volume is a master-only control; mute and per-channel
    /// volume are watched on every input element we write.
    private static let watchedDeviceSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyMute,
        kAudioDevicePropertyVolumeScalar,
    ]

    private static let inputTopologySelectors: [AudioObjectPropertySelector] = [
        kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyDeviceHasChanged,
        kAudioDevicePropertyStreams, kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyControlList,
        kAudioAggregateDevicePropertyActiveSubDeviceList,
    ]

    /// A list change can hide a same-ID reconnect anywhere. An input's own
    /// structural notification only invalidates observations on that device.
    private func observeTopology(revision: UInt64, objects: Set<AudioObjectID>) -> Bool {
        let previous = observedDeviceListChange
        observedDeviceListChange = revision
        guard let previous, previous != revision else { return false }
        let all = objects.contains(AudioObjectID(kAudioObjectSystemObject))
        func affected(_ id: AudioObjectID) -> Bool { all || objects.contains(id) }
        listenersToRenew.formUnion(deviceListeners.keys.filter { affected($0.device) })
        if all { observedInputs = [] }
        else { observedInputs = observedInputs?.filter { !affected($0.id) } }
        quietInputs = quietInputs.filter { !affected($0.key.id) }
        return true
    }

    private enum DeviceObservation { case muted, restoring, stopped }

    private typealias Subscriptions = [DeviceListener: String]

    private func pendingControlListListeners(generation: UInt64) -> Subscriptions {
        let previous = deviceListeners.filter { $0.key.selector == kAudioObjectPropertyControlList }
        let changed = callbackLock.withLock {
            pendingNotices.topology.remove(AudioObjectID(kAudioObjectSystemObject)) != nil
        }
        if changed { listenersToRenew.formUnion(previous.keys) }
        let defaults = UserDefaults.standard
        let claims = defaults.stringArray(forKey: DefaultsKey.micMuteMutedDevices) ?? []
        guard !claims.isEmpty else { return [:] }
        let snapshots = defaults.dictionary(forKey: DefaultsKey.micMuteSavedControls)
        let channels = defaults.dictionary(forKey: DefaultsKey.micMuteSavedChannelVolumes) as? Snapshots
        let owed = Set(claims.filter { uid in
            let exact = snapshots?[uid].flatMap { ($0 as? Levels) ?? ReleaseCheckpoint.decode($0)?.controls }
            return (exact ?? channels?[uid])?.isEmpty == false
        })
        guard !owed.isEmpty else { return [:] }

        let ids = Self.audioDeviceIDs() ?? previous.keys.map(\.device)
        return ids.reduce(into: Subscriptions()) { result, id in
            let key = DeviceListener(device: id, selector: kAudioObjectPropertyControlList,
                                     scope: kAudioObjectPropertyScopeGlobal, element: kAudioObjectPropertyElementMain)
            guard let uid = Self.inputUID(of: id) else {
                if let old = previous[key], old.lifetime.isCurrent(generation), owed.contains(old.uid) {
                    result[key] = old.uid
                }
                return
            }
            var property = key.address
            if owed.contains(uid), AudioObjectHasProperty(id, &property) { result[key] = uid }
        }
    }

    private func muteSubscriptions(_ inventory: InputInventory, generation: UInt64) -> Subscriptions {
        var wanted = Subscriptions()
        var lastUID = [AudioDeviceID: String]()
        for (key, registration) in deviceListeners {
            if inventory.inactiveIDs.contains(key.device) { lastUID[key.device] = registration.uid }
            if inventory.unresolvedIDs.contains(key.device) && registration.lifetime.isCurrent(generation) {
                wanted[key] = registration.uid
            }
        }
        // An offline device may regain streams without being removed and re-added.
        let offline = inventory.inactiveIDs.compactMap { id -> InputDevice? in
            let prior = lastUID[id]
            guard prior != nil || !missingInputUIDs.isEmpty, let uid = Self.inputUID(of: id) ?? prior,
                  prior == uid || missingInputUIDs.contains(uid) else { return nil }
            return InputDevice(id: id, uid: uid)
        }
        for device in inventory.devices + offline {
            let inactive = inventory.inactiveIDs.contains(device.id)
            func include(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
                         element: UInt32 = kAudioObjectPropertyElementMain) {
                let key = DeviceListener(device: device.id, selector: selector, scope: scope, element: element)
                let retained = inactive && deviceListeners[key]?.uid == device.uid
                    && deviceListeners[key]?.lifetime.isCurrent(generation) == true
                var property = key.address
                if retained || AudioObjectHasProperty(device.id, &property) { wanted[key] = device.uid }
            }
            for selector in [kAudioObjectPropertyControlList, kAudioAggregateDevicePropertyActiveSubDeviceList,
                             kAudioDevicePropertyDeviceHasChanged, kAudioDevicePropertyDeviceIsAlive] {
                include(selector, kAudioObjectPropertyScopeGlobal)
            }
            include(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput)
            include(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
            guard !inactive else { continue }
            let count = Self.readInputChannelCount(of: device.id)
            if count == nil {
                // A failed layout read cannot prove an existing channel disappeared.
                for (key, old) in deviceListeners where key.device == device.id && key.element != 0
                    && old.uid == device.uid && old.lifetime.isCurrent(generation) {
                    wanted[key] = device.uid
                }
            }
            let elements = MicMuteSupport.inputChannelElements(channelCount: count ?? 0)
            for selector in Self.watchedDeviceSelectors {
                if selector == kAudioHardwareServiceDeviceProperty_VirtualMainVolume {
                    include(selector, kAudioDevicePropertyScopeInput)
                } else {
                    for element in elements { include(selector, kAudioDevicePropertyScopeInput, element: element) }
                }
            }
            if retries[device]?.values.contains(where: \.wasIdleVirtual) == true {
                include(kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal)
            }
        }
        return wanted
    }

    private func registered(_ key: DeviceListener, uid: String, generation: UInt64) -> Bool {
        guard let old = deviceListeners[key], old.uid == uid, !listenersToRenew.contains(key) else { return false }
        return old.lifetime.isCurrent(generation)
    }

    private func updateSubscriptions(_ wanted: Subscriptions, unresolved: Set<AudioDeviceID>,
                                     restoring: Bool, generation: UInt64) -> (Bool, Set<DeviceListener>) {
        for (key, old) in deviceListeners {
            if unresolved.contains(key.device) && old.lifetime.belongsTo(generation) { continue }
            if wanted[key] == old.uid && registered(key, uid: old.uid, generation: generation) { continue }
            var address = key.address
            guard retireListener(old.lifetime, on: key.device, at: &address) else { continue }
            deviceListeners[key] = nil
            listenersToRenew.remove(key)
        }
        let survivors = Set(deviceListeners.keys.filter { topologyGaps.contains($0.device) })
        var added = false
        for (key, uid) in wanted where deviceListeners[key] == nil {
            guard !restoring || Self.inputUID(of: key.device) == uid else { continue }
            var address = key.address
            guard let token = addListener(key.device, &address, generation: generation) else { continue }
            deviceListeners[key] = (uid, token)
            added = true
            if Self.watchedDeviceSelectors.contains(key.selector) {
                let input = InputDevice(id: key.device, uid: uid)
                observedInputs?.remove(input)
                quietInputs[input] = nil
            }
        }
        return (restoring && added, survivors)
    }

    private func readyInputs(_ inventory: InputInventory, wanted: Subscriptions,
                             survivors: Set<DeviceListener>, generation: UInt64) -> Set<InputDevice> {
        // Every requested property must have a current subscription and
        // at least one of those subscriptions must observe a control.
        var complete = Set<AudioDeviceID>()
        var blocked = Set<AudioDeviceID>()
        var gaps = Set<AudioDeviceID>()
        for (key, uid) in wanted {
            if registered(key, uid: uid, generation: generation) {
                if Self.watchedDeviceSelectors.contains(key.selector) { complete.insert(key.device) }
            } else {
                blocked.insert(key.device)
                if Self.inputTopologySelectors.contains(key.selector) { gaps.insert(key.device) }
            }
        }
        let repaired = topologyGaps.subtracting(gaps).intersection(inventory.devices.map(\.id))
        topologyGaps = gaps.union(topologyGaps.intersection(inventory.inactiveIDs.union(inventory.unresolvedIDs)))
        let stale = survivors.filter { repaired.contains($0.device) }
        if !stale.isEmpty {
            listenersToRenew.formUnion(stale)
            blocked.formUnion(stale.map(\.device))
            scheduleReapply()
        }
        complete.subtract(blocked)
        return Set(inventory.devices.filter { complete.contains($0.id) })
    }

    private func refreshWriteObservers(_ wanted: Subscriptions, inventory: InputInventory,
                                       muted: Bool, ready: Set<InputDevice>) {
        guard !unverifiedWrites.isEmpty else { return }
        let clients = installedControlClients()
        let present = Set(inventory.devices)
        let ids = Set(present.map(\.id))
        for (key, write) in unverifiedWrites {
            guard !inventory.inactiveIDs.contains(key.device), !inventory.unresolvedIDs.contains(key.device),
                  !muted || ids.contains(key.device) else { continue }
            let device = InputDevice(id: key.device, uid: write.uid)
            let active = clients[device] ?? []
            if wanted[key] == write.uid {
                unverifiedWrites[key]?.observers = active
            } else if !present.contains(device) || (ready.contains(device) && active.isDisjoint(with: write.observers)) {
                unverifiedWrites[key] = nil
            }
        }
    }

    /// A new restore listener needs a read to cover a change during installation.
    @discardableResult
    private func syncDeviceListeners(_ mode: DeviceObservation) -> Bool {
        let generation = currentAudioGeneration
        defer { confirmQuietControls() }
        let inventory: InputInventory
        let wanted: Subscriptions
        switch mode {
        case .muted:
            guard let current = Self.inputInventory() else {
                // Keep subscriptions, but require fresh proof of silence.
                observedInputs = []
                quietInputs = [:]
                return false
            }
            inventory = current
            wanted = muteSubscriptions(current, generation: generation)
        case .restoring:
            inventory = InputInventory()
            wanted = pendingControlListListeners(generation: generation)
        case .stopped:
            inventory = InputInventory()
            wanted = [:]
        }
        let (check, survivors) = updateSubscriptions(wanted, unresolved: inventory.unresolvedIDs,
                                                     restoring: mode == .restoring, generation: generation)
        let ready = readyInputs(inventory, wanted: wanted, survivors: survivors, generation: generation)
        refreshWriteObservers(wanted, inventory: inventory, muted: mode == .muted, ready: ready)
        let newlyObserved = observedInputs.map { !ready.isSubset(of: $0) } ?? false
        observedInputs = mode == .muted ? ready : nil
        quietInputs = quietInputs.filter { ready.contains($0.key) }
        if newlyObserved { scheduleReapply() }
        return check
    }

    private func installedControlClients() -> [InputDevice: Set<UnsafeMutableRawPointer>] {
        var clients: [InputDevice: Set<UnsafeMutableRawPointer>] = [:]
        for (listener, registration) in deviceListeners where Self.watchedDeviceSelectors.contains(listener.selector)
            && registration.lifetime.isCurrent(observationGeneration) {
            let device = InputDevice(id: listener.device, uid: registration.uid)
            clients[device, default: []].insert(registration.lifetime.client)
        }
        return clients
    }

    /// A callback may supply evidence only after its own registration was in
    /// place for a silent reading. Forget queued evidence when that proof lapses.
    private func confirmQuietControls(revision: UInt64? = nil, adding input: InputDevice? = nil) {
        var tokens = Set<UnsafeMutableRawPointer>()
        if !quietInputs.isEmpty {
            for (key, registration) in deviceListeners {
                let device = InputDevice(id: key.device, uid: registration.uid)
                guard Self.watchedDeviceSelectors.contains(key.selector), input == nil || device == input,
                      registration.lifetime.isCurrent(observationGeneration),
                      let state = quietInputs[device], key.wasClosed(in: state) else { continue }
                tokens.insert(registration.lifetime.client)
            }
        }
        callbackLock.withLock {
            if let revision {
                guard revision == topologyRevision, observationGeneration == audioGeneration,
                      listObservationGeneration == audioGeneration, !resetObservationMissing else { return }
            }
            if input != nil { confirmedControlClients.formUnion(tokens) }
            else if tokens != confirmedControlClients {
                confirmedControlClients = tokens
                pendingNotices.controls = pendingNotices.controls.filter { tokens.contains($0.value) }
            }
        }
    }
}
