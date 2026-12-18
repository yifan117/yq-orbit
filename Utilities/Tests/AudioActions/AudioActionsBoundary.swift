// Only linked into the standalone action tests. Never touch real device settings.
import Foundation

enum OrbitAudioControlError: Error { case disabled, unavailable, invalid, refused, unsupported }
@MainActor enum AppFeature {
    case mixer
    static var enabled = true
    var isAvailable: Bool { Self.enabled }
}
struct Device {
    let uid: String
    var canBeDefaultOutput = true
    var canBeDefaultSystemOutput = true
}
struct AudioApp {
    let persistenceID: String?
    var isBypassed = false
}
@MainActor final class AppVolumeMixer {
    static let shared = AppVolumeMixer()
    var apps = [AudioApp(persistenceID: "player"), AudioApp(persistenceID: "ignored", isBypassed: true)]
    var outputDevices = [Device(uid: "speakers"), Device(uid: "phones", canBeDefaultSystemOutput: false)]
    var currentOutputDeviceUID: String? = "speakers"
    var currentSystemSoundOutputDeviceUID: String? = "speakers"
    var route: String?
    var refused = false
    func setSystemSoundOutputDeviceUID(_ uid: String) -> Bool {
        guard !refused, outputDevices.contains(where: { $0.uid == uid && $0.canBeDefaultSystemOutput }) else { return false }
        currentSystemSoundOutputDeviceUID = uid
        return true
    }
    func setUniversalOutputDeviceUID(_ uid: String) -> Bool {
        guard !refused, outputDevices.contains(where: { $0.uid == uid && $0.canBeDefaultOutput }) else { return false }
        currentOutputDeviceUID = uid
        return true
    }
    func setOutputDeviceUID(_ uid: String?, for app: AudioApp) { route = uid }
}
@MainActor final class AudioInputDeviceManager {
    static let shared = AudioInputDeviceManager()
    var inputDevices = [Device(uid: "mic"), Device(uid: "line")]
    var currentInputDeviceUID: String? = "mic"
    var refused = false
    func setCurrentInputDeviceUID(_ uid: String) {
        guard !refused else { return }
        Task { @MainActor in
            try await Task.sleep(nanoseconds: 75_000_000)
            self.currentInputDeviceUID = uid
        }
    }
}
enum OrbitAudioControlHAL {
    static func setRate(_ uid: String, _ rate: Double) throws {
        guard uid == "speakers", rate == 48000 else { throw OrbitAudioControlError.unavailable }
    }
}
@MainActor final class OrbitAudioControlCenter {
    static let shared = OrbitAudioControlCenter()
    var volumes = ["output": 0.5, "input": 0.1, "app:player": 0.6, "app:ignored": 1]
    var sources: [(id: String, name: String)] {
        volumes.keys.filter { $0 != "app:ignored" }.sorted().map { ($0, $0) }
    }
    var timed = [String: Double]()
    var level: Float?
    var settings = OrbitAudioEffectSettings()
    var configurations: [(id: UUID, name: String)] = []
    var applied: UUID?
    var pins = [String]()
    func start() {}
    func reading(_ id: String) -> (volume: Double?, uid: String?) { (volumes[id], nil) }
    func setVolume(_ value: Double, source: String) throws { volumes[source] = value }
    func setMuted(_ muted: Bool, source: String) throws {
        guard volumes[source] != nil else { throw OrbitAudioControlError.unavailable }
        volumes[source] = muted ? 0 : 0.5
    }
    func timedMute(_ id: String, seconds: Double) throws {
        guard (1...86400).contains(seconds), let level = volumes[id], level > 0 else { throw OrbitAudioControlError.invalid }
        timed[id] = level
        volumes[id] = 0
    }
    func cancelMute(_ id: String, restoring: Bool) {
        if let old = timed.removeValue(forKey: id), restoring { volumes[id] = old }
    }
    func meterLevel(_ id: String) -> Float? { level }
    func updateEffect(_ source: String, _ edit: (inout OrbitAudioEffectSettings) throws -> Void) throws {
        guard AppFeature.mixer.isAvailable else { throw OrbitAudioControlError.disabled }
        guard source == "output" || source == "app:player" else { throw OrbitAudioControlError.unsupported }
        var next = settings
        try edit(&next)
        guard next.isValid else { throw OrbitAudioControlError.invalid }
        settings = next
    }
    func saveConfiguration(name: String) throws { configurations.append((UUID(),name)) }
    func applyConfigurationAndWait(_ id: UUID) async throws { applied = id }
    func setPinned(_ source: String, _ pinned: Bool) {
        pins.removeAll { $0 == source }
        if pinned { pins.append(source) }
    }
}
@MainActor final class OrbitAudioGroupManager {
    static let shared = OrbitAudioGroupManager()
    var groups = [OrbitAudioGroup]()
    var errors = [UUID:String]()
    var running = false
    func setEnabled(_ flag: Bool) { running = flag }
    func add(name: String) -> UUID? {
        let group = OrbitAudioGroup(name: name, members: [])
        groups.append(group)
        return group.id
    }
    func update(_ group: OrbitAudioGroup) {
        groups[groups.firstIndex { $0.id == group.id }!] = group
    }
}
