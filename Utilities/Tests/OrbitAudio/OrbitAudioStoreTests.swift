import Foundation

// Boundaries for unrelated plug-in/device registries. The production store,
// settings and atomics are tested without starting an engine or using real prefs.
struct OrbitAudioUnitDescriptor: Codable,Equatable { var id = "fixture" }
struct OrbitAudioUnitSetting: Codable,Equatable {
    var id = UUID();var descriptor = OrbitAudioUnitDescriptor();var preparationID: UUID?
    var bypassed = false;var isValid: Bool { true }
}
@MainActor final class OrbitAudioUnitRack {
    static let shared = OrbitAudioUnitRack()
    static let changed = Notification.Name("fixture-units")
    var sources: [String:[OrbitAudioUnitSetting]] = [:]
    func settings(sourceID: String) -> [OrbitAudioUnitSetting] { sources[sourceID] ?? [] }
    func replace(_ sources: [String:[OrbitAudioUnitSetting]]) { self.sources = sources }
}
struct OrbitAudioGroupRoute: Equatable { var uid: String }
enum OrbitAudioGroupRoutes { static func route(forUID: String) -> OrbitAudioGroupRoute? { nil } }

@main enum OrbitAudioStoreTests {
    @MainActor static func main() throws {
        var checks = 0
        func check(_ value: Bool,_ message: String) { precondition(value,message);checks += 1 }
        let domain = "orbit.store-tests."+UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let store = OrbitAudioEffectsStore(preferences: preferences)
        check(!store.needsEngine(for: "fixture"),"Neutral source never starts a tap")
        store.setRequestedMeters(["fixture"])
        check(store.meteringRequested(for: "fixture") && store.needsEngine(for: "fixture"),"A pinned meter requests actual processing even at unity volume")
        check(!store.settings(for: "fixture").metering,"A transient pin never changes the person's saved meter choice")
        store.setRequestedMeters([])
        check(!store.needsEngine(for: "fixture"),"Removing the last transient meter releases its capture request")
        var manual = OrbitAudioEffectSettings();manual.metering = true
        store.set(manual,for: "manual")
        store.setRequestedMeters(["manual"]);store.setRequestedMeters([])
        check(store.meteringRequested(for: "manual"),"Unpinning preserves a manually enabled meter")
        let reopened = OrbitAudioEffectsStore(preferences: preferences)
        check(reopened.meteringRequested(for: "manual"),"Manual meters persist across relaunch")
        check(!reopened.meteringRequested(for: "fixture"),"Transient meter leases never survive relaunch")
        var invalid = manual;invalid.bands = []
        store.set(invalid,for: "manual")
        check(store.settings(for: "manual") == manual,"Malformed settings cannot replace a valid source")
        store.set(manual,for: String(repeating: "x",count: 1025))
        check(store.sources.count == 1,"Unbounded source identifiers cannot be persisted")
        store.setRequestedMeters([String(repeating: "x",count: 1025)])
        check(!store.meteringRequested(for: String(repeating: "x",count: 1025)),"Unbounded transient sources are rejected")
        let snapshot = store.encodeAll()!
        var changed = manual;changed.smartBoost = 0.7
        store.set(changed,for: "manual")
        try store.restoreAll(snapshot)
        check(store.settings(for: "manual") == manual,"Full effects configuration round-trip restores real settings")
        var object = try JSONSerialization.jsonObject(with: snapshot) as! [String:Any]
        object["version"] = 99
        do { try store.restoreAll(JSONSerialization.data(withJSONObject: object));preconditionFailure("Invalid snapshot accepted") }
        catch { checks += 1 }
        check(store.settings(for: "manual") == manual,"Failed imports leave existing state intact")
        print("Effects store: \(checks) checks passed; transient capture leases, persistence, bounds and atomic configuration restore.")
    }
}
