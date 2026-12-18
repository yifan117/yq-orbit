import AppKit
import AudioToolbox
import Carbon.HIToolbox
import Combine
import CoreAudio

@MainActor final class OrbitAudioControlCenter: NSObject, ObservableObject, NSMenuDelegate {
    static let shared = OrbitAudioControlCenter()
    @Published private(set) var configurations: [OrbitAudioConfiguration] = []
    @Published private(set) var hotkeys: [OrbitAudioHotkey] = []
    @Published private(set) var pins: [String] = []
    @Published private(set) var muteLeases: [String: OrbitAudioMuteLease] = [:]
    @Published private(set) var error: String?
    @Published private(set) var activeConfiguration: UUID?
    @Published private(set) var soundVolume: Double?
    @Published private(set) var soundMuted: Bool?
    private var soundDevice: AudioObjectID?
    private var soundListeners: [(AudioObjectID,AudioObjectPropertyAddress,AudioObjectPropertyListenerBlock)] = []
    var softwareVolume: (String) -> Double? = { _ in nil }
    var setSoftwareVolume: (String, Double) throws -> Void = { _,_ in throw OrbitAudioControlError.unsupported }
    var meterLevel: (String) -> Float? = { _ in nil }
    var meterRequestsChanged: (Set<String>) -> Void = { _ in }
    var effectSettings: (String) -> OrbitAudioEffectSettings? = { _ in nil }
    var setEffectSettings: (String, OrbitAudioEffectSettings) throws -> Void = { _,_ in throw OrbitAudioControlError.unsupported }
    private var muteObserved = Set<String>()
    private var lastNonzero: [String: Double] = [:]
    var captureEffects: () -> Data? = { nil }
    var restoreEffects: (Data?) throws -> Void = { _ in }
    private let preferences: UserDefaults
    private var subscriptions = Set<AnyCancellable>()
    private var timers: [String: Timer] = [:]
    private var statusItems: [String: NSStatusItem] = [:]
    private var configurationItem: NSStatusItem?
    @Published private(set) var configurationMenuEnabled = false
    private var registered: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var active = false
    private var configurationTask: Task<Void,Error>?
    private var meterTimer: Timer?
    @Published private(set) var metersEnabled = false
    private let hal = DispatchQueue(label: "com.yqsoftware.orbit.audio-controls",qos: .userInitiated)
    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        super.init()
        if let data = preferences.data(forKey: "orbit.audio.configurations"), data.count <= 8_388_608,
           let rows = try? JSONDecoder().decode([OrbitAudioConfiguration].self,from: data) {
            var ids = Set<UUID>();configurations = Array(rows.filter { $0.valid && ids.insert($0.id).inserted }.prefix(32))
        }
        if let data = preferences.data(forKey: "orbit.audio.hotkeys"),data.count <= 65536,
           let rows = try? JSONDecoder().decode([OrbitAudioHotkey].self,from: data) {
            var keys = Set<String>()
            hotkeys = Array(rows.filter { $0.valid && keys.insert("\($0.keyCode):\($0.modifiers)").inserted }.prefix(64))
        }
        metersEnabled = preferences.bool(forKey: "orbit.audio.pinMeters")
        configurationMenuEnabled = preferences.bool(forKey: "orbit.audio.configurationMenu")
        pins = Array(Set(preferences.stringArray(forKey: "orbit.audio.pins") ?? []).filter { !$0.isEmpty && $0.count <= 1024 }.sorted().prefix(12))
    }
    func refreshSoftwareControls() { observedChange();objectWillChange.send() }
    func start() {
        guard !active, AppFeature.mixer.isAvailable else { return };active = true
        let mixer = AppVolumeMixer.shared
        mixer.$apps.combineLatest(mixer.$systemOutputVolume,AudioInputDeviceManager.shared.$inputVolume)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.observedChange() }
            }.store(in: &subscriptions)
        mixer.$currentSystemSoundOutputDeviceUID.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.watchSoundDevice() }
        }.store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelAllMutes(restoring: true) }
            }.store(in: &subscriptions)
        registerShortcuts();refreshPins();configureMeterTimer();refreshConfigurationMenu()
    }
    func stop() {
        configurationTask?.cancel();configurationTask = nil
        meterTimer?.invalidate();meterTimer = nil
        meterRequestsChanged([])
        OrbitMicrophoneMeter.shared.setPinned(false)
        cancelAllMutes(restoring: true);active = false;subscriptions.removeAll()
        removeSoundListeners()
        registered.forEach { UnregisterEventHotKey($0) };registered.removeAll()
        if let handler { RemoveEventHandler(handler);self.handler = nil }
        statusItems.values.forEach { NSStatusBar.system.removeStatusItem($0) };statusItems.removeAll()
        if let configurationItem { NSStatusBar.system.removeStatusItem(configurationItem);self.configurationItem = nil }
    }
    /// Termination-only: finish owned hardware mute restoration before exit.
    func shutdown() { stop();hal.sync {} }
    var sources: [(id: String,name: String)] {
        [("output","System output"),("input","Microphone"),("sound","Sound effects")] + AppVolumeMixer.shared.apps.compactMap {
            guard let id = $0.persistenceID, !$0.isBypassed else { return nil };return ("app:"+id,$0.name)
        }
    }
    func reading(_ source: String) -> (volume: Double?,uid: String?) {
        if source == "output" { return (AppVolumeMixer.shared.systemOutputVolume ?? AppVolumeMixer.shared.currentOutputDeviceUID.flatMap(softwareVolume),AppVolumeMixer.shared.currentOutputDeviceUID) }
        if source == "input" { return (AudioInputDeviceManager.shared.inputVolume,AudioInputDeviceManager.shared.effectiveInputDeviceUID) }
        if source == "sound" { return (soundVolume,AppVolumeMixer.shared.currentSystemSoundOutputDeviceUID) }
        guard source.hasPrefix("app:"),let app = AppVolumeMixer.shared.apps.first(where: { $0.persistenceID == String(source.dropFirst(4)) }) else { return (nil,nil) }
        return (app.volume,app.effectiveOutputDeviceUID)
    }
    func setVolume(_ volume: Double, source: String, restoringOwnedLease: Bool = false) throws {
        guard restoringOwnedLease || AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        guard volume.isFinite, volume >= 0, volume <= (source.hasPrefix("app:") ? 2 : 1) else { throw OrbitAudioControlError.invalid }
        if source == "output" {
            if AppVolumeMixer.shared.systemOutputVolume == nil {
                guard let uid = AppVolumeMixer.shared.currentOutputDeviceUID else { throw OrbitAudioControlError.unavailable }
                try setSoftwareVolume(uid, volume);objectWillChange.send();return
            }
            AppVolumeMixer.shared.requestOutputAdjustment(volume: volume) { [weak self] ok in
                if !ok { self?.error = OrbitAudioControlError.refused.localizedDescription }
            }
        } else if source == "input" {
            guard AudioInputDeviceManager.shared.inputVolume != nil else { throw OrbitAudioControlError.unsupported }
            AudioInputDeviceManager.shared.setInputVolume(volume)
        } else if source == "sound" {
            guard soundVolume != nil,let uid = AppVolumeMixer.shared.currentSystemSoundOutputDeviceUID else { throw OrbitAudioControlError.unsupported }
            hal.async { [weak self] in
                do { try OrbitAudioControlHAL.setSoundLevel(uid: uid,volume: volume) }
                catch { let message = error.localizedDescription;DispatchQueue.main.async { self?.error = message } }
                DispatchQueue.main.async { self?.refreshSoundLevel() }
            }
        } else {
            guard source.hasPrefix("app:"),let app = AppVolumeMixer.shared.apps.first(where: { $0.persistenceID == String(source.dropFirst(4)) }),!app.isBypassed else { throw OrbitAudioControlError.unavailable }
            AppVolumeMixer.shared.setVolume(volume,for: app)
        }
    }
    func setMuted(_ muted: Bool,source: String) throws {
        guard let volume = reading(source).volume else { throw OrbitAudioControlError.unavailable }
        cancelMute(source,restoring: false)
        if muted { if volume > 0.0001 { lastNonzero[source] = volume };try setVolume(0,source: source) }
        else if volume <= 0.0001 || (source == "sound" && soundMuted == true) { try setVolume(volume > 0.0001 ? volume : (lastNonzero[source] ?? 1),source: source) }
    }
    func effectState(_ source: String) throws -> (key: String,value: OrbitAudioEffectSettings) {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let key: String
        if source == "output" { key = "*" }
        else if source.hasPrefix("app:"),sources.contains(where: { $0.id == source }) { key = String(source.dropFirst(4)) }
        else { throw OrbitAudioControlError.unsupported }
        guard let settings = effectSettings(key),settings.isValid else { throw OrbitAudioControlError.unsupported }
        return (key,settings)
    }
    func updateEffect(_ source: String,_ edit: (inout OrbitAudioEffectSettings) throws -> Void) throws {
        var state = try effectState(source);try edit(&state.value)
        guard state.value.isValid else { throw OrbitAudioControlError.invalid }
        try setEffectSettings(state.key,state.value)
    }
    func timedMute(_ source: String,seconds: TimeInterval) throws {
        guard seconds.isFinite, seconds >= 1, seconds <= 86400,let level = reading(source).volume,level > 0 else { throw OrbitAudioControlError.invalid }
        cancelMute(source,restoring: false)
        let lease = OrbitAudioMuteLease(source: source,deviceUID: reading(source).uid,originalVolume: level,deadline: Date().addingTimeInterval(seconds))
        try setVolume(0,source: source)
        muteLeases[source] = lease
        if let current = reading(source).volume,current <= 0.0001 { muteObserved.insert(source) }
        timers[source] = Timer.scheduledTimer(withTimeInterval: seconds,repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelMute(source,restoring: true) }
        }
    }
    func cancelMute(_ source: String,restoring: Bool) {
        timers.removeValue(forKey: source)?.invalidate()
        muteObserved.remove(source)
        guard let lease = muteLeases.removeValue(forKey: source) else { return }
        let now = reading(source)
        if restoring && lease.stillOwns(volume: now.volume,deviceUID: now.uid) {
            try? setVolume(lease.originalVolume,source: source,restoringOwnedLease: true)
            if (source == "output" || source == "input"),let uid = lease.deviceUID {
                hal.async { OrbitAudioControlHAL.restoreOwnedSilence(uid: uid,input: source == "input",volume: lease.originalVolume) }
            }
        }
    }
    private func cancelAllMutes(restoring: Bool) { for id in Array(muteLeases.keys) { cancelMute(id,restoring: restoring) } }
    private func observedChange() {
        for (id,lease) in muteLeases {
            let now = reading(id)
            // While output writes are being confirmed the old value may be
            // visible briefly. Never restore on a changed route or after the
            // source was manually unmuted once its mute was observed.
            if now.uid != lease.deviceUID { cancelMute(id,restoring: false) }
            else if let level = now.volume {
                if level <= 0.0001 { muteObserved.insert(id) }
                else if muteObserved.contains(id) { cancelMute(id,restoring: false) }
            }
        }
        for source in sources { if let value = reading(source.id).volume, value > 0.0001 { lastNonzero[source.id] = value } }
        refreshPins()
    }
    func saveConfiguration(name: String,replacing id: UUID? = nil) throws {
        let mixer = AppVolumeMixer.shared,input = AudioInputDeviceManager.shared
        var row = OrbitAudioConfiguration(name: name.trimmingCharacters(in: .whitespacesAndNewlines),outputUID: mixer.currentOutputDeviceUID,inputUID: input.effectiveInputDeviceUID,soundUID: mixer.currentSystemSoundOutputDeviceUID,outputVolume: reading("output").volume,inputVolume: input.inputVolume,soundVolume: mixer.currentSystemSoundOutputDeviceUID == mixer.currentOutputDeviceUID ? nil : soundVolume,outputMuted: mixer.systemOutputMuted,
            volumes: Defaults.appVolumePositions(preferences.dictionary(forKey: DefaultsKey.appVolumes) ?? [:],from: .position),
            routes: Defaults.sanitizedAppOutputDevices(preferences.dictionary(forKey: DefaultsKey.appOutputDevices) ?? [:]),
            arrangement: preferences.string(forKey: DefaultsKey.mixerAppArrangement) ?? "",effects: captureEffects())
        if let id { row.id = id }
        guard row.valid else { throw OrbitAudioControlError.invalid }
        if let index = configurations.firstIndex(where: { $0.id == row.id }) { configurations[index] = row }
        else { guard configurations.count < 32 else { throw OrbitAudioControlError.invalid };configurations.append(row) }
        persistConfigurations()
    }
    func removeConfiguration(_ id: UUID) { configurations.removeAll { $0.id == id };persistConfigurations() }
    func renameConfiguration(_ id: UUID,name: String) {
        guard let index = configurations.firstIndex(where: { $0.id == id }) else { return }
        var next = configurations[index];next.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard next.valid else { return };configurations[index] = next;persistConfigurations()
    }
    private func persistConfigurations() {
        if let data = try? JSONEncoder().encode(configurations) { preferences.set(data,forKey: "orbit.audio.configurations") }
        if let id = activeConfiguration,!configurations.contains(where: { $0.id == id }) { activeConfiguration = nil }
        refreshConfigurationMenu()
    }
    func setConfigurationMenuEnabled(_ enabled: Bool) {
        configurationMenuEnabled = enabled;preferences.set(enabled,forKey: "orbit.audio.configurationMenu")
        refreshConfigurationMenu()
    }
    private func refreshConfigurationMenu() {
        guard active,configurationMenuEnabled else {
            if let configurationItem { NSStatusBar.system.removeStatusItem(configurationItem);self.configurationItem = nil }
            return
        }
        if configurationItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(systemSymbolName: "slider.horizontal.3",accessibilityDescription: "Orbit audio configurations")
            item.button?.toolTip = "Orbit audio configurations"
            let menu = NSMenu();menu.delegate = self;item.menu = menu;configurationItem = item
        }
        if let menu = configurationItem?.menu { populateConfigurationMenu(menu) }
    }
    func menuWillOpen(_ menu: NSMenu) { populateConfigurationMenu(menu) }
    private func populateConfigurationMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        if configurations.isEmpty {
            let empty = menu.addItem(withTitle: "No saved configurations",action: nil,keyEquivalent: "");empty.isEnabled = false
        }
        for row in configurations {
            let item = menu.addItem(withTitle: row.name,action: #selector(chooseConfiguration(_:)),keyEquivalent: "")
            item.target = self;item.representedObject = row.id.uuidString
            item.state = activeConfiguration == row.id ? .on : .off
        }
        menu.addItem(.separator())
        let manage = menu.addItem(withTitle: "Manage audio configurations…",action: #selector(showWorkspace),keyEquivalent: "")
        manage.target = self
    }
    @objc private func chooseConfiguration(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String,let id = UUID(uuidString: value) else { return }
        do { try applyConfiguration(id) } catch { self.error = error.localizedDescription;OrbitAudioWorkspace.shared.show() }
    }
    @objc private func showWorkspace() { OrbitAudioWorkspace.shared.show() }
    func applyConfiguration(_ id: UUID) throws {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        guard let row = configurations.first(where: { $0.id == id }),row.valid else { throw OrbitAudioControlError.invalid }
        let outputUIDs = Set(AppVolumeMixer.shared.outputDevices.map(\.uid))
        let inputUIDs = Set(AudioInputDeviceManager.shared.inputDevices.map(\.uid))
        guard row.outputUID.map(outputUIDs.contains) != false,row.soundUID.map(outputUIDs.contains) != false,row.inputUID.map(inputUIDs.contains) != false,
              row.routes.values.allSatisfy({ outputUIDs.contains($0) || MixerRoutingSupport.isAirPlaySentinel($0) }) else { throw OrbitAudioControlError.unavailable }
        try restoreEffects(row.effects)
        let mixer = AppVolumeMixer.shared
        if let uid = row.outputUID, !mixer.setUniversalOutputDeviceUID(uid) { throw OrbitAudioControlError.refused }
        if let uid = row.soundUID, !mixer.setSystemSoundOutputDeviceUID(uid) { throw OrbitAudioControlError.refused }
        if let uid = row.inputUID { AudioInputDeviceManager.shared.setCurrentInputDeviceUID(uid) }
        preferences.set(row.volumes,forKey: DefaultsKey.appVolumes)
        preferences.set(row.routes,forKey: DefaultsKey.appOutputDevices)
        preferences.set(row.arrangement,forKey: DefaultsKey.mixerAppArrangement)
        for app in mixer.apps where !app.isBypassed {
            guard let key = app.persistenceID else { continue }
            mixer.setOutputDeviceUID(row.routes[key],for: app)
            if let refreshed = mixer.apps.first(where: { $0.id == app.id }) { mixer.setVolume(row.volumes[key] ?? 1,for: refreshed) }
        }
        configurationTask?.cancel()
        activeConfiguration = nil
        let task = Task<Void,Error> { @MainActor [weak self] in
            guard let self else { throw CancellationError() }
            var settled = false
            for _ in 0..<80 {
                try Task.checkCancellation()
                if (row.outputUID == nil || mixer.currentOutputDeviceUID == row.outputUID)
                    && (row.soundUID == nil || mixer.currentSystemSoundOutputDeviceUID == row.soundUID)
                    && (row.inputUID == nil || AudioInputDeviceManager.shared.effectiveInputDeviceUID == row.inputUID) {
                    settled = true;break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            guard settled else { throw OrbitAudioControlError.refused }
            if let volume = row.outputVolume { try self.setVolume(volume,source: "output") }
            if let muted = row.outputMuted,mixer.canToggleOutputMute { mixer.requestOutputAdjustment(muted: muted) }
            if let volume = row.inputVolume { try self.setVolume(volume,source: "input") }
            self.activeConfiguration = id
            if row.soundUID != row.outputUID,let volume = row.soundVolume { try self.setVolume(volume,source: "sound") }
        }
        configurationTask = task
        Task { @MainActor [weak self] in
            do { try await task.value;self?.error = nil }
            catch is CancellationError { }
            catch { self?.error = error.localizedDescription }
        }
        mixer.refreshApps()
    }
    func applyConfigurationAndWait(_ id: UUID) async throws {
        try applyConfiguration(id)
        if let task = configurationTask { try await task.value }
    }
    func availableRates(_ uid: String) async -> (Double?,[Double]) {
        await withCheckedContinuation { continuation in hal.async { let value = OrbitAudioControlHAL.rates(uid);continuation.resume(returning: (value.current,value.available)) } }
    }
    private func removeSoundListeners() {
        for (device,var property,block) in soundListeners { AudioObjectRemovePropertyListenerBlock(device,&property,hal,block) }
        soundListeners.removeAll();soundDevice = nil
    }
    private func watchSoundDevice() {
        removeSoundListeners();soundVolume = nil;soundMuted = nil
        guard active,let uid = AppVolumeMixer.shared.currentSystemSoundOutputDeviceUID else { return }
        hal.async { [weak self] in
            guard let id = OrbitAudioControlHAL.device(uid) else { return }
            DispatchQueue.main.async {
                guard let self,self.active,AppVolumeMixer.shared.currentSystemSoundOutputDeviceUID == uid else { return }
                self.soundDevice = id
                for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume,kAudioDevicePropertyVolumeScalar,kAudioDevicePropertyMute] {
                    for element in [UInt32(0),1,2] {
                        var property = AudioObjectPropertyAddress(mSelector: selector,mScope: kAudioDevicePropertyScopeOutput,mElement: element)
                        let block: AudioObjectPropertyListenerBlock = { [weak self] _,_ in DispatchQueue.main.async { self?.refreshSoundLevel() } }
                        if AudioObjectAddPropertyListenerBlock(id,&property,self.hal,block) == noErr { self.soundListeners.append((id,property,block)) }
                    }
                }
                self.refreshSoundLevel()
            }
        }
    }
    private func refreshSoundLevel() {
        guard active,let uid = AppVolumeMixer.shared.currentSystemSoundOutputDeviceUID else { return }
        hal.async { [weak self] in
            let reading = OrbitAudioControlHAL.outputLevel(uid)
            DispatchQueue.main.async {
                guard let self,self.active,AppVolumeMixer.shared.currentSystemSoundOutputDeviceUID == uid else { return }
                self.soundVolume = reading.volume;self.soundMuted = reading.muted;self.observedChange()
            }
        }
    }
    func setRate(_ uid: String,rate: Double) async {
        do { try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in hal.async { do { try OrbitAudioControlHAL.setRate(uid,rate);continuation.resume() } catch { continuation.resume(throwing: error) } } };error = nil }
        catch { self.error = error.localizedDescription }
    }
    func setPinned(_ source: String,_ pinned: Bool) {
        guard !pinned || sources.contains(where: { $0.id == source }) else { return }
        if pinned { if !pins.contains(source),pins.count < 12 { pins.append(source) } }
        else { pins.removeAll { $0 == source } }
        preferences.set(pins,forKey: "orbit.audio.pins");refreshPins();configureMeterTimer()
    }
    func setMetersEnabled(_ enabled: Bool) {
        metersEnabled = enabled;preferences.set(enabled,forKey: "orbit.audio.pinMeters");configureMeterTimer()
    }
    private func configureMeterTimer() {
        OrbitMicrophoneMeter.shared.setPinned(active && metersEnabled && pins.contains("input"))
        meterRequestsChanged(active && metersEnabled ? Set(pins.filter { $0 != "input" }) : [])
        meterTimer?.invalidate();meterTimer = nil
        if !metersEnabled { refreshPins() }
        guard active,metersEnabled,!pins.isEmpty else { return }
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1,repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePinMeters() }
        }
    }
    private func updatePinMeters() {
        for (source,item) in statusItems {
            guard let peak = meterLevel(source),peak.isFinite else { continue }
            let value = CGFloat(min(max(peak,0),1))
            item.button?.image = NSImage(size: NSSize(width: 16,height: 16),flipped: false) { rect in
                NSColor.labelColor.setFill()
                for index in 0..<3 {
                    let level = max(2,value*CGFloat(8+index*3))
                    NSBezierPath(roundedRect: NSRect(x: CGFloat(index*5),y: (16-level)/2,width: 3,height: level),xRadius: 1,yRadius: 1).fill()
                }
                return true
            }
        }
    }
    func importConfiguration(_ configuration: OrbitAudioConfiguration) throws {
        guard configurations.count < 32, configuration.valid else { throw OrbitAudioControlError.invalid }
        var row = configuration
        row.id = UUID()
        configurations.append(row)
        persistConfigurations()
    }
    func exportConfiguration(_ id: UUID) throws -> Data {
        guard let row = configurations.first(where: { $0.id == id }),row.valid else { throw OrbitAudioControlError.invalid }
        return try JSONEncoder().encode(row)
    }
    func addHotkey(_ shortcut: OrbitAudioHotkey) throws {
        guard shortcut.valid,hotkeys.count < 64,!hotkeys.contains(where: { $0.keyCode == shortcut.keyCode && $0.modifiers == shortcut.modifiers }) else { throw OrbitAudioControlError.invalid }
        hotkeys.append(shortcut);persistHotkeys();if active { registerShortcuts() }
    }
    func removeHotkey(_ id: UUID) { hotkeys.removeAll { $0.id == id };persistHotkeys();if active { registerShortcuts() } }
    private func persistHotkeys() { if let data = try? JSONEncoder().encode(hotkeys) { preferences.set(data,forKey: "orbit.audio.hotkeys") } }
    private func registerShortcuts() {
        registered.forEach { UnregisterEventHotKey($0) };registered.removeAll()
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetEventDispatcherTarget(),{ _,event,context -> OSStatus in
                guard let context,let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&id)
                guard id.signature == 0x4F524143 else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<OrbitAudioControlCenter>.fromOpaque(context).takeUnretainedValue()
                DispatchQueue.main.async { owner.runHotkey(Int(id.id)-1) };return noErr
            },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
        }
        for (index,key) in hotkeys.enumerated() {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(key.keyCode,key.modifiers,EventHotKeyID(signature: 0x4F524143,id: UInt32(index+1)),GetEventDispatcherTarget(),0,&ref)
            if status == noErr,let ref { registered.append(ref) } else { error = "A shortcut is already used by another app. Choose another key." }
        }
    }
    private func runHotkey(_ index: Int) {
        guard hotkeys.indices.contains(index) else { return };let key = hotkeys[index]
        do {
            if key.action == "configuration",let id = UUID(uuidString: key.source) { try applyConfiguration(id);return }
            guard let volume = reading(key.source).volume else { throw OrbitAudioControlError.unavailable }
            let maximum: Double = key.source.hasPrefix("app:") ? 2 : 1
            let next = key.action == "mute" ? (volume <= 0.001 ? (lastNonzero[key.source] ?? 1) : 0) : min(max(volume+(key.action == "up" ? 0.05 : -0.05),0),maximum)
            try setVolume(next,source: key.source)
        } catch { self.error = error.localizedDescription }
    }
    private func refreshPins() {
        guard active else { return }
        for (id,item) in statusItems where !pins.contains(id) { NSStatusBar.system.removeStatusItem(item);statusItems.removeValue(forKey: id) }
        for id in pins {
            let item = statusItems[id] ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            statusItems[id] = item
            let name = sources.first(where: { $0.id == id })?.name ?? "Unavailable"
            let value = reading(id).volume
            item.button?.title = String(name.prefix(7))
            item.button?.image = NSImage(systemSymbolName: value.map { $0 <= 0.001 ? "speaker.slash" : "speaker.wave.2" } ?? "speaker.badge.exclamationmark",accessibilityDescription: name)
            item.button?.toolTip = name + (value.map { " · \(Int($0*100))%" } ?? " · unavailable")
            let menu = NSMenu()
            for (title,action) in [("Volume up","up"),("Volume down","down"),("Mute / unmute","mute")] {
                let entry = menu.addItem(withTitle: title,action: #selector(menuAction(_:)),keyEquivalent: "")
                entry.target = self;entry.representedObject = ["source":id,"action":action];entry.isEnabled = value != nil
            }
            item.menu = menu
        }
    }
    @objc private func menuAction(_ item: NSMenuItem) {
        guard let command = item.representedObject as? [String:String],let source = command["source"],let action = command["action"],let current = reading(source).volume else { return }
        let maxValue: Double = source.hasPrefix("app:") ? 2 : 1
        let next = action == "mute" ? (current <= 0.001 ? (lastNonzero[source] ?? 1) : 0) : min(max(current+(action == "up" ? 0.05 : -0.05),0),maxValue)
        do { try setVolume(next,source: source) } catch { self.error = error.localizedDescription }
    }
}
