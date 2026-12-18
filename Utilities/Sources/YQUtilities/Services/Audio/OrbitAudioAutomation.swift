import AppIntents
import Foundation

// Shortcuts can launch Utilities before the first Core Audio snapshot arrives.
@MainActor private func waitForAudio(_ condition: () -> Bool) async throws -> Bool {
    for _ in 0..<40 {
        try Task.checkCancellation()
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        if condition() { return true }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    try Task.checkCancellation()
    guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
    return condition()
}

@MainActor private func loadAudioDevices(input: Bool) async throws {
    _ = try await waitForAudio {
        input ? !AudioInputDeviceManager.shared.inputDevices.isEmpty : !AppVolumeMixer.shared.outputDevices.isEmpty
    }
}

private func audioName(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines)
}

@available(macOS 14.0, *)
enum OrbitAudioVolumeOperation: String, AppEnum {
    case set, increase, decrease
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Volume operation"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.set:"Set",.increase:"Increase",.decrease:"Decrease"]
}
@available(macOS 14.0, *)
enum OrbitAudioDeviceRole: String, AppEnum {
    case output,input,sounds
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Audio device role"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.output:"Output",.input:"Microphone",.sounds:"Sound effects"]
}

@available(macOS 14.0, *)
struct OrbitSetAudioVolumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Audio Volume"
    static var description = IntentDescription("Adjust the system output, microphone, or an application. Source IDs come from Get Orbit Audio Sources.")
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Percent",default: 100) var percent: Double
    @Parameter(title: "Operation",default: .set) var operation: OrbitAudioVolumeOperation
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared;center.start()
        guard percent.isFinite, (0...200).contains(percent) else { throw OrbitAudioControlError.invalid }
        guard center.sources.contains(where: { $0.id == source }),
              let current = center.reading(source).volume, current.isFinite else { throw OrbitAudioControlError.unavailable }
        let value = operation == .set ? percent/100 : current+(operation == .increase ? percent/100 : -percent/100)
        try center.setVolume(min(max(value,0),source.hasPrefix("app:") ? 2 : 1),source: source)
        return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitSetAudioMuteIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Audio Mute"
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Muted",default: true) var muted: Bool
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared;center.start();try center.setMuted(muted,source: source);return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitMuteAudioTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Mute Orbit Audio for a Duration"
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Seconds",default: 300) var seconds: Double
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared;center.start();try center.timedMute(source,seconds: seconds);return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitGetAudioSourcesIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Orbit Audio Sources"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        return .result(value: OrbitAudioControlCenter.shared.sources.map { $0.id })
    }
}
@available(macOS 14.0, *)
struct OrbitGetAudioDevicesIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Orbit Audio Devices"
    @Parameter(title: "Role",default: .output) var role: OrbitAudioDeviceRole
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        try await loadAudioDevices(input: role == .input)
        let values = role == .input ? AudioInputDeviceManager.shared.inputDevices.map(\.uid)
            : AppVolumeMixer.shared.outputDevices.filter {
                role == .sounds ? $0.canBeDefaultSystemOutput : $0.canBeDefaultOutput
            }.map(\.uid)
        return .result(value: values)
    }
}
@available(macOS 14.0, *)
struct OrbitSetAudioDeviceIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Audio Device"
    static var openAppWhenRun = true
    @Parameter(title: "Role",default: .output) var role: OrbitAudioDeviceRole
    @Parameter(title: "Device UID") var uid: String
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        try await loadAudioDevices(input: role == .input)
        if role == .input {
            let input = AudioInputDeviceManager.shared
            guard input.inputDevices.contains(where: { $0.uid == uid }) else { throw OrbitAudioControlError.unavailable }
            if input.currentInputDeviceUID != uid {
                input.setCurrentInputDeviceUID(uid)
                guard try await waitForAudio({ input.currentInputDeviceUID == uid }) else {
                    throw OrbitAudioControlError.refused
                }
            }
        } else {
            let mixer = AppVolumeMixer.shared
            guard mixer.outputDevices.contains(where: { $0.uid == uid }) else { throw OrbitAudioControlError.unavailable }
            let ok = role == .sounds ? mixer.setSystemSoundOutputDeviceUID(uid) : mixer.setUniversalOutputDeviceUID(uid)
            guard ok else { throw OrbitAudioControlError.refused }
        }
        return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitSetApplicationAudioDeviceIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Application Audio Device"
    static var openAppWhenRun = true
    @Parameter(title: "Source") var source: String
    @Parameter(title: "Device UID",default: "default") var uid: String
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let mixer = AppVolumeMixer.shared
        guard source.hasPrefix("app:"),let row = mixer.apps.first(where: { $0.persistenceID == String(source.dropFirst(4)) }),!row.isBypassed,
              uid == "default" || mixer.outputDevices.contains(where: { $0.uid == uid }) else { throw OrbitAudioControlError.unavailable }
        mixer.setOutputDeviceUID(uid == "default" ? nil : uid,for: row);return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitSetAudioSampleRateIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Audio Sample Rate"
    static var openAppWhenRun = true
    @Parameter(title: "Device UID") var uid: String
    @Parameter(title: "Sample rate",default: 48000) var rate: Double
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void,Error>) in
            DispatchQueue.global(qos: .userInitiated).async { do { try OrbitAudioControlHAL.setRate(uid,rate);continuation.resume() } catch { continuation.resume(throwing: error) } }
        }
        return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitApplyAudioConfigurationIntent: AppIntent {
    static var title: LocalizedStringResource = "Apply Orbit Audio Configuration"
    static var openAppWhenRun = true
    @Parameter(title: "Configuration name") var name: String
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared
        let matches = center.configurations.filter { $0.name.caseInsensitiveCompare(audioName(name)) == .orderedSame }
        guard matches.count == 1,let config = matches.first else { throw OrbitAudioControlError.unavailable }
        try await center.applyConfigurationAndWait(config.id);return .result()
    }
}


