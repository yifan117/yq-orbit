import AppKit
import Combine
import CoreAudio

struct OrbitAudioGroupMember: Codable, Equatable, Identifiable {
    var uid: String
    var level: Double = 1
    var muted = false
    var id: String { uid }
    var gain: Float { muted ? 0 : Float(level) }
    var isValid: Bool { !uid.isEmpty && uid.count <= 1024 && level.isFinite && (0...1).contains(level) }
}

struct OrbitAudioGroup: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var members: [OrbitAudioGroupMember]
    var uid: String { "com.yqsoftware.orbit.output-group." + id.uuidString.lowercased() }
    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 60
            && members.count <= 16 && members.allSatisfy(\.isValid)
            && Set(members.map(\.uid)).count == members.count
            && members.allSatisfy { !$0.uid.hasPrefix("com.yqsoftware.orbit.output-group.") }
    }
}

/// Immutable, prepared off the real-time thread. Member channel ranges follow
/// the ordered stacked/concatenated private aggregate output streams, not one
/// buffer per device (some devices have several planar buffers).
struct OrbitAudioGroupRoute: Codable, Equatable {
    struct Destination: Codable, Equatable {
        let uid: String
        let channels: Int
        let gain: Float
    }
    let uid: String
    let destinations: [Destination]
    var airPlayGain: Float? = nil
    var subdevices: [[String: Any]] {
        destinations.enumerated().map { index, destination in
            [kAudioSubDeviceUIDKey: destination.uid,
             kAudioSubDeviceDriftCompensationKey: index != 0]
        }
    }
    var isValid: Bool {
        guard !destinations.isEmpty, destinations.count <= 16 else { return false }
        for index in destinations.indices {
            let item = destinations[index]
            guard item.channels > 0, item.channels <= 128, item.gain.isFinite, (0...1).contains(item.gain) else { return false }
            for prior in 0..<index where destinations[prior].uid == item.uid { return false }
        }
        if let airPlayGain, !airPlayGain.isFinite || !(0...1).contains(airPlayGain) { return false }
        return true
    }
    var totalChannels: Int { destinations.reduce(0) { $0 + $1.channels } }
}

/// Prepared render routing. No allocation, locking, HAL calls or ownership
/// changes in render(). Render before the existing linked peak limiter.
enum OrbitAudioGroupRender {
    @discardableResult
    static func render(source: AudioBuffer, into output: UnsafeMutableAudioBufferListPointer,
                       route: OrbitAudioGroupRoute, gain: Float = 1, validated: Bool = false) -> Int {
        for buffer in output { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        let sourceChannels = Int(source.mNumberChannels)
        guard sourceChannels > 0, gain.isFinite, gain >= 0,
              let samples = source.mData?.assumingMemoryBound(to: Float.self),
              (validated || route.isValid),
              output.reduce(0, { $0 + Int($1.mNumberChannels) }) == route.totalChannels else { return 0 }
        var frames = Int(source.mDataByteSize) / (sourceChannels * MemoryLayout<Float>.size)
        for buffer in output where buffer.mNumberChannels > 0 {
            guard buffer.mData != nil else { return 0 }
            frames = min(frames, Int(buffer.mDataByteSize) / (Int(buffer.mNumberChannels) * MemoryLayout<Float>.size))
        }
        guard frames > 0 else { return 0 }
        var globalChannel = 0
        for buffer in output {
            let channels = Int(buffer.mNumberChannels)
            guard let target = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for channel in 0..<channels {
                var first = 0
                for destination in route.destinations {
                    let local = globalChannel + channel - first
                    if local >= 0 && local < destination.channels {
                        let scale = gain * destination.gain
                        for frame in 0..<frames {
                            var value: Float = 0
                            if destination.channels == 1 && sourceChannels > 1 {
                                for input in 0..<sourceChannels { value += samples[frame * sourceChannels + input] / Float(sourceChannels) }
                            } else if local < sourceChannels {
                                value = samples[frame * sourceChannels + local]
                            } else if sourceChannels == 1 && local == 1 {
                                value = samples[frame]
                            }
                            let scaled = value * scale
                            target[frame * channels + channel] = scaled.isFinite ? scaled : 0
                        }
                        break
                    }
                    first += destination.channels
                }
            }
            globalChannel += channels
        }
        return frames
    }
}

/// A route snapshot can be read on an engine build queue. Never call this
/// registry from an audio IO callback: capture the immutable route instead.
enum OrbitAudioGroupRoutes {
    private static let lock = NSLock()
    private static var routes: [String: OrbitAudioGroupRoute] = [:]
    static func route(forUID uid: String) -> OrbitAudioGroupRoute? {
        lock.lock(); defer { lock.unlock() }; return routes[uid]
    }
    static func isGroupUID(_ uid: String?) -> Bool { uid?.hasPrefix("com.yqsoftware.orbit.output-group.") == true }
    fileprivate static func publish(_ values: [String: OrbitAudioGroupRoute]) {
        lock.lock(); routes = values; lock.unlock()
    }
}

private enum OrbitAudioGroupHAL {
    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T) -> T? {
        var property = address(selector), result = initial, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, UnsafeMutableRawPointer($0))
        }
        return status == noErr ? result : nil
    }
    static func device(for uid: String) -> AudioObjectID? {
        var property = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var qualifier = uid as CFString, result: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &qualifier) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property,
                UInt32(MemoryLayout<CFString>.size), $0, &size, &result)
        }
        return status == noErr && result != 0 ? result : nil
    }
    static func channels(_ object: AudioObjectID) -> Int {
        var property = address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeOutput), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size, size <= 65536 else { return 0 }
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, memory) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }
    static func restoreDefaultBeforeDestroy(_ object: AudioObjectID, fallback: AudioObjectID?) -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            if read(system, selector, initial: AudioObjectID(0)) == object {
                guard var fallback, fallback != object else { return false }
                var property = address(selector)
                guard AudioObjectSetPropertyData(system, &property, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &fallback) == noErr else { return false }
            }
        }
        return true
    }
}

