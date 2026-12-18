import Combine
import Foundation

@MainActor enum OrbitAudioIntegration {
    private static var active = false
    private static var subscriptions = Set<AnyCancellable>()
    static func sync() {
        guard AppFeature.mixer.isAvailable else {
            active = false;OrbitSoftwareVolumeKeys.shared.configure(uid: nil,receive: nil)
            OrbitAudioControlCenter.shared.stop()
            OrbitMicrophoneMeter.shared.configure(enabled: false,uid: nil)
            OrbitSystemAudioController.shared.stop()
            OrbitAudioGroupManager.shared.stop()
            return
        }
        active = true
        if subscriptions.isEmpty {
            let center = OrbitAudioControlCenter.shared,store = OrbitAudioEffectsStore.shared,system = OrbitSystemAudioController.shared
            center.captureEffects = { store.encodeAll() }
            center.restoreEffects = { try store.restoreAll($0) }
            center.effectSettings = { store.settings(for: $0) }
            center.setEffectSettings = { source,settings in
                guard settings.isValid else { throw OrbitAudioControlError.invalid };store.set(settings,for: source)
            }
            center.softwareVolume = { system.softwareVolume(uid: $0) }
            center.setSoftwareVolume = { try system.setSoftwareVolume(uid: $0,volume: $1);center.refreshSoftwareControls() }
            center.meterRequestsChanged = { pins in
                store.setRequestedMeters(Set(pins.compactMap { source in
                    if source == "output" { return "*" }
                    return source.hasPrefix("app:") ? String(source.dropFirst(4)) : nil
                }))
            }
            center.meterLevel = { source in
                if source == "input" { return OrbitMicrophoneMeter.shared.mode == .off ? nil : OrbitMicrophoneMeter.shared.meter.peak.value }
                if source == "output" { return store.meteringRequested(for: "*") ? system.peak : nil }
                guard source.hasPrefix("app:") else { return nil }
                let key = String(source.dropFirst(4))
                return store.meteringRequested(for: key) ? store.meter(for: key).peak.value : nil
            }
            Publishers.Merge3(NotificationCenter.default.publisher(for: OrbitAudioEffectsStore.changed),
                NotificationCenter.default.publisher(for: OrbitAudioUnitRack.changed),
                NotificationCenter.default.publisher(for: .orbitAudioGroupsChanged))
                .receive(on: DispatchQueue.main).sink { _ in
                    MainActor.assumeIsolated {
                        guard active,AppFeature.mixer.isAvailable else { return }
                        AppVolumeMixer.shared.reconcileAudioEffects();configureSystem()
                    }
                }.store(in: &subscriptions)
            AppVolumeMixer.shared.$soundSourceRunning.removeDuplicates().receive(on: DispatchQueue.main).sink { _ in
                MainActor.assumeIsolated {
                    guard active else { return }
                    configureSystem()
                    center.refreshSoftwareControls()
                }
            }.store(in: &subscriptions)
            AppVolumeMixer.shared.$systemOutputVolume.receive(on: DispatchQueue.main).sink { _ in
                MainActor.assumeIsolated { if active { configureKeys() } }
            }.store(in: &subscriptions)
            AppVolumeMixer.shared.$currentOutputDeviceUID.removeDuplicates().receive(on: DispatchQueue.main).sink { _ in
                MainActor.assumeIsolated { if AppFeature.mixer.isAvailable { configureSystem();AppVolumeMixer.shared.reconcileAudioEffects() } }
            }.store(in: &subscriptions)
            AudioInputDeviceManager.shared.$effectiveInputDeviceUID.removeDuplicates().receive(on: DispatchQueue.main).sink { uid in
                MainActor.assumeIsolated { OrbitMicrophoneMeter.shared.configure(enabled: active,uid: uid) }
            }.store(in: &subscriptions)
        }
        OrbitAudioGroupManager.shared.syncWithPreferences()
        OrbitAudioControlCenter.shared.start()
        OrbitMicrophoneMeter.shared.configure(enabled: true,uid: AudioInputDeviceManager.shared.effectiveInputDeviceUID)
        configureSystem()
    }
    private static func configureKeys() {
        let mixer = AppVolumeMixer.shared,system = OrbitSystemAudioController.shared
        let uid = active && UserDefaults.standard.bool(forKey: OrbitSoftwareVolumeKeys.preferenceKey)
            && mixer.systemOutputVolume == nil && !mixer.outputIsMonitorSpeakers ? mixer.currentOutputDeviceUID : nil
        let fixedUID = uid.flatMap { system.softwareVolume(uid: $0) == nil ? nil : $0 }
        OrbitSoftwareVolumeKeys.shared.configure(uid: fixedUID) { uid,action,step in
            DispatchQueue.main.async {
                guard active,AppFeature.mixer.isAvailable,AppVolumeMixer.shared.currentOutputDeviceUID == uid else { return }
                do { try system.applySoftwareKey(uid: uid,action: action,step: step);OrbitAudioControlCenter.shared.refreshSoftwareControls() }
                catch { }
            }
        }
    }
    private static func configureSystem() {
        configureKeys()
        guard !AppVolumeMixer.shared.soundSourceRunning else {
            OrbitSystemAudioController.shared.stop()
            return
        }
        let store = OrbitAudioEffectsStore.shared
        var settings = store.settings(for: "*");settings.metering = store.meteringRequested(for: "*")
        OrbitSystemAudioController.shared.configure(settings: settings,
            audioUnits: settings.bypass ? [] : OrbitAudioUnitRack.shared.settings(sourceID: "*"),
            groupRoute: AppVolumeMixer.shared.currentOutputDeviceUID.flatMap(OrbitAudioGroupRoutes.route))
    }
    static func shutdown() {
        active = false;OrbitSoftwareVolumeKeys.shared.configure(uid: nil,receive: nil)
        OrbitAudioControlCenter.shared.shutdown()
        OrbitMicrophoneMeter.shared.shutdown()
        OrbitSystemAudioController.shared.stop()
        OrbitAudioGroupManager.shared.shutdown()
        subscriptions.removeAll()
    }
}
