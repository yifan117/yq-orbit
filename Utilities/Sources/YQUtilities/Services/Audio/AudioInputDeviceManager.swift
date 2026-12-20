// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Resolve each input sweep once and validate asynchronous gain reads at both queue boundaries.

import AudioToolbox
import Combine
import CoreAudio
import Foundation

struct MixerInputDevice: Identifiable, Equatable {
    let id: String
    let uid: String
    let name: String
    let isDefault: Bool
    let priorityTier: MixerRoutingSupport.PriorityTier
    fileprivate let audioObjectID: AudioObjectID
}

/// Keeps YQUtilities's preferred microphone in sync with macOS' global input.
/// This is intentionally separate from the per-app output mixer: selecting a
/// microphone changes the system default input, without taps or audio capture.
final class AudioInputDeviceManager: ObservableObject {
    static let shared = AudioInputDeviceManager()

    @Published private(set) var inputDevices: [MixerInputDevice] = []
    @Published private(set) var preferredInputDeviceUID: String?
    @Published private(set) var currentInputDeviceUID: String?
    @Published private(set) var effectiveInputDeviceUID: String?
    @Published private(set) var inputVolume: Double?
    @Published private(set) var preferredUnavailable = false
    @Published private(set) var lastError: String?

    private var listenerInstalled = false
    /// Stored so stop() can remove the HAL listeners when the mixer leaves
    /// the hub.
    private var globalListeners: [AudioObjectPropertySelector] = []
    private var volumeDeviceID: AudioObjectID?
    private var volumeListenerAddresses: [AudioObjectPropertyAddress] = []
    private var volumeRefreshGeneration = 0
    private let volumeWriteLock = NSLock()
    private var volumeWriteLifetime = UUID()
    private var applyingPreferred = false
    private var refreshPending = false
    private var lastListenerRefreshAt: CFAbsoluteTime = 0
    /// Same arbitration as the mixer: the device sweep reads the audio HAL off
    /// the main thread, one reader at a time, and a sweep the manager no longer
    /// wants is dropped instead of publishing what it saw.
    private var refresh = MixerRefreshCoordinator()
    /// Every CoreAudio call of a refresh runs here, and every HAL notification
    /// is delivered here. A device being reconfigured can hold a property read
    /// for as long as the audio daemon holds the device, and that is exactly
    /// the moment the listeners fire.
    private let halQueue = DispatchQueue(label: "com.yqsoftware.utilities.audioinput.hal", qos: .userInitiated)
    /// The system input before the singular preferred-microphone behavior
    /// changed it, and the device that behavior applied. Priority selections
    /// clear this pair and become the new system choice instead of a temporary
    /// override that stop() would undo.
    private var inputDeviceBeforeOverride: String?
    private var appliedInputDeviceUID: String?
    /// True while Audio device priority is steering the input: the singular
    /// preferred-input enforcement steps aside so the two do not fight.
    private(set) var inputPriorityIsActive = false

    private init() {}