/// Queue-confined backend; creates public broadcast aggregates using Apple's
/// documented stacked=0 semantics. Private per-app engines flatten the same
/// member list into stacked=1 aggregates and use OrbitAudioGroupRender.
private final class OrbitAudioGroupBackend: @unchecked Sendable {
    struct Active { let object: AudioObjectID; let fingerprint: [String]; let fallback: String?; var name: String }
    let queue = DispatchQueue(label: "com.yqsoftware.orbit.audio-groups", qos: .userInitiated)
    private var active: [UUID: Active] = [:]
    func reconcile(_ groups: [OrbitAudioGroup]) -> ([String: OrbitAudioGroupRoute], [UUID: String]) {
        var routes: [String: OrbitAudioGroupRoute] = [:], errors: [UUID: String] = [:]
        let wanted = Set(groups.map(\.id))
        for id in Array(active.keys) where !wanted.contains(id) {
            destroy(id)
            if active[id] != nil { errors[id] = "Select another output before this group can be removed safely." }
        }
        for group in groups {
            let connected = group.members.compactMap { member -> OrbitAudioGroupRoute.Destination? in
                guard let object = OrbitAudioGroupHAL.device(for: member.uid) else { return nil }
                let channels = OrbitAudioGroupHAL.channels(object)
                guard channels > 0, channels <= 128 else { return nil }
                return .init(uid: member.uid, channels: channels, gain: member.gain)
            }
            let airPlay = group.members.first { $0.uid == AirPlayRouteManager.airPlaySentinelUID }
            let fingerprint = connected.map(\.uid)
            if let previous = active[group.id], previous.fingerprint != fingerprint {
                destroy(group.id)
                if active[group.id] != nil { errors[group.id] = "Select another output before changing disconnected group members."; continue }
            }
            guard !connected.isEmpty else { errors[group.id] = "Connect at least one member device."; continue }
            if active[group.id] == nil {
                if let existing = OrbitAudioGroupHAL.device(for: group.uid) {
                    // A stable owned UID survives a crashed process. Reuse it
                    // only after its exact configured membership is rebuilt.
                    let fallback = connected.first.flatMap { OrbitAudioGroupHAL.device(for: $0.uid) }
                    if OrbitAudioGroupHAL.restoreDefaultBeforeDestroy(existing, fallback: fallback) {
                        guard AudioHardwareDestroyAggregateDevice(existing) == noErr else {
                            errors[group.id] = "An existing group could not be rebuilt."; continue
                        }
                    } else { errors[group.id] = "Select another system output before rebuilding this group."; continue }
                }
                var object: AudioObjectID = 0
                let description: [String: Any] = [kAudioAggregateDeviceNameKey: "Orbit · " + group.name,
                    kAudioAggregateDeviceUIDKey: group.uid, kAudioAggregateDeviceIsPrivateKey: false,
                    kAudioAggregateDeviceIsStackedKey: false,
                    kAudioAggregateDeviceMainSubDeviceKey: connected[0].uid,
                    kAudioAggregateDeviceSubDeviceListKey: connected.enumerated().map { index, member in
                        [kAudioSubDeviceUIDKey: member.uid, kAudioSubDeviceDriftCompensationKey: index != 0] as [String: Any]
                    }]
                let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &object)
                guard status == noErr, object != 0 else { errors[group.id] = "Core Audio could not create the group (\(status))."; continue }
                active[group.id] = .init(object: object, fingerprint: fingerprint, fallback: connected.first?.uid, name: group.name)
            }
            if let item = active[group.id], item.name != group.name {
                let object = item.object
                var name = ("Orbit · " + group.name) as CFString
                var property = OrbitAudioGroupHAL.address(kAudioObjectPropertyName)
                _ = withUnsafePointer(to: &name) { pointer in
                    AudioObjectSetPropertyData(object, &property, 0, nil, UInt32(MemoryLayout<CFString>.size), UnsafeRawPointer(pointer))
                }
                active[group.id]?.name = group.name
            }
            routes[group.uid] = .init(uid: group.uid, destinations: connected,
                airPlayGain: airPlay.flatMap { AirPlayRouteManager.isSpeakerConnected ? $0.gain : nil })
            if connected.count + (airPlay != nil && AirPlayRouteManager.isSpeakerConnected ? 1 : 0) != group.members.count {
                errors[group.id] = "Some members are disconnected; connected devices remain available."
            }
        }
        return (routes, errors)
    }
    private func destroy(_ id: UUID) {
        guard let item = active[id] else { return }
        let fallback = item.fingerprint.lazy.compactMap(OrbitAudioGroupHAL.device).first
        if OrbitAudioGroupHAL.restoreDefaultBeforeDestroy(item.object, fallback: fallback), AudioHardwareDestroyAggregateDevice(item.object) == noErr {
            active.removeValue(forKey: id)
        }
    }
}

