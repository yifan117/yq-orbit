// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 20 December 2026.

import Foundation

final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: Bool] = [:]
    func bool(forKey key: String) -> Bool { values[key] ?? false }
    func set(_ value: Bool, forKey key: String) { values[key] = value }
}

enum DefaultsKey { static let menuBarCombineTemperatures = "combine" }
enum MenuBarMetric: String {
    // METRICS
    func title(_ strings: Strings) -> String { rawValue }
}
struct Strings {
    let monitorShowCPU = "cpu", monitorShowGPU = "gpu", batteryLabel = "battery"
}
struct MenuBarMetricAppearance {
    static var current = Self()
    var allowsCombinedTemperatures = true
}
enum MenuBarMetricSpacing { case current }
enum MenuBarSpacingSupport {
    static func blockGlue(readableStyle: Bool, spacing: MenuBarMetricSpacing) -> String { " " }
}
typealias SystemSnapshot = [MenuBarMetric: String]
enum MenuBarRenderer {
    static func attributed(for snapshot: SystemSnapshot, metrics: [MenuBarMetric],
                           allowStacked: Bool, linePrefix: String) -> NSAttributedString {
        NSAttributedString(string: metrics.compactMap { snapshot[$0] }.joined(separator: "/"))
    }
}

enum StatusHost {
    // GROUPS

    static func run(_ suite: TestSuite) {
        let strings = Strings()
        let metrics: [MenuBarMetric] = [.cpuTemperature, .memory, .cpu, .batteryTemperature, .gpu]
        let snapshot: SystemSnapshot = [.cpu: "7%", .cpuTemperature: "41°", .gpu: "🔋"]
        UserDefaults.standard.set(true, forKey: DefaultsKey.menuBarCombineTemperatures)
        let groups = metricStatusGroups(for: metrics, strings: strings)
        suite.expect(groups.map(\.id) == ["cpu", "memory", "battery", "gpu"], "first occurrence places the pair")
        suite.expect(groups.first?.metrics == [.cpu, .cpuTemperature], "usage comes first within a pair")
        suite.expect(groups[2].focusMetric == .batteryTemperature, "a lone temperature remains clickable")
        let title = NSMutableAttributedString(string: "∞")
        let runs = appendMetrics(metrics, snapshot: snapshot, strings: strings, to: title)
        suite.expect(title.string == "∞  7%/41° 🔋", "empty groups add no separators")
        suite.expect(runs.map(\.metric) == [.cpu, .gpu], "only drawn readings receive clicks")
        suite.expect(runs.map { (title.string as NSString).substring(with: $0.range) } == ["7%/41°", "🔋"],
                     "UTF-16 hit spans skip the countdown and glue")
        MenuBarMetricAppearance.current.allowsCombinedTemperatures = false
        suite.expect(metricStatusGroups(for: metrics, strings: strings).map(\.focusMetric) == metrics,
                     "bars keep temperature items separate")
        for (seconds, label) in [(nil as Double?, "∞"), (-1, "1 min"), (119, "1 min"),
                                 (120, "2 min"), (3599, "59 min"), (3600, "1:00"), (7380, "2:03")] {
            suite.expect(countdown(seconds: seconds) == label, "countdown \(label)")
        }
    }
}

enum AppFeature: String, CaseIterable {
    case first, second, unsupported, island
    enum Group { case normal, dynamicIsland }
    static var selectable: [Self] { allCases.filter { $0.group == .normal } }
    var group: Group { self == .island ? .dynamicIsland : .normal }
    var isHardwareSupported: Bool { self != .unsupported }
    var availabilityKey: String { rawValue }
    var isAvailable: Bool { UserDefaults.standard.bool(forKey: availabilityKey) }
    func enableOnFirstInstall(in defaults: UserDefaults, savedValues: [String: Any]) {
        if savedValues["enabled-" + rawValue] == nil { defaults.set(true, forKey: "enabled-" + rawValue) }
    }
}

final class RuntimeHost {
    static var order: [AppFeature] = []
    static let bindings: [AppFeature: () -> Void] = [
        .first: { order.append(.first) }, .second: { order.append(.second) },
        .unsupported: { order.append(.unsupported) }
    ]
    var loadedThisSession = Set<AppFeature>()
    var offerableThisSession = Set(AppFeature.selectable)
    var revision = 0
    func finishAvailabilityChange() { revision += 1 }
    func savedPreferences() -> [String: Any] { UserDefaults.standard.values }
    // TRANSITIONS
}

let suite = TestSuite()
StatusHost.run(suite)
let host = RuntimeHost()
let preferences = UserDefaults.standard
host.setAvailable([.first, .unsupported, .first, .island], true)
suite.expect(RuntimeHost.order == [.first] && host.revision == 1, "duplicates and blocked installs skip binding")
suite.expect(!AppFeature.island.isAvailable && !AppFeature.unsupported.isAvailable, "gates apply on direct install")
suite.expect(preferences.bool(forKey: "enabled-first"), "direct installs enable first use")
host.setAvailable([.first], true)
suite.expect(host.revision == 1, "unchanged install does not announce")
host.replaceAvailable(with: [.second, .unsupported], enabling: ["explicit"], preservingEnableSettingsFor: [.second])
suite.expect(RuntimeHost.order == [.first, .first, .second, .second], "replacement resyncs installed selections")
suite.expect(host.loadedThisSession == [.first, .second] && host.offerableThisSession == [.unsupported],
             "session history survives removal")
suite.expect(preferences.bool(forKey: "explicit") && !preferences.bool(forKey: "enabled-second"),
             "bulk install preserves enable preferences")
preferences.set(true, forKey: AppFeature.unsupported.availabilityKey)
host.setAvailable([.unsupported], false)
suite.expect(!AppFeature.unsupported.isAvailable && RuntimeHost.order.last == .unsupported,
             "unsupported existing features can be removed")
suite.finish()
