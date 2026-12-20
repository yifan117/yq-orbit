// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

// Every system boundary is in memory. Tests advance each queue explicitly.
final class DispatchQueue {
    enum QoS { case userInitiated }
    static let main = DispatchQueue()
    static let worker = DispatchQueue()
    static func global(qos: QoS) -> DispatchQueue { worker }
    var pending = [() -> Void]()
    func async(_ job: @escaping () -> Void) { pending.append(job) }
    func drain() { while !pending.isEmpty { pending.removeFirst()() } }
}

enum AppUpdateFeedSupport { typealias Feed = String }
typealias GlobalShortcut = Int
enum AppFeature {
    case commandBar, uninstaller, killProcess, textSnippets
    static var disabled = Set<Self>()
    var isAvailable: Bool { !Self.disabled.contains(self) }
}
enum DefaultsKey { case uninstallerCommandBarEnabled, killProcessCommandBarEnabled, commandBarLinks }
enum UserDefaults {
    static var standard: Self.Type { Self.self }
    static var disabled = Set<DefaultsKey>()
    static func bool(forKey key: DefaultsKey) -> Bool { !disabled.contains(key) }
    static func data(forKey key: DefaultsKey) -> Data? { nil }
}
enum Source { case apps, macSettings, links, actions }
enum CommandBarPreferences {
    static func source(ofRowID id: String) -> Source {
        if id.hasPrefix("app.") { return .apps }
        if id.hasPrefix("macsettings.") { return .macSettings }
        return .actions
    }
}
enum CommandBarLinks {
    static func decode(_ data: Data?) -> [String] { ["script"] }
    static func directRunScript(forStableKey key: String, in links: [String]) -> String? {
        links.first { $0 == key }
    }
}
enum InstalledApps {
    typealias InstalledApp = String
    static var found = [String]()
    static func installedApplications(includeSystemApplications: Bool, includeBundledApplications: Bool,
                                      spotlightPaths: [String]) -> [String] {
        precondition(includeSystemApplications && includeBundledApplications && spotlightPaths == ["fixture"])
        return found
    }
}
enum SpotlightNames { static func enriching(_ apps: [String]) -> [String] { apps } }
enum UninstallerSupport {
    static func acceptedApplicationIDs(_ apps: [String]) -> Set<String> { Set(apps.prefix(1)) }
}
enum L10n {
    static var shared: Self.Type { Self.self }
    static var language = "en"
}
enum FeatureStrings {
    static func commandBar(_ language: String) -> String { language }
    static func killProcess(_ language: String) -> String { language }
}
enum CommandBarSystemSettings {
    typealias Pane = String
    static func panes(language: String) -> [Pane] { ["macsettings." + language] }
}
enum CommandBarCatalog {
    static var scripts = [String]()
    static func runScriptDirectly(_ script: String) { scripts.append(script) }
    static func macSettingsEntries(_ panes: [String], bar: String) -> [String] {
        precondition(panes == ["macsettings." + bar])
        return panes
    }
    static func killProcessEntries(_ entries: [String], killStrings: String) -> [String] { entries }
}
final class KillProcessService {
    static let shared = KillProcessService()
    var sortedEntries = ["alpha", "omega"]
    var immediate = false, requests = 0
    func refresh(_ callback: @escaping () -> Void) {
        requests += 1
        if immediate { callback() } else { DispatchQueue.main.async(callback) }
    }
}

