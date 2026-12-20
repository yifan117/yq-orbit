// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Coordinate device changes with independent input and output state.

import Combine
import Foundation

/// Automatically selects the highest-priority connected audio device.
///
/// Maintains independent ordered lists for system outputs and microphones.
/// When a higher-priority device connects, it becomes active. When the active
/// device disconnects, the next available prioritized device takes over. When
/// no prioritized device is available, the current macOS selection is left
/// alone, and so is a device the lists have not ranked yet: it joins first
/// when macOS switches to it, and below the other hardware when it does not.
///
/// The feature has its own enable flags for output and input, so one can be
/// automated while the other stays under manual control. It reuses the
/// device enumeration and default-device writes owned by `AppVolumeMixer` and
/// `AudioInputDeviceManager` without starting per-app process taps or audio
/// capture.
final class AudioPriorityService: ObservableObject {
    static let shared = AudioPriorityService()

    @Published private(set) var outputPriorityEnabled = false
    @Published private(set) var inputPriorityEnabled = false
    @Published private(set) var outputPriorityUIDs: [String] = []
    @Published private(set) var inputPriorityUIDs: [String] = []
    @Published private(set) var deviceNames: [String: String] = [:]

    private var cancellables = Set<AnyCancellable>()
    private var enforceDebounce: DispatchWorkItem?
    private enum Direction { case input, output }

    // Hardware churn and user edits share a timer, but decisions are made
    // independently. Empty startup snapshots do not establish a baseline.
    private struct Inventory {
        private var settled: Set<String>?
        private var latest: Set<String>?
        var edited = false
        var unplaced = Set<String>()

        enum Update { case ignore, initial, pending }

        mutating func observe(_ devices: Set<String>) -> Update {
            if settled != nil {
                latest = devices
                return .pending
            }
            guard !devices.isEmpty else { return .ignore }
            settled = devices
            return .initial
        }

        mutating func settle() -> Bool {
            defer { edited = false }
            guard let latest else { return edited }
            let changed = MixerRoutingSupport.deviceAvailabilityChanged(previousUIDs: settled, currentUIDs: latest)
            settled = latest
            self.latest = nil
            return edited || changed
        }

        func target(order: [String], available: Set<String>, current: String?) -> String? {
            if let current, unplaced.contains(current) { return nil }
            let preferred = MixerRoutingSupport.firstAvailablePriorityDeviceUID(orderedUIDs: order, availableUIDs: available)
            return MixerRoutingSupport.shouldSwitchToDevice(targetUID: preferred, currentUID: current) ? preferred : nil
        }

        mutating func place(in order: [String], available: Set<String>, current: String?,
                            tier: (String) -> MixerRoutingSupport.PriorityTier) -> [String] {
            let connected = unplaced.intersection(available)
            unplaced.removeAll()
            return connected.sorted().reduce(order) { list, uid in
                MixerRoutingSupport.placingNewPriorityDevice(uid, in: list, isCurrent: uid == current, tier: tier)
            }
        }
    }

    private var output = Inventory()
    private var input = Inventory()
    private var placementWork: DispatchWorkItem?
    private var started = false

    private init() {}

    // MARK: - Lifecycle

    func syncWithPreferences() {
        if AppFeature.audioPriority.isAvailable {
            start()
        } else {
            stop()
        }
    }

    func start() {
        let subscribe = !started
        started = true
        loadPreferences()
        AudioInputDeviceManager.shared.setInputPriorityActive(inputPriorityEnabled)
        defer { refreshLists() }
        guard subscribe else { return }

        // The published device models also change when only the default flag
        // changes. Compare eligible UID sets so a manual selection anywhere
        // remains in effect until hardware changes or the user edits priority.
        AppVolumeMixer.shared.$outputDevices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.observe(Set($0.filter(\.canBeDefaultOutput).map(\.uid)), on: .output) }
            .store(in: &cancellables)

