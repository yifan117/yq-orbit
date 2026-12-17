import Foundation

// A boundary for the independent library suite. No real effects settings,
// audio engine, network request or standard preference domain is touched.
@MainActor final class OrbitAudioEffectsStore {
    static let shared = OrbitAudioEffectsStore()
    var sources: [String:OrbitAudioEffectSettings] = [:]
    func settings(for source: String) -> OrbitAudioEffectSettings { sources[source] ?? .init() }
    func set(_ settings: OrbitAudioEffectSettings,for source: String) { sources[source] = settings }
}

@main enum OrbitHeadphoneLibraryTests {
    @MainActor static func main() throws {
        var checks = 0
        func check(_ value: Bool,_ message: String) { precondition(value,message);checks += 1 }
        let domain = "orbit.headphone-tests."+UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let library = OrbitHeadphoneLibrary(preferences: preferences)
        let profile = OrbitHeadphoneProfile(name: "Fixture",preamp: -3,filters: [.init(frequency: 1000,gain: 3)])
        library.save(profile)
        check(library.savedProfiles == [profile],"Valid profiles can be saved")
        library.save(profile)
        check(library.savedProfiles.count == 1,"Saving a profile again replaces rather than duplicates")
        var settings = OrbitAudioEffectSettings();settings.headphoneName = "Fixture"
        OrbitAudioEffectsStore.shared.sources = ["fixture":settings]
        library.rename("Fixture",to: "Renamed")
        check(library.savedProfiles[0].name == "Renamed","Profiles can be renamed")
        check(OrbitAudioEffectsStore.shared.sources["fixture"]?.headphoneName == "Renamed","Renaming a profile updates its active label")
        let reopened = OrbitHeadphoneLibrary(preferences: preferences)
        check(reopened.savedProfiles[0].name == "Renamed" && reopened.savedProfiles[0].filters == profile.filters,"Profiles survive relaunch with their real filters")
        library.save(.init(name: "",preamp: 0,filters: profile.filters))
        library.save(.init(name: "Invalid",preamp: .nan,filters: profile.filters))
        check(library.savedProfiles.count == 1,"Invalid profile metadata is rejected")
        library.remove("Renamed")
        check(library.savedProfiles.isEmpty,"Saved profiles can be removed")
        check(OrbitHeadphoneLibrary(preferences: preferences).savedProfiles.isEmpty,"Removal survives relaunch")
        let rows = OrbitHeadphoneLibrary.parseIndex("- [Example (v2)](./vendor/over-ear/Example%20(v2)) by Lab\n- [Bad](./../secrets) by Lab")
        check(rows.count == 1 && rows[0].measurement == "Lab","Upstream catalog parsing retains provenance and rejects traversal")
        check(rows[0].url?.host == "raw.githubusercontent.com" && rows[0].url!.path.hasSuffix("Example (v2) ParametricEQ.txt"),"Profile URLs stay on the official repository")
        for path in ["../outside","/absolute","https://example.com", "vendor\\outside"] {
            check(OrbitHeadphoneEntry(name: "Bad",measurement: "Fixture",path: path).url == nil,"Untrusted profile destinations are rejected")
        }
        print("Headphone library: \(checks) checks passed; saving, duplicate replacement, rename, current label, relaunch, removal, catalog and URL bounds.")
    }
}
