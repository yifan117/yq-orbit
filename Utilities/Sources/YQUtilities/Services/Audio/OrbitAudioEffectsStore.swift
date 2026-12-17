import Combine
import Foundation

struct OrbitAudioProcessingSignature: Equatable {
    var units: [OrbitAudioUnitSetting] = []
    var group: OrbitAudioGroupRoute?
    var order: [String]?
    static func == (lhs: Self,rhs: Self) -> Bool {
        lhs.group == rhs.group && lhs.order == rhs.order && lhs.units.count == rhs.units.count && zip(lhs.units,rhs.units).allSatisfy {
            $0.id == $1.id && $0.descriptor == $1.descriptor && $0.preparationID == $1.preparationID
        }
    }
}

struct OrbitAudioProcessingContext {
    let mailbox: OrbitAudioEffectMailbox
    let meter: OrbitAudioMeter
    let signature: OrbitAudioProcessingSignature
    let streamID: String
}

struct OrbitAudioEffectPreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    var settings: OrbitAudioEffectSettings
}

@MainActor final class OrbitAudioEffectsStore: ObservableObject {
    static let shared = OrbitAudioEffectsStore()
    static let changed = Notification.Name("orbit.audio.effects.changed")
    @Published private(set) var sources: [String: OrbitAudioEffectSettings] = [:]
    @Published private(set) var presets: [OrbitAudioEffectPreset] = []
    private var requestedMeters = Set<String>()
    private var mailboxes: [String: OrbitAudioEffectMailbox] = [:]
    private var meters: [String: OrbitAudioMeter] = [:]
    private let preferences: UserDefaults
    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        if let data = preferences.data(forKey: "orbit.audio.effects"), data.count <= 1_048_576,
           let saved = try? JSONDecoder().decode([String: OrbitAudioEffectSettings].self, from: data) {
            sources = saved.filter { !$0.key.isEmpty && $0.key.count <= 1024 && $0.value.isValid }
        }
        if let data = preferences.data(forKey: "orbit.audio.effectPresets"), data.count <= 1_048_576,
           let saved = try? JSONDecoder().decode([OrbitAudioEffectPreset].self, from: data) {
            presets = Array(saved.filter { !$0.name.isEmpty && $0.name.count <= 100 && $0.settings.isValid }.prefix(64))
        }
    }
    func settings(for source: String) -> OrbitAudioEffectSettings { sources[source] ?? .init() }
    func set(_ settings: OrbitAudioEffectSettings, for source: String) {
        guard !source.isEmpty, source.count <= 1024, settings.isValid,
              sources[source] != nil || sources.count < 256 else { return }
        sources[source] = settings
        mailbox(for: source).publish(settings)
        if let data = try? JSONEncoder().encode(sources) { preferences.set(data, forKey: "orbit.audio.effects") }
        NotificationCenter.default.post(name: Self.changed, object: source)
    }
    func mailbox(for source: String) -> OrbitAudioEffectMailbox {
        if let existing = mailboxes[source] { return existing }
        let next = OrbitAudioEffectMailbox(settings(for: source)); mailboxes[source] = next; return next
    }
    func meter(for source: String) -> OrbitAudioMeter {
        if let existing = meters[source] { return existing }
        let next = OrbitAudioMeter(); meters[source] = next; return next
    }
    func setRequestedMeters(_ sources: Set<String>) {
        let next = Set(sources.filter { !$0.isEmpty && $0.count <= 1024 }.prefix(256))
        guard requestedMeters != next else { return };requestedMeters = next
        NotificationCenter.default.post(name: Self.changed,object: nil)
    }
    func meteringRequested(for source: String) -> Bool { settings(for: source).metering || requestedMeters.contains(source) }
    func needsEngine(for source: String) -> Bool {
        let settings = settings(for: source)
        return settings.requiresProcessing || meteringRequested(for: source)
            || (!settings.bypass && OrbitAudioUnitRack.shared.settings(sourceID: source).contains { !$0.bypassed })
    }
    func context(for source: String, outputUID: String?) -> OrbitAudioProcessingContext {
        let units = settings(for: source).bypass ? [] : OrbitAudioUnitRack.shared.settings(sourceID: source)
        return .init(mailbox: mailbox(for: source), meter: meter(for: source),
                     signature: .init(units: units, group: outputUID.flatMap(OrbitAudioGroupRoutes.route),order: settings(for: source).processingOrder),
                     streamID: source)
    }
    func savePreset(name: String, source: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100, presets.count < 64 else { return }
        presets.append(.init(name: name, settings: settings(for: source))); persistPresets()
    }
    func removePreset(_ id: UUID) { presets.removeAll { $0.id == id }; persistPresets() }
    func movePreset(_ id: UUID, offset: Int) {
        guard let from = presets.firstIndex(where: { $0.id == id }), presets.indices.contains(from+offset) else { return }
        presets.swapAt(from, from+offset); persistPresets()
    }
    private func persistPresets() {
        if let data = try? JSONEncoder().encode(presets) { preferences.set(data, forKey: "orbit.audio.effectPresets") }
    }
    private struct Snapshot: Codable {
        var version = 1
        var effects: [String: OrbitAudioEffectSettings]
        var units: [String: [OrbitAudioUnitSetting]]
    }
    func encodeAll() -> Data? { try? JSONEncoder().encode(Snapshot(effects: sources, units: OrbitAudioUnitRack.shared.sources)) }
    func restoreAll(_ data: Data?) throws {
        guard let data else { return }
        guard data.count <= 8_388_608 else { throw OrbitHeadphoneProfileError.invalid("The effects configuration is too large.") }
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
        guard snapshot.version == 1, snapshot.effects.count <= 256,
              snapshot.effects.allSatisfy({ !$0.key.isEmpty && $0.key.count <= 1024 && $0.value.isValid }),
              snapshot.units.count <= 64,
              snapshot.units.allSatisfy({ !$0.key.isEmpty && $0.key.count <= 1024 && $0.value.count <= 8 && Set($0.value.map(\.id)).count == $0.value.count && $0.value.allSatisfy(\.isValid) }) else {
            throw OrbitHeadphoneProfileError.invalid("The effects configuration contains invalid values.")
        }
        let removed = Set(sources.keys).subtracting(snapshot.effects.keys)
        sources = snapshot.effects
        for key in Set(mailboxes.keys).union(removed).union(sources.keys) { mailbox(for: key).publish(settings(for: key)) }
        OrbitAudioUnitRack.shared.replace(snapshot.units)
        if let saved = try? JSONEncoder().encode(sources) { preferences.set(saved, forKey: "orbit.audio.effects") }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