        AudioInputDeviceManager.shared.$inputDevices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.observe(Set($0.map(\.uid)), on: .input) }
            .store(in: &cancellables)
    }

    private func refreshLists() {
        mergeAvailableDevicesIntoPriorityLists()
        updateDeviceNames()
    }

    func stop() {
        started = false
        cancellables.removeAll()
        enforceDebounce?.cancel()
        enforceDebounce = nil
        output = Inventory()
        input = Inventory()
        placementWork?.cancel()
        placementWork = nil
        if outputPriorityEnabled { outputPriorityEnabled = false }
        if inputPriorityEnabled { inputPriorityEnabled = false }
        AudioInputDeviceManager.shared.setInputPriorityActive(false)
    }

    // MARK: - Preference loading

    private func loadPreferences() {
        let defaults = UserDefaults.standard
        outputPriorityEnabled = defaults.bool(forKey: DefaultsKey.audioPriorityOutputEnabled)
        inputPriorityEnabled = defaults.bool(forKey: DefaultsKey.audioPriorityInputEnabled)
        outputPriorityUIDs = Defaults.sanitizedAudioPriorityUIDs(
            defaults.array(forKey: DefaultsKey.audioPriorityOutputUIDs) ?? [])
        inputPriorityUIDs = Defaults.sanitizedAudioPriorityUIDs(
            defaults.array(forKey: DefaultsKey.audioPriorityInputUIDs) ?? [])
        deviceNames = Defaults.sanitizedAudioPriorityDeviceNames(
            defaults.dictionary(forKey: DefaultsKey.audioPriorityDeviceNames) ?? [:])
    }

    // MARK: - Public API (UI)

    func setOutputPriorityEnabled(_ enabled: Bool) { setEnabled(enabled, on: .output) }
    func setInputPriorityEnabled(_ enabled: Bool) { setEnabled(enabled, on: .input) }
    func setOutputPriorityUIDs(_ uids: [String]) { store(uids, on: .output, userEdit: true) }
    func setInputPriorityUIDs(_ uids: [String]) { store(uids, on: .input, userEdit: true) }

    private func setEnabled(_ enabled: Bool, on side: Direction) {
        let previous = side == .input ? inputPriorityEnabled : outputPriorityEnabled
        switch side {
        case .input:
            UserDefaults.standard.set(enabled, forKey: DefaultsKey.audioPriorityInputEnabled)
            inputPriorityEnabled = enabled
            AudioInputDeviceManager.shared.setInputPriorityActive(enabled)
        case .output:
            UserDefaults.standard.set(enabled, forKey: DefaultsKey.audioPriorityOutputEnabled)
            outputPriorityEnabled = enabled
        }
        refreshLists()
        if enabled && !previous { requestSwitch(on: side) }
    }

    private func requestSwitch(on side: Direction) {
        switch side {
        case .input: input.edited = true
        case .output: output.edited = true
        }
        scheduleEnforcement()
    }

    // Only explicit edits can remove the preference entirely or trigger a
    // switch. Discovery persists the ranking without pre-empting macOS.
    private func store(_ list: [String], on side: Direction, userEdit: Bool = false) {
        let order = Defaults.sanitizedAudioPriorityUIDs(list)
        let key = side == .input ? DefaultsKey.audioPriorityInputUIDs : DefaultsKey.audioPriorityOutputUIDs
        guard order != (side == .input ? inputPriorityUIDs : outputPriorityUIDs) else { return }
        if userEdit {
            if order.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
            else { UserDefaults.standard.set(order, forKey: key) }
        }
        switch side {
        case .input: inputPriorityUIDs = order
        case .output: outputPriorityUIDs = order
        }
        guard userEdit else { UserDefaults.standard.set(order, forKey: key); return }
        updateDeviceNames()
        if side == .input ? inputPriorityEnabled : outputPriorityEnabled { requestSwitch(on: side) }
    }

    /// Removes a disconnected entry. A connected device stays, because the
    /// list would add it straight back.
    func removeOutputPriorityUID(_ uid: String) {
        guard !isOutputAvailable(uid) else { return }
        setOutputPriorityUIDs(outputPriorityUIDs.filter { $0 != uid })
    }

    func removeInputPriorityUID(_ uid: String) {
        guard !isInputAvailable(uid) else { return }
        setInputPriorityUIDs(inputPriorityUIDs.filter { $0 != uid })
    }

    // MARK: - Device name tracking

    /// Updates the stored last-known-name map for UIDs that are currently in a
    /// priority list, using the names observed by the shared device services.
    private func updateDeviceNames() {
        let allPriorityUIDs = Set(outputPriorityUIDs + inputPriorityUIDs)
        guard !allPriorityUIDs.isEmpty else {
            if !deviceNames.isEmpty {
                deviceNames = [:]
                UserDefaults.standard.removeObject(forKey: DefaultsKey.audioPriorityDeviceNames)
            }
            return
        }
        var names = deviceNames
        for device in AppVolumeMixer.shared.outputDevices where allPriorityUIDs.contains(device.uid) {
            names[device.uid] = device.name
        }
        for device in AudioInputDeviceManager.shared.inputDevices where allPriorityUIDs.contains(device.uid) {
            names[device.uid] = device.name
        }
        // Prune entries no longer in any list.
        names = names.filter { allPriorityUIDs.contains($0.key) }
        if names != deviceNames {
            deviceNames = names
            UserDefaults.standard.set(names, forKey: DefaultsKey.audioPriorityDeviceNames)
        }
    }

    /// Keeps the editor as a complete ordered device list. Existing and
    /// disconnected entries retain their positions. An empty list starts with
    /// the current device, built-in devices, other hardware and then virtual
    /// or aggregate devices. A device the list has never seen waits a moment
    /// for macOS to settle before it gets a place (see `placeNewDevices`), so
    /// headphones macOS just switched to are not taken back while unranked.
    private func mergeAvailableDevicesIntoPriorityLists() {
        let mixer = AppVolumeMixer.shared
        let devices = mixer.outputDevices.filter(\.canBeDefaultOutput)
        let outputs = devices.map(\.uid)
        if outputPriorityUIDs.isEmpty {
            store(MixerRoutingSupport.initialPriorityList(availableUIDs: outputs,
                  currentUID: mixer.currentOutputDeviceUID, tier: outputTier), on: .output)
        } else {
            let routes = devices.map { (uid: $0.uid, name: $0.name, isAirPlay: $0.isAirPlay) }
            let rebound = MixerRoutingSupport.rebindingAirPlayOutputs(outputPriorityUIDs, connected: routes,
                                                                       storedNames: deviceNames)
            store(rebound, on: .output)
            output.unplaced.subtract(outputPriorityUIDs)
            let arrivals = Set(outputs).subtracting(outputPriorityUIDs)
            output.unplaced.formUnion(arrivals)
            if !arrivals.isEmpty { schedulePlacement() }
        }

        let manager = AudioInputDeviceManager.shared
        let inputs = manager.inputDevices.map(\.uid)
        if inputPriorityUIDs.isEmpty {
            store(MixerRoutingSupport.initialPriorityList(availableUIDs: inputs,
                  currentUID: manager.currentInputDeviceUID, tier: inputTier), on: .input)
        } else {
            let arrivals = Set(inputs).subtracting(inputPriorityUIDs)
            input.unplaced.formUnion(arrivals)
            if !arrivals.isEmpty { schedulePlacement() }
        }
    }

    /// Long enough for macOS to switch to headphones or AirPods it just
    /// connected, which can land after the device itself appears.
    private static let newDevicePlacementDelay: TimeInterval = 2

    private func schedulePlacement() {
        placementWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.placeNewDevices() }
        placementWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.newDevicePlacementDelay, execute: work)
    }

    /// Gives each newly seen device that is still connected its place: first
    /// when it is the device in use, otherwise below the other hardware.
    private func placeNewDevices() {
        placementWork = nil
        guard started else { return }
        let mixer = AppVolumeMixer.shared
        let speakers = Set(mixer.outputDevices.filter(\.canBeDefaultOutput).map(\.uid))
        let order = output.place(in: outputPriorityUIDs, available: speakers,
                                 current: mixer.currentOutputDeviceUID, tier: outputTier)
        store(order, on: .output)

        let manager = AudioInputDeviceManager.shared
        let microphones = Set(manager.inputDevices.map(\.uid))
        let inputs = input.place(in: inputPriorityUIDs, available: microphones,
                                 current: manager.currentInputDeviceUID, tier: inputTier)
        store(inputs, on: .input)
        updateDeviceNames()
    }

    /// Devices that are not connected now keep the plain hardware tier.
    private func outputTier(_ uid: String) -> MixerRoutingSupport.PriorityTier {
        AppVolumeMixer.shared.outputDevices.first { $0.uid == uid }?.priorityTier ?? .hardware
    }

    private func inputTier(_ uid: String) -> MixerRoutingSupport.PriorityTier {
        AudioInputDeviceManager.shared.inputDevices.first { $0.uid == uid }?.priorityTier ?? .hardware
    }

    /// Returns the display name for a UID, preferring a currently connected
    /// device and falling back to the stored last-known name.
    func displayName(for uid: String) -> String? {
        if let device = AppVolumeMixer.shared.outputDevices.first(where: { $0.uid == uid }) {
            return device.name
        }
        if let device = AudioInputDeviceManager.shared.inputDevices.first(where: { $0.uid == uid }) {
            return device.name
        }
        return deviceNames[uid]
    }

    /// Whether a UID is currently connected and eligible as an output.
    func isOutputAvailable(_ uid: String) -> Bool {
        AppVolumeMixer.shared.outputDevices.contains { $0.uid == uid && $0.canBeDefaultOutput }
    }

    /// Whether a UID is currently connected and eligible as an input.
    func isInputAvailable(_ uid: String) -> Bool {
        AudioInputDeviceManager.shared.inputDevices.contains { $0.uid == uid }
    }

    // MARK: - Enforcement

    /// Coalesces connect/disconnect bursts and list edits into one pass. Core Audio can
    /// briefly publish an incomplete inventory while changing only the
    /// default device, so compare the final settled set with the last settled
    /// set instead of treating every intermediate publication as hardware.
    private static let eventEnforcementDelay: TimeInterval = 0.25

    private func observe(_ devices: Set<String>, on side: Direction) {
        let change = side == .input ? input.observe(devices) : output.observe(devices)
        guard change != .ignore else { return }
        refreshLists()
        if change == .pending { scheduleEnforcement() }
    }

    private func scheduleEnforcement() {
        guard started else { return }
        enforceDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.enforceAvailabilityChanges()
        }
        enforceDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.eventEnforcementDelay, execute: work)
    }

    private func enforceAvailabilityChanges() {
        guard started else { return }
        enforceDebounce = nil
        let speakersChanged = output.settle()
        let microphonesChanged = input.settle()
        refreshLists()

        if speakersChanged && outputPriorityEnabled {
            let mixer = AppVolumeMixer.shared
            let available = Set(mixer.outputDevices.filter(\.canBeDefaultOutput).map(\.uid))
            if let uid = output.target(order: outputPriorityUIDs, available: available,
                                       current: mixer.currentOutputDeviceUID) {
                mixer.setPriorityOutputDeviceUID(uid)
            }
        }
        if microphonesChanged && inputPriorityEnabled {
            let manager = AudioInputDeviceManager.shared
            let available = Set(manager.inputDevices.map(\.uid))
            if let uid = input.target(order: inputPriorityUIDs, available: available,
                                      current: manager.currentInputDeviceUID) {
                manager.setCurrentInputDeviceUID(uid)
            }
        }
    }
}
