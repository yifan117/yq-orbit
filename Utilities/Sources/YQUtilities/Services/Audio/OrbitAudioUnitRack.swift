import AppKit
import AudioToolbox
import Combine
import CoreAudioKit

struct OrbitAudioUnitSetting: Codable, Identifiable, Equatable {
    var id = UUID()
    var descriptor: OrbitAudioUnitDescriptor
    var bypassed = false
    var preset: Data?
    var preparationID: UUID?
    var parameters: [String: Float] = [:]
    var isValid: Bool {
        descriptor.isValid && (preset?.count ?? 0) <= 2 * 1024 * 1024 && parameters.count <= 512
            && parameters.allSatisfy { UInt64($0.key) != nil && $0.value.isFinite }
    }
}

/// Immutable order and ownership for one render engine. Rebuild off realtime
/// after a structural change and retire only after the old callback stops.
final class OrbitAudioUnitChain {
    let instances: [OrbitAudioUnitInstance]
    let remoteInstances: [OrbitAudioUnitRemoteInstance]
    private let stages: [Stage]
    private enum Stage { case direct(OrbitAudioUnitInstance), remote(OrbitAudioUnitRemoteInstance) }
    init(settings: [OrbitAudioUnitSetting], sampleRate: Double, channels: Int, maximumFrames: Int = 4096) throws {
        guard settings.count <= 8,Set(settings.map(\.id)).count == settings.count,settings.allSatisfy(\.isValid) else { throw OrbitAudioUnitError.invalidPreset }
        var direct: [OrbitAudioUnitInstance] = [], remote: [OrbitAudioUnitRemoteInstance] = []
        stages = try settings.map { setting in
            if setting.descriptor.requiresLegacyWorker {
                let instance = try OrbitAudioUnitRemoteInstance(descriptor: setting.descriptor, sampleRate: sampleRate,
                    channels: channels, maximumFrames: maximumFrames, preset: setting.preset, parameters: setting.parameters)
                instance.bypassed = setting.bypassed
                remote.append(instance)
                DispatchQueue.main.async { OrbitAudioUnitRack.shared.register(instance, id: setting.id) }
                return Stage.remote(instance)
            }
            let instance = try OrbitAudioUnitInstance.loadSynchronously(setting.descriptor,
                sampleRate: sampleRate, channels: channels, maximumFrames: maximumFrames)
            if let preset = setting.preset {
                instance.unit.fullState = try OrbitAudioUnitPresets.decode(preset, for: setting.descriptor)
            }
            for (address, value) in setting.parameters {
                if let address = UInt64(address), let parameter = instance.unit.parameterTree?.parameter(withAddress: address) {
                    parameter.value = min(max(value, parameter.minValue), parameter.maxValue)
                }
            }
            instance.bypassed = setting.bypassed
            DispatchQueue.main.async { OrbitAudioUnitRack.shared.register(instance, id: setting.id) }
            direct.append(instance)
            return Stage.direct(instance)
        }
        instances = direct; remoteInstances = remote
    }
    func update(_ settings: [OrbitAudioUnitSetting]) {
        guard settings.count == stages.count else { return }
        for (stage,setting) in zip(stages,settings) {
            switch stage {
            case .direct(let instance):
                instance.bypassed = setting.bypassed
                for (address,value) in setting.parameters {
                    if let address = UInt64(address),let parameter = instance.unit.parameterTree?.parameter(withAddress: address) {
                        instance.unit.scheduleParameterBlock(AUEventSampleTimeImmediate,0,address,min(max(value,parameter.minValue),parameter.maxValue))
                    }
                }
            case .remote(let instance):
                instance.bypassed = setting.bypassed
                for (address,value) in setting.parameters { if let address = UInt64(address) { instance.setParameter(address,value: value) } }
            }
        }
    }
    @discardableResult func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                                    timestamp: AudioTimeStamp) -> Bool {
        var healthy = true
        for stage in stages {
            switch stage {
            case .direct(let instance):
                if !instance.bypassed && !instance.process(buffers, frames: frames, timestamp: timestamp) { healthy = false }
            case .remote(let instance):
                if !instance.bypassed && !instance.process(buffers, frames: frames, timestamp: timestamp) { healthy = false }
            }
        }
        return healthy
    }
}

