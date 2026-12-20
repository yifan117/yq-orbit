// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation
import Combine
import Carbon.HIToolbox
import SwiftUI

// Jobs advance only when a check asks. No work reaches the system queues.
var events: [String] = []
final class DispatchQueue {
    enum QoS { case userInitiated }
    static let main = DispatchQueue(), worker = DispatchQueue()
    static func global(qos: QoS) -> DispatchQueue { worker }
    var jobs = [() -> Void]()
    func async(_ work: @escaping () -> Void) { jobs.append(work) }
    func asyncAfter(deadline: Double, _ work: @escaping () -> Void) {
        events.append("delay \(deadline)")
        async(work)
    }
}
extension Double { static func now() -> Double { 0 } }
func NSHomeDirectory() -> String { "/Fixture" }
struct FileManager {
    static let `default` = FileManager()
    func contentsOfDirectory(atPath: String) throws -> [String] { ["Docs", ".dot", "Library"] }
}
enum CommandBarFileSearch {
    static func isSearchableDirectory(atPath: String) -> Bool { true }
}
enum DefaultsKey {
    static let commandBarFileIgnores = "ignores", commandBarFileScopes = "scopes"
    static let uninstallerCommandBarEnabled = "uninstall", commandBarLinks = "links"
    static let commandBarEmojiSkinTone = "tone", commandBarEmojiShortcut = "emoji"
    static let commandBarRowShortcuts = "rows"
}
final class UserDefaults {
    static let standard = UserDefaults()
    var values: [String: String] = [:]
    var links: [CommandBarLink] = []
    func data(forKey: String) -> Data? { CommandBarLinks.encode(links) }
    func bool(forKey key: String) -> Bool { values[key] == "on" }
    func string(forKey key: String) -> String? { values[key] }
}
enum SettingsPage {}
enum AppLanguage { case enUS, other }
enum CommandBarEmoji { enum SkinTone: String { case none } }
struct CommandBarFeatureStrings {
    let quitFormat = "Quit %@", kindApp = "App", quitConfirmFormat = "Quit %@?", copyHint = "Copy"
    let shortcutConflictFormat = "Conflict %@", uninstallerHomebrewPackageFormat = "Remove %@"
    let urlCleanerNoURL = "invalid", urlCleanerNoChange = "same", urlCleanerCleaned = "clean"
    let urlCleanerRemovedFormat = "removed %@"
}
enum FeatureStrings {
    static func commandBar(_ language: AppLanguage) -> CommandBarFeatureStrings { .init() }
}
final class L10n {
    static let shared = L10n()
    var language = AppLanguage.enUS
    let s = CommandBarFeatureStrings()
}
final class Permissions {
    static let shared = Permissions()
    var accessibility = true
}
enum AppFeature {
    case micMute, uninstaller, commandBar, switcher, windowLayout, killProcess
    static var unavailable: Set<Self> = []
    var isAvailable: Bool { !Self.unavailable.contains(self) }
}
final class MicMuteService {
    static let shared = MicMuteService()
    @Published var isMuted = false
    @Published var warning: String?
}

struct Bundle {
    static let main = Bundle()
    let bundleIdentifier: String? = "self"
}
enum NSSound { static func beep() { events.append("beep") } }
enum NSEvent { static func removeMonitor(_ token: Any) { events.append("remove \(token)") } }
final class NSWorkspace {
    static let shared = NSWorkspace()
    var runningApplications = [NSRunningApplication]()
    var frontmostApplication: NSRunningApplication?
    var notificationCenter: NSWorkspace { self }
    func removeObserver(_ token: String) { events.append(token) }
}
struct NSRunningApplication {
    enum Policy { case regular, accessory }
    var processIdentifier: pid_t, bundleIdentifier: String?, localizedName: String? = "App"
    var bundleURL: URL?
    var activationPolicy = Policy.regular, isTerminated = false
    func activate() { events.append("activate \(processIdentifier)") }
    func terminate() { events.append("quit \(processIdentifier)") }
}
extension NSRunningApplication {
    init?(processIdentifier: pid_t) {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.processIdentifier == processIdentifier
        }) else { return nil }
        self = app
    }
}
enum InstalledApps {
    struct InstalledApp {
        let id: String, bundleID: String?, url: URL
        var name = "App", isSystem = false, alternateNames = ["Other", "Name"]
    }
}
final class GeneralPasteboardAccess {
    static let shared = GeneralPasteboardAccess()
    func async<T>(_ read: @escaping () -> T, then done: @escaping (T) -> Void) {
        DispatchQueue.worker.async {
            let result = read()
            DispatchQueue.main.async { done(result) }
        }
    }
}
final class NSPasteboard {
    enum Kind { case string }
    static let general = NSPasteboard()
    var text: String?
    func string(forType: Kind) -> String? { text }
}
struct URLCleanerService {
    static let shared = Self()
    func clean(_ text: String) -> URLCleaning.Result? { URLCleaning.clean(text) }
    func copy(_ value: String) { events.append("copy \(value)") }
}
enum QuickToolHUD {
    static func show(icon: String, message: String) { events.append("\(icon) \(message)") }
}
final class CommandBarScriptRunner {
    struct Result { let text: String }
    var cache: Result?, pending: ((Result) -> Void)?
    func cachedResult(linkID: UUID, argument: String) -> Result? { cache }
    func runNow(link: CommandBarLink, argument: String, whenAnswered: ((Result) -> Void)? = nil) {
        events.append("run \(argument)")
        pending = whenAnswered
    }
}
enum CommandBarFeatureTests { typealias CopyAnswerHost = CommandBarCatalog }
enum CommandBarCatalog {
    static func copyAnswer(_ text: String) { events.append("copy \(text)") }
    static func build(automationDenied: Bool) -> [CommandBarEntry] { [row] }
    static func emojiEntries(bar: CommandBarFeatureStrings) -> [CommandBarEntry] {
        events.append("emoji")
        return [row]
    }
}
let row = CommandBarEntry(id: "action.a", stableKey: "stable", title: "A", subtitle: "",
                          icon: .symbol("a"), numericRange: 1...10, run: { _ in })