    /// The microphone selector lives in the mixer panel section, so it
    /// follows the mixer's hub availability.
    func syncWithPreferences() {
        inputPriorityIsActive = AppFeature.audioPriority.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.audioPriorityInputEnabled)
        if AppFeature.mixer.isAvailable || AppFeature.audioPriority.isAvailable {
            start()
        } else {
            stop()
        }
    }

    func start() {
        guard !listenerInstalled else {
            refreshAndApply()
            return
        }
        listenerInstalled = true
        installListener(selector: kAudioHardwarePropertyDevices)
        installListener(selector: kAudioHardwarePropertyDefaultInputDevice)
        refreshAndApply()
    }

    func stop() {
        removeVolumeListeners()
        // A priority pick is permanent, even if a temporary override preceded it.
        if inputPriorityIsActive {
            (inputDeviceBeforeOverride, appliedInputDeviceUID) = (nil, nil)
        } else {
            restoreOriginalInputDevice()
        }

        guard listenerInstalled else { return }
        listenerInstalled = false
        refresh.discardInFlight()

        // Only successful registrations have a matching callback to detach.
        let registered = globalListeners
        globalListeners = []
        let system = AudioObjectID(kAudioObjectSystemObject)
        let client = listenerClient
        for selector in registered {
            var property = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListener(system, &property, Self.listenerCallback, client)
        }

        func reset<Value: Equatable>(_ key: ReferenceWritableKeyPath<AudioInputDeviceManager, Value>,
                                     to value: Value) {
            if self[keyPath: key] != value { self[keyPath: key] = value }
        }
        reset(\.inputDevices, to: [])
        reset(\.preferredUnavailable, to: false)
        reset(\.lastError, to: nil)
        reset(\.inputVolume, to: nil)
        inputPriorityIsActive = false
    }

    func setInputPriorityActive(_ active: Bool) {
        guard inputPriorityIsActive != active else { return }
        inputPriorityIsActive = active
        refresh.discardInFlight()
        if listenerInstalled { refreshAndApply() }
    }

    func setPreferredInputDeviceUID(_ uid: String?) {
        volumeWriteLock.withLock { volumeWriteLifetime = UUID() }
        let sanitized = Defaults.sanitizedPreferredInputDeviceUID(uid)
        // While priority owns input selection, the picker follows the actual
        // current device. Keep the dormant single preferred choice untouched
        // so it can resume when priority is disabled.
        if inputPriorityIsActive {
            if let sanitized { setCurrentInputDeviceUID(sanitized) }
            return
        }
        if let sanitized {
            UserDefaults.standard.set(sanitized, forKey: DefaultsKey.preferredInputDevice)
        } else {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.preferredInputDevice)
        }
        preferredInputDeviceUID = sanitized
        lastError = nil
        // The choice supersedes a sweep still reading the HAL: that one saw the
        // previous preference and would publish it back for an instant.
        refresh.discardInFlight()
        refreshAndApply()
    }

    /// Points the system input at a concrete device without changing the
    /// dormant preferred-microphone setting. A successful selection becomes
    /// the new persistent system choice, so it also supersedes any restoration
    /// record left by the singular preferred-microphone behavior. The HAL write
    /// runs off-main: a device connecting or disappearing is exactly when
    /// CoreAudio may block.
    func setCurrentInputDeviceUID(_ uid: String) {
        // Even a repeated selection ends a pending slider gesture.
        volumeWriteLock.withLock { volumeWriteLifetime = UUID() }
        guard listenerInstalled, currentInputDeviceUID != uid else { return }
        guard let target = inputDevices.first(where: { $0.uid == uid })?.audioObjectID else { return }

        // A successful request retires the override. Only the next hardware
        // snapshot can tell the picker which device actually became current.
        let reconcile: (String?) -> Void = { [weak self] error in
            guard let self, self.listenerInstalled else { return }
            if error == nil {
                (self.inputDeviceBeforeOverride, self.appliedInputDeviceUID) = (nil, nil)
            }
            if self.lastError != error { self.lastError = error }
            self.refreshAndApply()
        }

        refresh.discardInFlight()
        halQueue.async {
            let status = Self.setDefaultInputDevice(target)
            let error = status == noErr ? nil : "OSStatus \(status)"
            DispatchQueue.main.async { reconcile(error) }
        }
    }

    func setInputVolume(_ volume: Double) {
        guard listenerInstalled, volume.isFinite, inputVolume != nil,
              let uid = effectiveInputDeviceUID, let deviceID = volumeDeviceID,
              inputDevices.first(where: { $0.uid == uid })?.audioObjectID == deviceID,
              let unmuted = MicMuteService.shared.inputVolumeAdjustmentLifetime else { return }

        let level = min(1, max(0, volume))
        let selection = volumeWriteLock.withLock { volumeWriteLifetime }
        volumeRefreshGeneration &+= 1
        if inputVolume != level { inputVolume = level }

        halQueue.async { [weak self] in
            guard let self else { return }
            let mute = MicMuteService.shared
            func sameSelection() -> Bool {
                self.volumeWriteLock.withLock { self.volumeWriteLifetime == selection }
            }
            func mayWrite() -> Bool {
                // A HAL read can block. Check both lifetimes after resolving the route.
                guard Self.defaultInputDeviceID() == deviceID,
                      Self.inputDeviceUID(for: deviceID) == uid else { return false }
                return mute.inputVolumeAdjustmentLifetime == unmuted && sameSelection()
            }
            func submit(_ control: AudioObjectPropertyAddress) -> OSStatus? {
                mute.writeMixerGain(for: uid, isCurrent: mayWrite) {
                    var address = control
                    var gain = Float32(level)
                    return AudioObjectSetPropertyData(deviceID, &address, 0, nil,
                                                      UInt32(MemoryLayout.size(ofValue: gain)), &gain)
                }
            }

            mute.withUnmutedInput(lifetime: unmuted) {
                Self.writeInputVolume(on: deviceID, write: submit)
            }
            // An ignored or rounded write still needs an authoritative read.
            DispatchQueue.main.async {
                if sameSelection() { self.scheduleVolumeRefresh(for: deviceID) }
            }
        }
    }

    /// The smallest possible answer to a change: the system decides which
    /// thread this arrives on, so it only asks the main thread for a refresh
    /// and returns. The reading that follows happens away from the main
    /// thread. Handing a closure back to be removed never matches the one that
    /// was registered, so the plain callback is what makes stopping work.
    private static let listenerCallback: AudioObjectPropertyListenerProc = { _, _, _, client in
        guard let client else { return noErr }
        let manager = Unmanaged<AudioInputDeviceManager>.fromOpaque(client).takeUnretainedValue()
        DispatchQueue.main.async { manager.scheduleListenerRefresh() }
        return noErr
    }

    private static let volumeListenerCallback: AudioObjectPropertyListenerProc = {
        device, _, _, client in
        guard let client else { return noErr }
        let manager = Unmanaged<AudioInputDeviceManager>.fromOpaque(client).takeUnretainedValue()
        DispatchQueue.main.async { manager.scheduleVolumeRefresh(for: device) }
        return noErr
    }

    /// Unretained is safe here and only here: this is a single instance that
    /// lives as long as the app.
    private var listenerClient: UnsafeMutableRawPointer {
        Unmanaged.passUnretained(self).toOpaque()
    }

    private func installListener(selector: AudioObjectPropertySelector) {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject),
                                             &address,
                                             Self.listenerCallback,
                                             listenerClient) == noErr else { return }
        globalListeners.append(selector)
    }

    /// Same coalescing as AppVolumeMixer.scheduleListenerRefresh: one hardware
    /// event fires both listeners back-to-back, and a busy audio HAL keeps the
    /// stream going. Isolated notifications refresh immediately; bursts fold
    /// into a single trailing refresh.
    private func scheduleListenerRefresh() {
        guard !refreshPending else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let elapsed = now - lastListenerRefreshAt
        if elapsed >= Self.listenerRefreshInterval {
            lastListenerRefreshAt = now
            refreshAndApply()
            return
        }
        refreshPending = true
        let delay = Self.listenerRefreshInterval - elapsed
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            self.lastListenerRefreshAt = CFAbsoluteTimeGetCurrent()
            self.refreshAndApply()
        }
    }

    private static let listenerRefreshInterval: CFAbsoluteTime = 0.2

    /// The main-thread state one sweep needs, copied in.
    private struct RefreshRequest {
        let savedUID: String?
        let inputDeviceBeforeOverride: String?
        let mayApplyPreferred: Bool
        let priorityIsActive: Bool
        let preferredInputIsActive: Bool
        let volumeGeneration: Int
    }

    /// Everything one sweep read from the HAL, handed back to the main thread.
    private struct RefreshSnapshot {
        let savedUID: String?
        let currentUID: String?
        let devices: [MixerInputDevice]
        let resolution: MixerInputRouteResolution
        let inputVolume: Double?
        let volumeGeneration: Int
        /// Non-nil when this sweep actually pointed the system input at the
        /// preferred device; the write has already happened on the HAL.
        let applied: AppliedInput?
    }

    private struct AppliedInput {
        let device: MixerInputDevice
        let status: OSStatus
        let deviceBeforeOverride: String?
    }

    /// Kicks off one sweep. Reading the devices and pointing the system input
    /// at the preferred one are HAL calls and run on `halQueue`; every
    /// published property is written back on the main thread.
    private func refreshAndApply() {
        // A throttled refresh can land after stop(); watching is over.
        guard listenerInstalled else { return }
        // One reader at a time; a request that arrives meanwhile is remembered
        // and runs with the values the current sweep is about to publish.
        guard let generation = refresh.begin() else { return }
        let request = RefreshRequest(
            savedUID: Defaults.sanitizedPreferredInputDeviceUID(
                UserDefaults.standard.string(forKey: DefaultsKey.preferredInputDevice)),
            inputDeviceBeforeOverride: inputDeviceBeforeOverride,
            mayApplyPreferred: !applyingPreferred && !inputPriorityIsActive,
            priorityIsActive: inputPriorityIsActive,
            preferredInputIsActive: AppFeature.mixer.isAvailable,
            volumeGeneration: volumeRefreshGeneration)

        halQueue.async { [weak self] in
            let snapshot = Self.readSnapshot(request)
            DispatchQueue.main.async {
                self?.apply(snapshot, generation: generation)
            }
        }
    }

    /// Runs on `halQueue`. Every CoreAudio call of a sweep happens here.
    private static func readSnapshot(_ request: RefreshRequest) -> RefreshSnapshot {
        let current = defaultInputDeviceUID()
        let devices = inputDevices(defaultUID: current)
        let route = MixerRoutingSupport.resolveInputDevice(
            preferredUID: request.savedUID, availableUIDs: Set(devices.map(\.uid)), currentUID: current,
            priorityIsActive: request.priorityIsActive, preferredInputIsActive: request.preferredInputIsActive)
        let target = devices.first { $0.uid == route.effectiveUID }
        var applied: AppliedInput?
        if let target, request.mayApplyPreferred && route.shouldApplyPreferred {
            applied = AppliedInput(device: target, status: setDefaultInputDevice(target.audioObjectID),
                                   deviceBeforeOverride: request.inputDeviceBeforeOverride ?? current)
        }
        // Sample only after any attempted change, including a failed write.
        let gain = target.flatMap { volumeReading(on: $0.audioObjectID, uid: $0.uid)?.gain }
        return RefreshSnapshot(savedUID: request.savedUID, currentUID: current, devices: devices,
                               resolution: route, inputVolume: gain,
                               volumeGeneration: request.volumeGeneration, applied: applied)
    }

    /// Main thread. Publishes one sweep in the same order the synchronous
    /// version used.
    private func apply(_ snapshot: RefreshSnapshot, generation: Int) {
        guard refresh.finish(generation) else {
            // A stale write still matters when restoring the original device.
            guard let change = snapshot.applied, change.status == noErr else { return }
            if inputDeviceBeforeOverride == nil { inputDeviceBeforeOverride = change.deviceBeforeOverride }
            appliedInputDeviceUID = change.device.uid
            return
        }
        let repeatSweep = refresh.takeRepeatRequest()
        guard listenerInstalled else { return }
        defer { if repeatSweep { refreshAndApply() } }

        func publish<Value: Equatable>(_ key: ReferenceWritableKeyPath<AudioInputDeviceManager, Value>,
                                        _ value: Value) {
            if self[keyPath: key] != value { self[keyPath: key] = value }
        }
        publish(\.preferredInputDeviceUID, snapshot.savedUID)
        publish(\.currentInputDeviceUID, snapshot.currentUID)
        let route = snapshot.resolution
        let moved = effectiveInputDeviceUID != route.effectiveUID
        publish(\.effectiveInputDeviceUID, route.effectiveUID)
        publish(\.preferredUnavailable, route.selectedUnavailable)
        publish(\.inputDevices, snapshot.devices)

        let device = snapshot.devices.first { $0.uid == route.effectiveUID }?.audioObjectID
        let useReading = moved || device != volumeDeviceID || snapshot.volumeGeneration == volumeRefreshGeneration
        updateVolumeListeners(for: device)
        if useReading { publish(\.inputVolume, snapshot.inputVolume) }
        if let change = snapshot.applied { applyPreferredInputDevice(change) }
    }

    /// Main thread. Records the outcome of a system input change the sweep
    /// already made on the HAL.
    private func applyPreferredInputDevice(_ applied: AppliedInput) {
        applyingPreferred = true
        defer { applyingPreferred = false }

        // Keep the original route across retries and successive preferences.
        inputDeviceBeforeOverride = inputDeviceBeforeOverride ?? applied.deviceBeforeOverride
        let error = applied.status == noErr ? nil : "OSStatus \(applied.status)"
        if lastError != error { lastError = error }
        guard error == nil else { return }

        let selected = applied.device.uid
        appliedInputDeviceUID = selected
        if currentInputDeviceUID != selected { currentInputDeviceUID = selected }
        if effectiveInputDeviceUID != selected { effectiveInputDeviceUID = selected }

        // Copy on the first changed flag and publish the list once, in its existing order.
        var rows = inputDevices
        var changed = false
        for (index, row) in inputDevices.enumerated() {
            let isDefault = row.uid == selected
            guard row.isDefault != isDefault else { continue }
            rows[index] = MixerInputDevice(id: row.id, uid: row.uid, name: row.name,
                                           isDefault: isDefault, priorityTier: row.priorityTier,
                                           audioObjectID: row.audioObjectID)
            changed = true
        }
        if changed { inputDevices = rows }
    }

    /// Hands the system input back the way it was found. Only when the app is
    /// still the last one to have set it: if something else picked a
    /// microphone since, that choice stays.
    ///
    /// Deliberately synchronous on the main thread even though it reads and
    /// writes the HAL: `stop()` runs while the app is quitting, so the system
    /// setting has to go back before the process does.
    private func restoreOriginalInputDevice() {
        guard let previous = takeInputOverride() else { return }
        let devices = Self.inputDevices(defaultUID: nil)
        let target = MixerRoutingSupport.restorableInputDeviceUID(
            originalUID: previous.original, appliedUID: previous.applied,
            currentUID: Self.defaultInputDeviceUID(), availableUIDs: Set(devices.lazy.map(\.uid)))
        guard let target, let device = devices.first(where: { $0.uid == target }) else { return }
        _ = Self.setDefaultInputDevice(device.audioObjectID)
    }

    // Consume only a complete override, before a HAL read or write can fail.
    private func takeInputOverride() -> (original: String, applied: String)? {
        guard let original = inputDeviceBeforeOverride, let applied = appliedInputDeviceUID else { return nil }
        (inputDeviceBeforeOverride, appliedInputDeviceUID) = (nil, nil)
        return (original, applied)
    }

    private static func setDefaultInputDevice(_ deviceID: AudioObjectID) -> OSStatus {
        var nextDeviceID = deviceID
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                          &address,
                                          0,
                                          nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size),
                                          &nextDeviceID)
    }

    private static let inputVolumeSelectors: [AudioObjectPropertySelector] = [
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyVolumeScalar,
    ]

    private static func mainInputVolumeAddresses() -> [AudioObjectPropertyAddress] {
        inputVolumeSelectors.map { selector in
            AudioObjectPropertyAddress(mSelector: selector,
                                       mScope: kAudioDevicePropertyScopeInput,
                                       mElement: kAudioObjectPropertyElementMain)
        }
    }

    private static func channelInputVolumeAddresses(for deviceID: AudioObjectID) -> [AudioObjectPropertyAddress] {
        var layout = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var capacity: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &layout, 0, nil, &capacity) == noErr,
              capacity >= MemoryLayout<AudioBufferList>.size else { return [] }

        let channels = withUnsafeTemporaryAllocation(
            byteCount: Int(capacity), alignment: MemoryLayout<AudioBufferList>.alignment
        ) { storage -> Int in
            var bytes = capacity
            guard let base = storage.baseAddress,
                  AudioObjectGetPropertyData(deviceID, &layout, 0, nil, &bytes, base) == noErr,
                  bytes <= capacity, bytes >= MemoryLayout<AudioBufferList>.size else { return 0 }

            // The stream layout may shrink between the size query and the read.
            let list = base.assumingMemoryBound(to: AudioBufferList.self)
            let count = Int(list.pointee.mNumberBuffers)
            guard count > 0, AudioBufferList.sizeInBytes(maximumBuffers: count) <= bytes else { return 0 }
            return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
        }
        guard let count = AudioObjectPropertyElement(exactly: channels) else { return [] }
        return (0..<count).map { offset in
            AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar,
                                       mScope: kAudioDevicePropertyScopeInput, mElement: offset + 1)
        }
    }

    private func updateVolumeListeners(for deviceID: AudioObjectID?) {
        guard deviceID != volumeDeviceID else { return }
        removeVolumeListeners()

        // Explicit read-back still needs the device when all registrations fail.
        volumeDeviceID = deviceID
        guard let deviceID else { return }
        let main = Self.mainInputVolumeAddresses()
        let channels = Self.channelInputVolumeAddresses(for: deviceID)
        for address in main { observeInputVolume(address, on: deviceID) }
        for address in channels { observeInputVolume(address, on: deviceID) }
    }

    private func observeInputVolume(_ control: AudioObjectPropertyAddress, on device: AudioObjectID) {
        var address = control
        guard Self.isSettable(device, &address) else { return }
        let status = AudioObjectAddPropertyListener(device, &address, Self.volumeListenerCallback, listenerClient)
        if status == noErr { volumeListenerAddresses.append(address) }
    }

    private func removeVolumeListeners() {
        volumeWriteLock.withLock { volumeWriteLifetime = UUID() }
        volumeRefreshGeneration &+= 1
        guard let deviceID = volumeDeviceID else {
            volumeListenerAddresses.removeAll()
            return
        }
        for var address in volumeListenerAddresses {
            AudioObjectRemovePropertyListener(deviceID,
                                              &address,
                                              Self.volumeListenerCallback,
                                              listenerClient)
        }
        volumeListenerAddresses.removeAll()
        volumeDeviceID = nil
    }

    private func scheduleVolumeRefresh(for deviceID: AudioObjectID) {
        guard listenerInstalled, deviceID == volumeDeviceID, let uid = effectiveInputDeviceUID else { return }
        volumeRefreshGeneration &+= 1
        let ticket = volumeRefreshGeneration
        func accepts(_ manager: AudioInputDeviceManager) -> Bool {
            manager.listenerInstalled && manager.volumeDeviceID == deviceID
                && manager.effectiveInputDeviceUID == uid && manager.volumeRefreshGeneration == ticket
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self, accepts(self) else { return }
            self.halQueue.async { [weak self] in
                guard let sample = Self.volumeReading(on: deviceID, uid: uid) else { return }
                DispatchQueue.main.async {
                    guard let self, accepts(self), self.inputVolume != sample.gain else { return }
                    self.inputVolume = sample.gain
                }
            }
        }
    }

    /// A matching device can legitimately have no readable gain.
    private static func volumeReading(on deviceID: AudioObjectID, uid: String) -> (uid: String, gain: Double?)? {
        guard inputDeviceUID(for: deviceID) == uid else { return nil }
        let gain = inputVolume(for: deviceID).map(Double.init)
        guard inputDeviceUID(for: deviceID) == uid else { return nil }
        return (uid, gain)
    }

    private static func isSettable(_ deviceID: AudioObjectID,
                                   _ address: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr
            && settable.boolValue
    }

    private static func inputVolume(for deviceID: AudioObjectID) -> Float32? {
        func sample(_ control: AudioObjectPropertyAddress) -> Float32? {
            var address = control
            guard isSettable(deviceID, &address) else { return nil }
            var value: Float32 = 0
            var bytes = UInt32(MemoryLayout<Float32>.size)
            let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &bytes, &value)
            return status == noErr ? value : nil
        }
        for control in mainInputVolumeAddresses() {
            if let volume = sample(control) {
                return volume.isFinite ? min(max(volume, 0), 1) : nil
            }
        }

        var total: Float32 = 0
        var count = 0
        var valid = true
        for channel in channelInputVolumeAddresses(for: deviceID) {
            guard let value = sample(channel) else { continue }
            valid = valid && value.isFinite
            total += value
            count += 1
        }
        guard valid, count > 0 else { return nil }
        return min(max(total / Float32(count), 0), 1)
    }

    private static func writeInputVolume(on deviceID: AudioObjectID,
                                         write: (AudioObjectPropertyAddress) -> OSStatus?) {
        // Prefer a master control and stop at the first successful selector so
        // devices exposing both master and channels keep their channel balance.
        for var address in mainInputVolumeAddresses() where isSettable(deviceID, &address) {
            guard let status = write(address), status != noErr else { return }
        }

        // With no usable master, every writable channel must be updated or a
        // channel-only microphone would remain partially unchanged.
        for var address in channelInputVolumeAddresses(for: deviceID) where isSettable(deviceID, &address) {
            guard write(address) != nil else { return }
        }
    }

    private static func inputDevices(defaultUID: String?) -> [MixerInputDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                             &address, 0, nil, &size) == noErr else { return [] }
        var deviceIDs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                         &address, 0, nil, &size, &deviceIDs) == noErr else { return [] }

        func excluded(_ device: AudioObjectID, by selector: AudioObjectPropertySelector,
                      whenSet: Bool, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
            var flag: UInt32 = whenSet ? 0 : 1
            return read(device, selector, &flag, scope: scope) && (flag != 0) == whenSet
        }
        let devices = deviceIDs.compactMap { id -> MixerInputDevice? in
            guard hasInputStreams(id),
                  !excluded(id, by: kAudioDevicePropertyDeviceIsAlive, whenSet: false),
                  !excluded(id, by: kAudioDevicePropertyIsHidden, whenSet: true),
                  !excluded(id, by: kAudioDevicePropertyDeviceCanBeDefaultDevice, whenSet: false,
                            scope: kAudioObjectPropertyScopeInput),
                  let uid = inputDeviceUID(for: id) else { return nil }
            var label = "" as CFString
            let name = read(id, kAudioObjectPropertyName, &label) ? label as String : uid
            guard !MicMuteSupport.isOwnDevice(name: name) else { return nil }
            var transport: UInt32 = 0
            _ = read(id, kAudioDevicePropertyTransportType, &transport)
            return MixerInputDevice(id: uid, uid: uid, name: name, isDefault: uid == defaultUID,
                                    priorityTier: .init(transportType: transport), audioObjectID: id)
        }

        return devices.sorted { lhs, rhs in
            MixerRoutingSupport.deviceDisplayOrderedBefore(
                isDefault: lhs.isDefault, name: lhs.name, uid: lhs.uid,
                otherIsDefault: rhs.isDefault, otherName: rhs.name, otherUID: rhs.uid)
        }
    }

    private static func hasInputStreams(_ deviceID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr
            && size >= MemoryLayout<AudioObjectID>.size
    }

    private static func defaultInputDeviceID() -> AudioObjectID? {
        var defaultDevice = AudioObjectID(0)
        guard read(AudioObjectID(kAudioObjectSystemObject),
                   kAudioHardwarePropertyDefaultInputDevice, &defaultDevice),
              defaultDevice != 0 else { return nil }
        return defaultDevice
    }

    private static func inputDeviceUID(for deviceID: AudioObjectID) -> String? {
        var uidRef: CFString = "" as CFString
        guard read(deviceID, kAudioDevicePropertyDeviceUID, &uidRef) else { return nil }
        let uid = uidRef as String
        return uid.isEmpty ? nil : uid
    }

    private static func defaultInputDeviceUID() -> String? {
        defaultInputDeviceID().flatMap(inputDeviceUID(for:))
    }

    @discardableResult
    private static func read<T>(_ object: AudioObjectID,
                                _ selector: AudioObjectPropertySelector,
                                _ value: inout T,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size,
                                       UnsafeMutableRawPointer(pointer)) == noErr
        }
    }
}