enum OrbitAudioUnitPresets {
    static let maximumBytes = 2 * 1024 * 1024
    static func decode(_ data: Data, for descriptor: OrbitAudioUnitDescriptor) throws -> [String: Any] {
        guard data.count <= maximumBytes else { throw OrbitAudioUnitError.oversizedPreset }
        guard let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              (value["type"] as? NSNumber)?.uint32Value == descriptor.type,
              (value["subtype"] as? NSNumber)?.uint32Value == descriptor.subtype,
              (value["manufacturer"] as? NSNumber)?.uint32Value == descriptor.manufacturer else {
            throw OrbitAudioUnitError.invalidPreset
        }
        return value
    }
    static func encode(unit: AUAudioUnit, descriptor: OrbitAudioUnitDescriptor) throws -> Data {
        var state = unit.fullState ?? [:]
        state["type"] = descriptor.type; state["subtype"] = descriptor.subtype
        state["manufacturer"] = descriptor.manufacturer
        let data = try PropertyListSerialization.data(fromPropertyList: state, format: .xml, options: 0)
        guard data.count <= maximumBytes else { throw OrbitAudioUnitError.oversizedPreset }
        return data
    }
}

private final class OrbitWeakAudioUnit {
    weak var instance: OrbitAudioUnitInstance?
    init(_ instance: OrbitAudioUnitInstance) { self.instance = instance }
}

private final class OrbitWeakRemoteAudioUnit {
    weak var instance: OrbitAudioUnitRemoteInstance?
    init(_ instance: OrbitAudioUnitRemoteInstance) { self.instance = instance }
}