@available(macOS 14.0, *)
enum OrbitAudioEffectSwitch: String, AppEnum {
    case bypass, equalizer, metering, headphones, pan
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Audio effect switch"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.bypass:"Bypass all effects",.equalizer:"Equalizer",.metering:"Level meter",.headphones:"Headphone correction",.pan:"Pan instead of balance"]
}
@available(macOS 14.0, *)
enum OrbitAudioEffectLevel: String, AppEnum {
    case preamp, boost, overdrive, balance
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Audio effect parameter"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [.preamp:"Preamp (dB)",.boost:"Smart boost (0–1)",.overdrive:"Volume overdrive (1–4)",.balance:"Balance / pan (−1–1)"]
}
@available(macOS 14.0, *)
struct OrbitSetAudioEffectSwitchIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Audio Effect Switch"
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Effect",default: .equalizer) var effect: OrbitAudioEffectSwitch
    @Parameter(title: "Enabled",default: true) var enabled: Bool
    @MainActor func perform() async throws -> some IntentResult {
        try OrbitAudioControlCenter.shared.updateEffect(source) { settings in
            switch effect { case .bypass: settings.bypass = enabled;case .equalizer: settings.eqEnabled = enabled;case .metering: settings.metering = enabled;case .headphones: settings.headphoneEnabled = enabled;case .pan: settings.pan = enabled }
        };return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitSetAudioEffectLevelIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Audio Effect Level"
    static var description = IntentDescription("Set preamp in dB (−36 to 18), smart boost (0 to 1), overdrive (1 to 4), or balance/pan (−1 to 1).")
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Effect",default: .preamp) var effect: OrbitAudioEffectLevel
    @Parameter(title: "Value",default: 0) var value: Double
    @MainActor func perform() async throws -> some IntentResult {
        guard value.isFinite else { throw OrbitAudioControlError.invalid }
        try OrbitAudioControlCenter.shared.updateEffect(source) { settings in
            switch effect { case .preamp: settings.preamp = value;case .boost: settings.smartBoost = value;case .overdrive: settings.overdrive = value;case .balance: settings.balance = value }
        };return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitSetAudioEQBandIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Equalizer Band"
    static var description = IntentDescription("Band 1 is 31.25 Hz, then 62.5, 125, 250, 500, 1000, 2000, 4000, 8000 and 16000 Hz. Gain is −24 to +24 dB.")
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Band",default: 1) var band: Int
    @Parameter(title: "Gain (dB)",default: 0) var gain: Double
    @MainActor func perform() async throws -> some IntentResult {
        guard (1...10).contains(band),gain.isFinite,(-24...24).contains(gain) else { throw OrbitAudioControlError.invalid }
        try OrbitAudioControlCenter.shared.updateEffect(source) { $0.bands[band-1] = gain;$0.eqEnabled = true };return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitResetAudioEQIntent: AppIntent {
    static var title: LocalizedStringResource = "Reset Orbit Equalizer"
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @MainActor func perform() async throws -> some IntentResult {
        try OrbitAudioControlCenter.shared.updateEffect(source) { $0.bands = Array(repeating:0,count:10);$0.preamp = 0 };return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitGetAudioVolumeIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Orbit Audio Volume"
    @Parameter(title: "Source",default: "output") var source: String
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared
        guard center.sources.contains(where: { $0.id == source }),
              let value = center.reading(source).volume, value.isFinite else { throw OrbitAudioControlError.unavailable }
        return .result(value: value * 100)
    }
}
@available(macOS 14.0, *)
struct OrbitGetAudioMeterIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Orbit Audio Level Meter"
    static var description = IntentDescription("Returns the measured peak, from 0 to 1. Enable metering for this source first. No synthetic level is returned when capture is unavailable.")
    @Parameter(title: "Source",default: "output") var source: String
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared
        guard center.sources.contains(where: { $0.id == source }),
              let value = center.meterLevel(source), value.isFinite else { throw OrbitAudioControlError.unavailable }
        return .result(value: Double(min(max(value, 0), 1)))
    }
}
@available(macOS 14.0, *)
struct OrbitGetCurrentAudioDeviceIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Current Orbit Audio Device"
    @Parameter(title: "Role",default: .output) var role: OrbitAudioDeviceRole
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        try await loadAudioDevices(input: role == .input)
        let uid = role == .input ? AudioInputDeviceManager.shared.currentInputDeviceUID : (role == .output ? AppVolumeMixer.shared.currentOutputDeviceUID : AppVolumeMixer.shared.currentSystemSoundOutputDeviceUID)
        guard let uid else { throw OrbitAudioControlError.unavailable };return .result(value: uid)
    }
}
@available(macOS 14.0, *)
struct OrbitGetAudioConfigurationsIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Orbit Audio Configurations"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled };return .result(value: OrbitAudioControlCenter.shared.configurations.map(\.name))
    }
}
@available(macOS 14.0, *)
struct OrbitSaveAudioConfigurationIntent: AppIntent {
    static var title: LocalizedStringResource = "Save Orbit Audio Configuration"
    static var openAppWhenRun = true
    @Parameter(title: "Name") var name: String
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared
        let clean = audioName(name)
        guard !clean.isEmpty, clean.count <= 80,
              !center.configurations.contains(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame })
        else { throw OrbitAudioControlError.invalid }
        try center.saveConfiguration(name: clean)
        return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitSetAudioPinIntent: AppIntent {
    static var title: LocalizedStringResource = "Pin Orbit Audio Source to Menu Bar"
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Pinned",default: true) var pinned: Bool
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let center = OrbitAudioControlCenter.shared;center.start()
        guard pinned ? (center.sources.contains { $0.id == source } && (center.pins.contains(source) || center.pins.count < 12))
                     : (center.pins.contains(source) || center.sources.contains { $0.id == source })
        else { throw OrbitAudioControlError.invalid }
        center.setPinned(source,pinned);return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitCancelAudioMuteTimerIntent: AppIntent {
    static var title: LocalizedStringResource = "Cancel Orbit Audio Mute Timer"
    static var openAppWhenRun = true
    @Parameter(title: "Source",default: "output") var source: String
    @Parameter(title: "Restore original volume",default: true) var restoring: Bool
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        OrbitAudioControlCenter.shared.cancelMute(source,restoring:restoring);return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitGetAudioGroupsIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Orbit Output Groups"
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled };return .result(value: OrbitAudioGroupManager.shared.groups.map(\.name))
    }
}
@available(macOS 14.0, *)
struct OrbitCreateAudioGroupIntent: AppIntent {
    static var title: LocalizedStringResource = "Create Orbit Output Group"
    static var openAppWhenRun = true
    @Parameter(title: "Name") var name: String
    @Parameter(title: "Device UIDs") var uids: [String]
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let group = OrbitAudioGroup(name:name.trimmingCharacters(in:.whitespacesAndNewlines),members:uids.map { OrbitAudioGroupMember(uid:$0) })
        let devices = Set(AppVolumeMixer.shared.outputDevices.map(\.uid))
        guard group.isValid,uids.count >= 2,uids.allSatisfy(devices.contains),!OrbitAudioGroupManager.shared.groups.contains(where: { $0.name.caseInsensitiveCompare(group.name) == .orderedSame }) else { throw OrbitAudioControlError.invalid }
        let manager = OrbitAudioGroupManager.shared
        guard let id = manager.add(name:group.name),var saved = manager.groups.first(where: { $0.id == id }) else { throw OrbitAudioControlError.invalid }
        saved.members = group.members;manager.update(saved);return .result(value:saved.uid)
    }
}
@available(macOS 14.0, *)
struct OrbitSetAudioGroupMemberIntent: AppIntent {
    static var title: LocalizedStringResource = "Set Orbit Output Group Member"
    static var openAppWhenRun = true
    @Parameter(title: "Group name") var name: String
    @Parameter(title: "Device UID") var uid: String
    @Parameter(title: "Volume percent",default: 100) var percent: Double
    @Parameter(title: "Muted",default: false) var muted: Bool
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let manager = OrbitAudioGroupManager.shared,matches = manager.groups.filter { $0.name.caseInsensitiveCompare(audioName(name)) == .orderedSame }
        guard percent.isFinite,(0...100).contains(percent),matches.count == 1,var group = matches.first,let index = group.members.firstIndex(where: { $0.uid == uid }) else { throw OrbitAudioControlError.invalid }
        group.members[index].level = percent/100;group.members[index].muted = muted;manager.update(group);return .result()
    }
}
@available(macOS 14.0, *)
struct OrbitSelectAudioGroupIntent: AppIntent {
    static var title: LocalizedStringResource = "Select Orbit Output Group"
    static var openAppWhenRun = true
    @Parameter(title: "Group name") var name: String
    @MainActor func perform() async throws -> some IntentResult {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        let manager = OrbitAudioGroupManager.shared,matches = manager.groups.filter { $0.name.caseInsensitiveCompare(audioName(name)) == .orderedSame }
        guard matches.count == 1,let group = matches.first,group.members.count >= 2 else { throw OrbitAudioControlError.unavailable }
        try Task.checkCancellation()
        let wasRunning = manager.running
        var selected = false
        if !wasRunning { manager.setEnabled(true) }
        defer {
            if !wasRunning && !selected { manager.setEnabled(false) }
        }
        for _ in 0..<80 {
            try Task.checkCancellation()
            guard AppFeature.mixer.isAvailable, manager.running,
                  manager.groups.contains(where: { $0.id == group.id }) else { throw OrbitAudioControlError.unavailable }
            if AppVolumeMixer.shared.outputDevices.contains(where: { $0.uid == group.uid }) {
                guard AppVolumeMixer.shared.setUniversalOutputDeviceUID(group.uid) else { throw OrbitAudioControlError.refused }
                selected = true
                return .result()
            }
            if manager.errors[group.id] != nil { throw OrbitAudioControlError.refused }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        throw OrbitAudioControlError.unavailable
    }
}
