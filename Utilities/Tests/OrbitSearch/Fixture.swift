// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation
import SwiftUI

// No timers, processes, clipboard traffic or display writes escape this fixture.
var events = [String]()
extension Double { static func now() -> Double { 0 } }
final class DispatchQueue {
    static let main = DispatchQueue()
    var jobs: [(Double, () -> Void)] = []
    func asyncAfter(deadline: Double, execute: @escaping () -> Void) { jobs.append((deadline, execute)) }
    func fire(_ delay: Double) {
        guard let i = jobs.firstIndex(where: { $0.0 == delay }) else { fatalError("Missing delay \(delay)") }
        jobs.remove(at: i).1()
    }
}
enum NSSound { static func beep() { events.append("beep") } }
enum DefaultsKey {
    static let commandBarQueryHabitKey = "key", commandBarQueryHabits = "habits", commandBarUsage = "usage"
    static let commandBarEmojiShortcut = "emoji", commandBarEmojiShortcutEnabled = "enabled"
    static let commandBarDisabledSources = "disabled", commandBarEmojiSkinTone = "tone"
    static let uninstallerCommandBarEnabled = "uninstall"
}
final class UserDefaults {
    static let standard = UserDefaults()
    var values = [String: Any]()
    func string(forKey key: String) -> String? { values[key] as? String }
    func bool(forKey key: String) -> Bool { values[key] as? Bool == true }
    func set(_ value: Any?, forKey key: String) { values[key] = value; events.append(key) }
    func removeObject(forKey key: String) { values[key] = nil }
}
enum AppFeature {
    case commandBar, uninstaller, clipboardHistory
    static var disabled: Self?
    var isAvailable: Bool { self != Self.disabled }
}
enum SettingsPage {}
struct ColorValue {}
enum GlobalShortcut {
    case commandBarEmojiDefault
    var displayString: String { "fixture" }
    static func saved(for key: String, fallback: Self) -> Self { fallback }
}
enum SystemShortcutTakeover {
    enum Owner { case commandBarEmoji }
    static var consent = false
    static func conflictsWithMacOS(_ shortcut: GlobalShortcut, for owner: Owner) -> Bool {
        events.append("check")
        return true
    }
    static func isTakenOver(_ key: String, for shortcut: GlobalShortcut) -> Bool { consent }
}
struct Hotkey {
    var succeeds = false
    func sync(enabled: Bool, shortcut: GlobalShortcut, storageKey: String) -> Bool {
        events.append(enabled ? "register" : "release")
        return succeeds
    }
}