enum NSSound {
    static var count = 0
    static func beep() { count += 1 }
}
final class Running {
    let processIdentifier = 42
    var isActive = false, isHidden = false
    var hides = 0
    @discardableResult func hide() -> Bool { hides += 1; return false }
}
enum NSWorkspace {
    static var shared: Self.Type { Self.self }
    static var frontmostApplication: Running?
}
enum WindowServerSupport {
    static var owner = 42
    static func onScreenWindowInfo() -> Int { owner }
    static func frontWindowOwner(in info: Int) -> Int { info }
}
enum TextSnippetService {
    static var shared: Self.Type { Self.self }
    static var visible = false
    static func setCommandBarVisible(_ value: Bool) { visible = value }
}
struct CAMediaTimingFunction {
    enum Name { case easeOut }
    let name: Name
}
final class CABasicAnimation {
    init(keyPath: String) { precondition(keyPath == "opacity") }
    var duration = 0.0, fromValue = 0, toValue = 0
    var timingFunction: CAMediaTimingFunction?
}
final class NSPanel {
    var frame = CGRect.zero
    var isVisible = false, alphaValue = 0, keyCount = 0
    var contentView: NSPanel? { self }
    var layer: NSPanel? { self }
    var fade: Double?
    func makeKey() { keyCount += 1 }
    func orderFrontRegardless() { isVisible = true }
    func add(_ animation: CABasicAnimation, forKey: String) { fade = animation.duration }
}
enum NotchMascotSupport { static func look() -> Int { 1 } }
enum CommandBarDroplet {
    static var shared: Self.Type { Self.self }
    static var landings = [(Double) -> Void]()
    static func drop(from: CGRect, into: CGRect, look: Int, revealed: @escaping (Double) -> Void) {
        landings.append(revealed)
    }
}

struct Entry {
    let key: String
    var needsPrompt = false, keepsBarOpen = false
}
final class Host {
    enum Style { case window, island, droplet }
    let panel = NSPanel(), running = Running()
    var islandHost: NSPanel?, dropSource: CGRect?
    var presentation = Style.window
    var isVisible: Bool { panel.isVisible || presentation == .island }
    var presentationID = UUID(), presentationLifecycle = CommandBarPresentationLifecycle()
    var deferredRowShortcut = CommandBarDeferredRowShortcut()
    var pendingAppShortcut = CommandBarRowShortcuts.PendingAppLaunch()
    var rowShortcuts = [String: Int](), entriesByStableKey = [String: Entry]()
    var hiddenCache = Set<String>(), disabled = Set<Source>()
    var query = "previous", events = [String]()
    var appsLoading = false, macSettingsLoading = false, killProcessEntriesLoading = false
    var cachedApps = [String](), uninstallableAppIDs = Set<String>()
    var macSettingsLanguage: String?
    var macSettingsEntries = [String](), killProcessEntries = [String]()

    static func spotlightApplicationPaths() -> [String] { ["fixture"] }
    func isEnabled(_ source: Source) -> Bool { !disabled.contains(source) }
    func installedApp(for entry: Entry) -> String? { cachedApps.first { $0 == entry.key } }
    func runningApplication(for app: String) -> Running? { running }
    func freshFullEntry(forStableKey key: String) -> Entry? { entriesByStableKey[key] }
    func rebuildRunningEntries() {
        events.append("rebuild")
        for key in cachedApps { entriesByStableKey[key] = Entry(key: key) }
    }
    func indexEntries() {
        events.append("index")
        for key in macSettingsEntries { entriesByStableKey[key] = Entry(key: key) }
    }
    func refreshResults() { events.append("refresh") }
    func exitUninstallReviewIfNeeded() { events.append("exit") }
    func ensurePanel() -> NSPanel { panel }
    func claimKeyboard(with panel: NSPanel) { events.append("claim"); panel.isVisible = true }
    @discardableResult func beginPresentation() -> UUID {
        deferredRowShortcut.cancel()
        presentationID = UUID()
        presentationLifecycle.beginHome(presentationID)
        events.append("begin")
        return presentationID
    }
    func reloadPreferenceCaches() { events.append("preferences") }
    func rememberPasteTarget(for id: UUID) { precondition(id == presentationID); events.append("paste") }
    func adoptASCIIInputSource() { events.append("ascii") }
    func position(_ panel: NSPanel) { events.append("position") }
    func hang(_ panel: NSPanel, below island: CGRect) { events.append("hang") }
    func installMonitors(for host: NSPanel) { events.append(host === panel ? "monitor" : "islandMonitor") }
    func focusField(in host: NSPanel) { events.append(host === panel ? "focus" : "islandFocus") }
    func prepareHomeForCurrentPresentation() { events.append("home") }
    func run(_ entry: Entry) { events.append("run " + entry.key) }
    func finish(_ entry: Entry, value: Int?) { events.append("finish " + entry.key) }
    func hide() { panel.isVisible = false; presentationLifecycle.hide(); events.append("hide") }
    func openHome() {
        panel.isVisible = true
        let id = beginPresentation()
        presentationLifecycle.completeHomeHydration(id, isVisible: true)
    }
}