@MainActor final class OrbitAudioUnitRack: ObservableObject {
    static let shared = OrbitAudioUnitRack()
    static let changed = Notification.Name("com.yqsoftware.utilities.audioUnitsChanged")
    @Published private(set) var catalog = [OrbitAudioUnitDescriptor]()
    @Published private(set) var sources: [String: [OrbitAudioUnitSetting]] = [:]
    @Published private(set) var favourites = Set<String>()
    @Published private(set) var status = ""
    @Published private(set) var loading = false
    private var instances: [UUID: [OrbitWeakAudioUnit]] = [:]
    private var remoteInstances: [UUID: [OrbitWeakRemoteAudioUnit]] = [:]
    private var remotePreviews: [UUID: OrbitAudioUnitRemoteInstance] = [:]
    private var pendingSaves: DispatchWorkItem?
    private var previewInstances: [UUID: OrbitAudioUnitInstance] = [:]
    private var windows: [UUID: NSWindow] = [:]
    private var parameterObservers: [UUID: (AUParameterTree,AUParameterObserverToken)] = [:]
    private var closeObservers: [UUID: NSObjectProtocol] = [:]
    private var stateWrites: [UUID: DispatchWorkItem] = [:]
    var workerPresetChanged: ((UUID,Data) -> Void)?
    private let preferences: UserDefaults
    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        if let data = preferences.data(forKey: "orbitAudioUnitSources"), data.count <= 8 * 1024 * 1024,
           let saved = try? JSONDecoder().decode([String: [OrbitAudioUnitSetting]].self, from: data) {
            sources = saved.filter { !$0.key.isEmpty && $0.key.count <= 1024 && $0.value.count <= 8 && Set($0.value.map(\.id)).count == $0.value.count && $0.value.allSatisfy(\.isValid) }
        }
        favourites = Set((preferences.stringArray(forKey: "orbitAudioUnitFavourites") ?? []).prefix(256))
    }
    func discover() {
        guard catalog.isEmpty, !loading else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async {
            let result = OrbitAudioUnitCatalog.discover()
            DispatchQueue.main.async { self.catalog = result; self.loading = false }
        }
    }
    func settings(sourceID: String) -> [OrbitAudioUnitSetting] { sources[sourceID] ?? [] }
    func register(_ instance: OrbitAudioUnitInstance, id: UUID) {
        instances[id, default: []].removeAll { $0.instance == nil }
        instances[id, default: []].append(OrbitWeakAudioUnit(instance))
        // Reapply edits made while an engine was being built.
        if let setting = sources.values.joined().first(where: { $0.id == id }) {
            instance.bypassed = setting.bypassed
            for (address, value) in setting.parameters {
                if let address = UInt64(address), let parameter = instance.unit.parameterTree?.parameter(withAddress: address) {
                    instance.unit.scheduleParameterBlock(AUEventSampleTimeImmediate, 0, address,
                        min(max(value, parameter.minValue), parameter.maxValue))
                }
            }
        }
    }
    func register(_ instance: OrbitAudioUnitRemoteInstance, id: UUID) {
        remoteInstances[id, default: []].removeAll { $0.instance == nil }
        remoteInstances[id, default: []].append(OrbitWeakRemoteAudioUnit(instance))
        observeRemote(instance,id: id)
        if let setting = sources.values.joined().first(where: { $0.id == id }) { instance.bypassed = setting.bypassed }
    }
    func parameterInfos(_ id: UUID) -> [OrbitAudioUnitParameterInfo] {
        if let unit = controlUnit(id) {
            return (unit.parameterTree?.allParameters ?? []).prefix(512).map {
                .init(address: $0.address, name: $0.displayName, minimum: $0.minValue, maximum: $0.maxValue, value: $0.value)
            }
        }
        return remoteInstances[id]?.compactMap(\.instance).first?.parameters ?? remotePreviews[id]?.parameters ?? []
    }
    func canExport(_ id: UUID) -> Bool {
        controlUnit(id) != nil || remotePreviews[id]?.preset != nil || remoteInstances[id]?.compactMap(\.instance).first?.preset != nil
    }
    func controlUnit(_ id: UUID) -> AUAudioUnit? {
        instances[id]?.compactMap(\.instance).first(where: { !$0.failed })?.unit ?? previewInstances[id]?.unit
    }
    func add(_ descriptor: OrbitAudioUnitDescriptor, sourceID: String) {
        guard !loading, !sourceID.isEmpty, sourceID.count <= 1024, settings(sourceID: sourceID).count < 8,
              sources[sourceID] != nil || sources.count < 64 else { return }
        loading = true; status = ""
        Task {
            do {
                let setting = OrbitAudioUnitSetting(descriptor: descriptor)
                if descriptor.requiresLegacyWorker {
                    let instance = try await Task.detached {
                        try OrbitAudioUnitRemoteInstance(descriptor: descriptor, sampleRate: 48000, channels: 2,
                            maximumFrames: 4096, preset: nil, parameters: [:])
                    }.value
                    remotePreviews[setting.id] = instance
                    observeRemote(instance,id: setting.id)
                } else {
                    let instance = try await OrbitAudioUnitInstance.load(descriptor, sampleRate: 48000, channels: 2)
                    previewInstances[setting.id] = instance
                }
                var rows = settings(sourceID: sourceID); rows.append(setting)
                sources[sourceID] = rows
                changed(sourceID)
            } catch { status = error.localizedDescription }
            loading = false
        }
    }
    func remove(_ id: UUID, sourceID: String) {
        sources[sourceID]?.removeAll { $0.id == id }
        remotePreviews.removeValue(forKey: id);
        previewInstances.removeValue(forKey: id); windows.removeValue(forKey: id)?.close()
        changed(sourceID)
    }
    func move(_ id: UUID, offset: Int, sourceID: String) {
        var rows = settings(sourceID: sourceID)
        guard let index = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(index + offset) else { return }
        rows.swapAt(index, index + offset); sources[sourceID] = rows; changed(sourceID)
    }
    func bypass(_ id: UUID, sourceID: String, enabled: Bool) {
        guard let index = sources[sourceID]?.firstIndex(where: { $0.id == id }) else { return }
        sources[sourceID]?[index].bypassed = !enabled
        for instance in instances[id]?.compactMap(\.instance) ?? [] { instance.bypassed = !enabled }
        for instance in remoteInstances[id]?.compactMap(\.instance) ?? [] { instance.bypassed = !enabled }
        remotePreviews[id]?.bypassed = !enabled
        previewInstances[id]?.bypassed = !enabled
        changed(sourceID, rebuild: false)
    }
    func parameter(_ address: AUParameterAddress, value: Float, id: UUID, sourceID: String) {
        guard value.isFinite, let index = sources[sourceID]?.firstIndex(where: { $0.id == id }),
              let parameter = parameterInfos(id).first(where: { $0.address == address }) else { return }
        let bounded = min(max(value, parameter.minimum), parameter.maximum)
        sources[sourceID]?[index].parameters[String(address)] = bounded
        for instance in instances[id]?.compactMap(\.instance) ?? [] {
            instance.unit.scheduleParameterBlock(AUEventSampleTimeImmediate, 0, address, bounded)
        }
        for instance in remoteInstances[id]?.compactMap(\.instance) ?? [] { instance.setParameter(address, value: bounded) }
        remotePreviews[id]?.setParameter(address, value: bounded)
        previewInstances[id]?.unit.parameterTree?.parameter(withAddress: address)?.value = bounded
        changed(sourceID, rebuild: false, debounce: true)
    }
    func factoryPresets(_ id: UUID) -> [OrbitAudioUnitFactoryPresetInfo] {
        if let unit = controlUnit(id) { return (unit.factoryPresets ?? []).prefix(256).map { .init(number: $0.number,name: String($0.name.prefix(512))) } }
        return remoteInstances[id]?.compactMap(\.instance).first?.factoryPresets ?? remotePreviews[id]?.factoryPresets ?? []
    }
    func applyFactoryPreset(_ number: Int,setting: OrbitAudioUnitSetting,sourceID: String) {
        guard let index = sources[sourceID]?.firstIndex(where: { $0.id == setting.id }) else { return }
        if let unit = controlUnit(setting.id),let preset = unit.factoryPresets?.first(where: { $0.number == number }) {
            do {
                unit.currentPreset = preset
                sources[sourceID]?[index].preset = try OrbitAudioUnitPresets.encode(unit: unit,descriptor: setting.descriptor)
                sources[sourceID]?[index].parameters = [:];sources[sourceID]?[index].preparationID = UUID();changed(sourceID)
            } catch { status = error.localizedDescription }
        } else if let remote = remoteInstances[setting.id]?.compactMap(\.instance).first ?? remotePreviews[setting.id] {
            Task {
                do {
                    let data = try await Task.detached { try remote.applyFactoryPreset(number) }.value
                    _ = try OrbitAudioUnitPresets.decode(data,for: setting.descriptor)
                    guard let current = sources[sourceID]?.firstIndex(where: { $0.id == setting.id }) else { return }
                    sources[sourceID]?[current].preset = data;sources[sourceID]?[current].parameters = [:];sources[sourceID]?[current].preparationID = UUID();changed(sourceID)
                } catch { status = error.localizedDescription }
            }
        }
    }
    func favourite(_ descriptor: OrbitAudioUnitDescriptor) {
        if favourites.contains(descriptor.id) { favourites.remove(descriptor.id) } else { favourites.insert(descriptor.id) }
        preferences.set(Array(favourites).sorted(), forKey: "orbitAudioUnitFavourites")
    }
    func exportPreset(_ setting: OrbitAudioUnitSetting) {
        guard canExport(setting.id) else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = setting.descriptor.name + ".aupreset"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let unit = controlUnit(setting.id) {
            do { try OrbitAudioUnitPresets.encode(unit: unit, descriptor: setting.descriptor).write(to: url, options: .atomic) }
            catch { status = error.localizedDescription }
        } else if let remote = remoteInstances[setting.id]?.compactMap(\.instance).first ?? remotePreviews[setting.id] {
            Task {
                do {
                    let data = try await Task.detached { try remote.exportPreset() }.value
                    _ = try OrbitAudioUnitPresets.decode(data, for: setting.descriptor)
                    try data.write(to: url, options: .atomic)
                } catch { status = error.localizedDescription }
            }
        }
    }
    func importPreset(_ setting: OrbitAudioUnitSetting, sourceID: String) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard size.isRegularFile == true, let bytes = size.fileSize, bytes <= OrbitAudioUnitPresets.maximumBytes else {
                throw OrbitAudioUnitError.oversizedPreset
            }
            let data = try Data(contentsOf: url)
            _ = try OrbitAudioUnitPresets.decode(data, for: setting.descriptor)
            guard let index = sources[sourceID]?.firstIndex(where: { $0.id == setting.id }) else { return }
            sources[sourceID]?[index].preset = data
            sources[sourceID]?[index].preparationID = UUID()
            sources[sourceID]?[index].parameters = [:]
            remotePreviews.removeValue(forKey: setting.id)
            previewInstances.removeValue(forKey: setting.id)
            changed(sourceID)
        } catch { status = error.localizedDescription }
    }
    func showCustomUI(_ id: UUID) {
        if !CommandLine.arguments.contains("--orbit-global-audio-worker"),
           settings(sourceID: "*").contains(where: { $0.id == id }),OrbitSystemAudioController.shared.running {
            OrbitSystemAudioController.shared.showUnit(id);return
        }
        if let remote = remoteInstances[id]?.compactMap(\.instance).first ?? remotePreviews[id] {
            remote.showCustomUI()
            return
        }
        guard let unit = controlUnit(id) else { status = "Play this source to prepare the effect’s controls."; return }
        let title = unit.audioUnitName ?? "Audio Unit"
        unit.requestViewController { [weak self] controller in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let controller else { self.status = "This effect provides generic parameter controls only."; return }
                let window = NSWindow(contentViewController: controller)
                window.title = title
                window.styleMask = [.titled, .closable, .resizable]
                window.isReleasedWhenClosed = false
                self.windows[id]?.close(); self.windows[id] = window
                if let currentUnit = self.controlUnit(id) { self.observeWindow(window,unit: currentUnit,id: id) }
                window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
    func replace(_ saved: [String: [OrbitAudioUnitSetting]]) {
        guard saved.count <= 64, saved.allSatisfy({ !$0.key.isEmpty && $0.key.count <= 1024 && $0.value.count <= 8 && Set($0.value.map(\.id)).count == $0.value.count && $0.value.allSatisfy(\.isValid) }) else { return }
        sources = saved.mapValues { $0.map { row in var row = row;row.preparationID = UUID();return row } }; changed("*")
    }
    private func observeRemote(_ instance: OrbitAudioUnitRemoteInstance,id: UUID) {
        instance.setPresetObserver { [weak self] data in
            DispatchQueue.main.async { self?.receiveCapturedState(id,data: data) }
        }
    }
    private func observeWindow(_ window: NSWindow,unit: AUAudioUnit,id: UUID) {
        if let (tree,token) = parameterObservers.removeValue(forKey: id) { tree.removeParameterObserver(token) }
        if let old = closeObservers.removeValue(forKey: id) { NotificationCenter.default.removeObserver(old) }
        let capture: () -> Void = { [weak self,weak unit] in
            guard let self,let unit,
                  let descriptor = self.sources.values.joined().first(where: { $0.id == id })?.descriptor
                    ?? self.instances[id]?.compactMap(\.instance).first?.descriptor,
                  let data = try? OrbitAudioUnitPresets.encode(unit: unit,descriptor: descriptor) else { return }
            self.receiveCapturedState(id,data: data)
        }
        if let tree = unit.parameterTree {
            let token = tree.token(byAddingParameterObserver: { [weak self] _,_ in
                DispatchQueue.main.async {
                    guard let self else { return };self.stateWrites[id]?.cancel()
                    let work = DispatchWorkItem(block: capture);self.stateWrites[id] = work
                    DispatchQueue.main.asyncAfter(deadline: .now()+0.25,execute: work)
                }
            })
            parameterObservers[id] = (tree,token)
        }
        closeObservers[id] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,object: window,queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                capture();self?.stateWrites.removeValue(forKey: id)?.cancel()
                if let (tree,token) = self?.parameterObservers.removeValue(forKey: id) { tree.removeParameterObserver(token) }
                if let observer = self?.closeObservers.removeValue(forKey: id) { NotificationCenter.default.removeObserver(observer) }
            }
        }
    }
    func receiveCapturedState(_ id: UUID,data: Data) {
        guard data.count <= OrbitAudioUnitPresets.maximumBytes else { return }
        if CommandLine.arguments.contains("--orbit-global-audio-worker") { workerPresetChanged?(id,data);return }
        guard let source = sources.first(where: { $0.value.contains(where: { $0.id == id }) })?.key,
              let index = sources[source]?.firstIndex(where: { $0.id == id }),
              let setting = sources[source]?[index],setting.preset != data,
              let state = try? OrbitAudioUnitPresets.decode(data,for: setting.descriptor) else { return }
        sources[source]?[index].preset = data;sources[source]?[index].parameters = [:]
        previewInstances[id]?.unit.fullState = state
        changed(source,rebuild: false)
    }
    private func changed(_ sourceID: String, rebuild: Bool = true, debounce: Bool = false) {
        if debounce {
            pendingSaves?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.changed(sourceID, rebuild: rebuild) }
            pendingSaves = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            return
        }
        guard let data = try? JSONEncoder().encode(sources), data.count <= 8 * 1024 * 1024 else {
            status = "The saved effect configurations exceed the 8 MiB limit."; return
        }
        preferences.set(data, forKey: "orbitAudioUnitSources")
        NotificationCenter.default.post(name: Self.changed, object: sourceID)
    }
}