enum Volume {
    struct URL {
        let fileURLWithPath: String
        var volumeTotalCapacity: Int? { Self.total }
        var volumeAvailableCapacity: Int? { Self.free }
        var volumeAvailableCapacityForImportantUsage: Int64? { Self.important }
        static var total: Int?, free: Int?, important: Int64?
        static var fails = false
        func resourceValues(forKeys keys: Set<URLResourceKey>) throws -> Self {
            precondition(fileURLWithPath == "/" && keys == [.volumeTotalCapacityKey,
                .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            if Self.fails { throw CocoaError(.fileReadUnknown) }
            return self
        }
    }
}
enum NSEvent { static var mouseLocation = CGPoint(x: 10, y: 10) }
struct NSScreen {
    static let screens = [Self()]
    let frame = CGRect(x: 0, y: 0, width: 50, height: 50)
    let deviceDescription: [NSDeviceDescriptionKey: Any] = [.init("NSScreenNumber"): NSNumber(value: 7)]
}
final class BrightnessService {
    static let shared = BrightnessService()
    struct Display { let id: UInt32 }
    var displays = [Display]()
    func refresh() { events.append("refresh") }
    func setBrightness(_ value: Double, for id: UInt32, showOSD: Bool) {
        events.append("set \(id) \(value) \(showOSD)")
    }
}

enum InstalledApps {
    static func isInApplicationsFolder(_ url: URL) -> Bool { url.path.hasPrefix("/Applications/") }
}
enum UninstallerSupport {
    static var allowed = true
    static func selection(for url: URL) -> Bool? { events.append("inspect"); return allowed ? true : nil }
}
struct FileManager {
    static let `default` = Self()
    func displayName(atPath path: String) -> String { "Demo.app.app" }
}
struct CommandBarFeatureStrings { let uninstallAppFormat: String }
enum FeatureStrings {
    enum Language { case enUS, local }
    static func commandBar(_ language: Language) -> CommandBarFeatureStrings {
        .init(uninstallAppFormat: language == .enUS ? "Remove %@" : "Supprimer %@")
    }
}
struct L10n {
    static let shared = Self()
    let language = FeatureStrings.Language.local, uninstallerName = "Review"
    var s: Self { self }
}
enum CommandBarCatalog {
    static func typeAtCursor(_ text: String) { events.append(text) }
    static func quitEntries(_ apps: [NSRunningApplication], bar: CommandBarFeatureStrings) -> [pid_t] {
        apps.map(\.processIdentifier)
    }
    static func appEntries(_ apps: [String], runningBundleIDs: Set<String>, runningPaths: Set<String>,
                           bar: CommandBarFeatureStrings) -> Set<String> { runningBundleIDs.union(runningPaths) }
    static func uninstallEntries(_ apps: [String], uninstallable: Set<String>,
                                 bar: CommandBarFeatureStrings) -> [String] { apps.filter(uninstallable.contains) }
}

final class NSWorkspace {
    static let shared = NSWorkspace()
    static let didTerminateApplicationNotification = Notification.Name("fixture.exit")
    static let applicationUserInfoKey = "app"
    let notificationCenter = NotificationCenter()
    var runningApplications = [NSRunningApplication]()
    var frontmostApplication: NSRunningApplication?
    func exit(_ app: NSRunningApplication) {
        notificationCenter.post(name: Self.didTerminateApplicationNotification, object: nil,
                                userInfo: [Self.applicationUserInfoKey: app])
    }
}
final class NSRunningApplication {
    enum Policy { case regular, accessory }
    var activationPolicy = Policy.regular, isTerminated = false
    static var permitsTermination = true
    var bundleURL: URL?, bundleIdentifier: String?
    let processIdentifier: pid_t
    init(_ pid: pid_t) { processIdentifier = pid }
    convenience init?(processIdentifier pid: pid_t) {
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == pid })
        else { return nil }
        self.init(pid)
        isTerminated = app.isTerminated
    }
    func activate() { events.append("activate") }
    func terminate() -> Bool { events.append("terminate"); return Self.permitsTermination }
}
final class ClipboardHistoryService {
    static let shared = ClipboardHistoryService()
    var isRunning = false, entries = [1]
    var reads: [(Int?) -> Void] = []
    func readPasteboardChangeCount(_ completion: @escaping (Int?) -> Void) { reads.append(completion) }
}
struct Request { func cancel() { events.append("cancel") } }
final class NSTextView {
    var string = ""
    var range: NSRange?
    func insertText(_ text: String, replacementRange: NSRange) { string = text; range = replacementRange }
}
struct Panel { var firstResponder: AnyObject? }
enum UtilityStyle { static let accent = Color.blue }
struct Titles {
    final class Matches {
        var lookups = [String]()
        var offsets = Set<Int>()
        func highlightOffsets(for entry: CommandBarEntry) -> Set<Int> {
            lookups.append(entry.id)
            return offsets
        }
    }
    let service = Matches()
}
enum CommandBarFeatureTests {
    enum CopyAnswerHost { typealias Completion = CommandBarService }
}
final class CommandBarService {
    struct Date { let timeIntervalSince1970 = 1000.0 }
    struct ProcessInfo { static let processInfo = Self(); let processIdentifier: pid_t = 42 }
    enum Mode { case search, actions, argument }
    var mode = Mode.search, selectedEntry: CommandBarEntry?, panel: Panel?
    var query = "", savedQuery = "", queryBeforeCompletion: String?, completedQuery: String?
    var presentationID = UUID(), pendingAnswerRefresh: UUID?, isVisible = true
    var presentationLifecycle = CommandBarPresentationLifecycle()
    var emojiShortcutState = CommandBarEmojiShortcutState(), emojiHotkey = Hotkey()
    var emojiShortcutSwitchedOff = false, emojiShortcutRegistrationFailed = false
    var queryMemory = CommandBarQueryMemory(), queryMemoryStep = 0
    var usageCache = [String: CommandBarUse](), queryHabitStore = CommandBarQueryHabitStoreCache()
    let habitKey = Data(repeating: 1, count: 32)
    var preparedHabitQuery = CommandBarQueryHabits.PreparationCache()
    var quitEntries = [pid_t](), appEntries = Set<String>(), uninstallEntries = [String]()
    let cachedApps = ["one", "two"], uninstallableAppIDs: Set<String> = ["two"]
    var pendingPaste: Request?, pasteTarget: (app: NSRunningApplication, pid: pid_t)?, savedHistoryCount: Int?
    var restartObserver: NSObjectProtocol?, restartPID: pid_t?, restartURL: URL?
    var clipboardEnabled = true
    func isEnabled(_ source: CommandBarSource) -> Bool { clipboardEnabled && source == .clipboard }
    func hide() { events.append("hide"); isVisible = false }
    func completeRestart() { events.append("reopen"); cancelPendingRestart() }
    func indexEntries() { events.append("index") }
    func rebuildCatalog() { precondition(pendingAnswerRefresh == nil); events.append("catalog") }
    func refreshResults() { events.append("results") }
}