typealias GlobalShortcutModifiers = Set<String>
struct GlobalShortcut: Equatable {
    let keyCode: Int64, modifiers: GlobalShortcutModifiers
    static let commandBarEmojiDefault = Self(keyCode: 1, modifiers: ["cmd"])
    static func saved(for: String, fallback: Self) -> Self { fallback }
}
enum SystemShortcutTakeover {
    enum Role { case commandBarEmoji }
    static var conflict = true, approved = false
    static func setTakeOver(_ key: String, _ flag: Bool) { events.append("\(key) \(flag)") }
    static func conflictsWithMacOS(_ shortcut: GlobalShortcut, for: Role) -> Bool { conflict }
    static func isTakenOver(_ key: String, for shortcut: GlobalShortcut) -> Bool { approved }
}
final class CommandBarService {
    static let shared = CommandBarService()
    var mode = Mode.search, activeCategory: CommandBarSource?, query = "", queryWhenRun = ""
    let scriptRunner = CommandBarScriptRunner()
    func hide() { events.append("hide") }
    func prefill(_ text: String) { events.append("prefill \(text)") }

    var keyMonitor: Any?, keyUpMonitor: Any?, localClickMonitor: Any?, outsideClickMonitor: Any?, flagsMonitor: Any?
    var activationObserver: String?, commandIsHeld = true
    var cachedApps = [InstalledApps.InstalledApp]()
    var hiddenCache = Set<String>(), disabledCache = Set<CommandBarSource>()
    var catalog = [CommandBarEntry](), emojiEntries = [CommandBarEntry]()
    func categoryContent(_ source: CommandBarSource, bar: CommandBarFeatureStrings, limit: Int) -> [CommandBarEntry] {
        limit == 1 && source == .clipboard ? [row] : []
    }
    var isVisible = true, finderAutomationDenied = false, presentationID = 1
    var builtLanguage: AppLanguage?, builtEmojiInputs: EmojiInputs?, micMuteChanges: AnyCancellable?
    struct EmojiInputs: Equatable { let language: AppLanguage, skinTone: String, accessibility: Bool }
    func indexEntries() { events.append("index") }
    func scheduleAnswerRefresh(for id: Int) { events.append("mic \(id)") }
    var fileScopeCache = [String](), fileIgnoreCache = [String]()
    var fileSearchPreferenceSignature: String?, fileScopeLoadGeneration = 0
    var fileSearch: CommandBarService { self }
    func reset() { events.append("reset") }
    func isEnabled(_ source: CommandBarSource) -> Bool { !disabledCache.contains(source) }
    func refreshResults() { events.append("refresh") }

    enum Decision { case offer, save(Bool) }
    var decision = Decision.save(false), issue: String?, aliasWarning: String?
    var selectedEntry: CommandBarEntry? = row
    func entry(withID id: String) -> CommandBarEntry? { id == row.id ? row : nil }
    func rowShortcutIssue(_ key: GlobalShortcut, for entry: CommandBarEntry) -> String? { issue }
    func rowTakeOverDecision(_ key: GlobalShortcut, for entry: CommandBarEntry) -> Decision { decision }
    func storeRowShortcut(_ key: GlobalShortcut?, forKey id: String) { events.append(id + (key == nil ? " clear" : " set")) }
    func acknowledgeEmojiShortcutSwitchOff() { events.append("ack") }
    func stepBack() { events.append("back") }
    func run(_ entry: CommandBarEntry) { events.append(entry.id) }
    func runSelectedAction() { events.append("action") }
    func commitName() { events.append("name") }
    func finish(_ entry: CommandBarEntry, value: Int?) { events.append("finish \(value ?? -1)") }
    func confirmUninstallReview(entryID: String) { events.append("review \(entryID)") }
    func finishUninstallReview() { events.append("done") }
    func confirmUninstallHomebrewRemoval(entryID: String) { events.append("brew \(entryID)") }
}

final class AppUninstaller {
    static let shared = AppUninstaller()
    enum Phase { case results, done, scanning, removing, empty }
    var phase = Phase.empty
    var homebrewCheckFailed = false, selectedHomebrewPackage: Package?
    func retryHomebrewCheck() {}
}
struct Package { let id: String, displayName = "App" }
struct Status {
    enum Action { case install, uninstall }
    var action: Action, package: Package?
}
final class Brew {
    var operationStatus: Status?, untrustedTap: String?, errorMessage: String?
}
func UninstallerHomebrewFailureNote(onRetry: () -> Void) -> EmptyView {
    events.append("retry")
    return EmptyView()
}
enum Output { case status(Status) }
func HomebrewOperationOutputView(homebrew: Brew, output: Output, compact: Bool) -> EmptyView {
    events.append("output")
    return EmptyView()
}
func HomebrewTrustCard(tap: String, compact: Bool) -> EmptyView {
    events.append(tap)
    return EmptyView()
}
struct Controls {
    let uninstaller = AppUninstaller.shared, homebrew = Brew(), l10n = L10n.shared
    final class State { var enabled = false, pending: GlobalShortcut? }
    let state = State()
    var emojiShortcutEnabled: Bool { get { state.enabled } nonmutating set { state.enabled = newValue } }
    var pendingEmojiTakeOver: GlobalShortcut? { get { state.pending } nonmutating set { state.pending = newValue } }
}