@MainActor final class OrbitAudioGroupManager: ObservableObject {
    static let shared = OrbitAudioGroupManager()
    @Published private(set) var groups: [OrbitAudioGroup] = []
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var running = false
    private let defaults: UserDefaults
    private let backend = OrbitAudioGroupBackend()
    private var generation = 0
    private var subscription: AnyCancellable?
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "orbitAudioOutputGroups"), data.count < 131072,
           let decoded = try? JSONDecoder().decode([OrbitAudioGroup].self, from: data) {
            var ids = Set<UUID>()
            groups = Array(decoded.filter { $0.isValid && ids.insert($0.id).inserted }.prefix(16))
        }
    }
    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: "orbitAudioGroupsEnabled")
        enabled ? start() : stop()
    }
    func syncWithPreferences() {
        defaults.bool(forKey: "orbitAudioGroupsEnabled") ? start() : stop()
    }
    func start() {
        guard !running else { return }; running = true
        subscription = AppVolumeMixer.shared.$outputDevices.debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcile() }
        reconcile()
    }
    func stop() {
        running = false; subscription = nil; generation += 1
        let backend = backend, token = generation
        backend.queue.async { [weak self] in
            let result = backend.reconcile([])
            DispatchQueue.main.async {
                guard let self, !self.running, self.generation == token else { return }
                OrbitAudioGroupRoutes.publish([:]); self.errors = result.1
                NotificationCenter.default.post(name: .orbitAudioGroupsChanged, object: nil)
            }
        }
    }
    /// Termination-only: wait for HAL teardown before NSApplication exits.
    func shutdown() {
        running = false; subscription = nil; generation += 1
        let result = backend.queue.sync { backend.reconcile([]) }
        errors = result.1
        OrbitAudioGroupRoutes.publish([:])
    }
    @discardableResult func add(name: String) -> UUID? {
        guard groups.count < 16 else { return nil }
        let value = OrbitAudioGroup(name: name.trimmingCharacters(in: .whitespacesAndNewlines), members: [])
        guard value.isValid else { return nil }; groups.append(value); save(); return value.id
    }
    func update(_ group: OrbitAudioGroup) {
        guard group.isValid, let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[index] = group; save()
    }
    func remove(_ id: UUID) { groups.removeAll { $0.id == id }; save() }
    private func save() {
        if let data = try? JSONEncoder().encode(groups) { defaults.set(data, forKey: "orbitAudioOutputGroups") }
        if running { reconcile() }
    }
    private func reconcile() {
        guard running else { return }
        generation += 1
        let token = generation, values = groups, backend = backend
        backend.queue.async { [weak self] in
            let result = backend.reconcile(values)
            DispatchQueue.main.async {
                guard let self, self.running, self.generation == token else { return }
                OrbitAudioGroupRoutes.publish(result.0); self.errors = result.1
                NotificationCenter.default.post(name: .orbitAudioGroupsChanged, object: nil)
            }
        }
    }
}
extension Notification.Name { static let orbitAudioGroupsChanged = Notification.Name("OrbitAudioGroupsChanged") }
