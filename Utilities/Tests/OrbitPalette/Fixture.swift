// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

// Replacing this value resets the service doubles between picks.
final class Scenario {
    let app = App()
    var frontmostApplication: App?
    var trusted = true, prompted = 0, beeps = 0, reactions = 0
    var enabled = true, filtering = true, disabled = ""
    var features: Set<AppFeature> = [.commandBar, .clipboardHistory]
    var isRunning = true, canPasteFromCommandBar = true, present = true
    var observedChangeCount: Int? = 42
    var copies: [Int] = []
    var current: (() -> Bool)?
    var finishCopy: ((Int?) -> Void)?
    var delay: Double?
    var delayed: (() -> Void)?
    var shortcut: [Int] = []

    init() { frontmostApplication = app }
    func containsCommandBarEntry(_ entry: ClipboardHistoryEntry) -> Bool { present && entry == 7 }
    func copyForCommandBar(_ entry: ClipboardHistoryEntry, expected: Int,
                           request: ClipboardHistoryPasteRequest, isCurrent: @escaping () -> Bool,
                           completion: @escaping (Int?) -> Void) {
        copies.append(expected)
        current = isCurrent
        finishCopy = completion
    }
    func requestAccessibility() { prompted += 1 }
    func reactMascot(_ reaction: Reaction, after: Double) { if after == 0.3 { reactions += 1 } }
    func bool(forKey key: DefaultsKey) -> Bool { key == .clipboardHistoryEnabled ? enabled : filtering }
    func string(forKey key: DefaultsKey) -> String? { disabled }
    func asyncAfter(deadline: Double, execute: @escaping () -> Void) { delay = deadline; delayed = execute }
}

var state = Scenario()
typealias ClipboardHistoryEntry = Int
final class ClipboardHistoryPasteRequest { var isValid = true }
final class App: NSObject {
    var processIdentifier: pid_t = 19
    var isTerminated = false
    var bundleIdentifier: String? = "example.editor"
}
enum Reaction { case happy, celebrate }
enum AppFeature {
    case commandBar, clipboardHistory
    var isAvailable: Bool { state.features.contains(self) }
}
enum DefaultsKey { case clipboardHistoryEnabled, clipboardHistoryFilterSensitiveText, commandBarDisabledSources }
enum CommandBarPreferences {
    enum Source { case clipboard }
    static func disabledSources(from value: String) -> Set<Source> { value == "clipboard" ? [.clipboard] : [] }
}
enum ClipboardHistoryService { static var shared: Scenario { state } }
enum Permissions { static var shared: Scenario { state } }
enum NSWorkspace { static var shared: Scenario { state } }
enum NotchService { static var shared: Scenario { state } }
enum NotchSupport { static func isEnabled() -> Bool { true } }
enum NSSound { static func beep() { state.beeps += 1 } }
enum UserDefaults { static var standard: Scenario { state } }
enum DispatchQueue { static var main: Scenario { state } }
extension Double { static func now() -> Double { 0 } }
func AXIsProcessTrusted() -> Bool { state.trusted }

final class Host {
    var presentationID = UUID()
    var isVisible = true
    var farewell: Reaction?
    var pasteTarget: (app: App, pid: pid_t)? = (state.app, 19)
    var savedHistoryCount: Int? = 27
    var promptedForAccessibility = false
    weak var pendingPaste: ClipboardHistoryPasteRequest?
    func hide() { isVisible = false; pasteTarget = nil; savedHistoryCount = nil }
    func pick() { paste(7, from: presentationID) }
    static func postPasteWhenModifiersReleased(to pid: pid_t, changeCount: Int,
                                               request: ClipboardHistoryPasteRequest,
                                               isCurrent: @escaping () -> Bool, attempt: Int) {
        if request.isValid && isCurrent() { state.shortcut = [Int(pid), changeCount, attempt] }
    }

    var scans: [(String, UUID)] = []
    func refreshAutomationStatus(for id: UUID) { scans.append(("automation", id)); presentationID = UUID() }
    func refreshStorageAnswer(for id: UUID) { scans.append(("storage", id)) }
    func refreshWiFiState(for id: UUID) { scans.append(("wifi", id)) }
    func refreshSystemAnswers(for id: UUID) { scans.append(("system", id)) }
    func loadAppsIfNeeded(for id: UUID) { scans.append(("apps", id)) }
    func loadMacSettingsIfNeeded(for id: UUID) { scans.append(("settings", id)) }
    func loadWindowsIfNeeded(for id: UUID) { scans.append(("windows", id)) }
    func loadMenusIfNeeded(for id: UUID) { scans.append(("menus", id)) }
    func loadSelection(for id: UUID) { scans.append(("selection", id)) }
    func loadKillProcessEntries(for id: UUID) { scans.append(("processes", id)) }
    func loadUninstallSelectionEntries(for id: UUID, requestID: UUID? = nil) {
        scans.append(("uninstall", requestID ?? id))
    }

    func checkOpening(_ suite: TestSuite) {
        let opening = presentationID
        startBackgroundLoads(for: opening)
        suite.expect(scans.map { $0.0 } == ["automation", "storage", "wifi", "system", "apps", "settings",
                                            "windows", "menus", "selection", "processes", "uninstall"]
                     && scans.allSatisfy { $0.1 == opening }, "every scan starts once with the original opening ID")
        paste(7, from: opening)
        isVisible = false
        pick()
        suite.expect(farewell == nil && state.reactions == 0 && state.beeps == 0 && state.copies.isEmpty,
                     "stale or hidden presentations ignore picks")
    }
}

func freshHost() -> Host {
    state = Scenario()
    return Host()
}

let suite = TestSuite()
freshHost().checkOpening(suite)
for capture in [false, true] {
    let host = freshHost()
    state.isRunning = capture
    state.enabled = capture
    state.filtering = capture
    host.pick()
    suite.expect(!host.isVisible && host.farewell == .happy && state.reactions == 1
                 && state.copies == [capture ? 42 : 27] && state.current?() == true,
                 "capture \(capture) uses the right baseline after closing")
    state.finishCopy?(65)
    suite.expect(state.shortcut.isEmpty && state.delay == 0.15, "shortcut waits for the copy")
    state.delayed?()
    suite.expect(state.shortcut == [19, 65, 0] && state.beeps == 0, "shortcut uses the new count and saved PID")
}

for prompted in [false, true] {
    let host = freshHost()
    state.trusted = false
    host.promptedForAccessibility = prompted
    host.pick()
    suite.expect(state.copies.isEmpty && host.promptedForAccessibility && state.prompted == (prompted ? 0 : 1)
                 && state.beeps == (prompted ? 1 : 0), "ask for permission only once before writing")
}

let invalidations: [(String, (Host) -> Void)] = [
    ("focus", { _ in state.frontmostApplication = App() }),
    ("PID", { _ in state.app.processIdentifier += 1 }),
    ("termination", { _ in state.app.isTerminated = true }),
    ("bar", { _ in state.features.remove(.commandBar) }),
    ("history", { _ in state.features.remove(.clipboardHistory) }),
    ("source", { _ in state.disabled = "clipboard" }),
    ("enabled", { _ in state.enabled = false }),
    ("running", { _ in state.isRunning = false }),
    ("admission", { _ in state.canPasteFromCommandBar = false }),
    ("removed entry", { _ in state.present = false })
]
for (name, invalidate) in invalidations + [
    ("baseline", { _ in state.observedChangeCount = nil }),
    ("target", { $0.pasteTarget = nil })
] {
    let host = freshHost()
    invalidate(host)
    host.pick()
    suite.expect(state.copies.isEmpty && state.beeps == 1 && !host.isVisible, "reject before copy for \(name)")
}
for (name, invalidate) in invalidations + [
    ("filter", { _ in state.filtering = false }),
    ("access", { _ in state.trusted = false }),
    ("reopen", { $0.isVisible = true }),
    ("new opening", { $0.presentationID = UUID() }),
    ("cancellation", { $0.pendingPaste?.isValid = false }),
    ("superseded", { $0.pendingPaste = nil })
] {
    let host = freshHost()
    host.pick()
    state.finishCopy?(71)
    invalidate(host)
    state.delayed?()
    suite.expect(state.current?() == false && state.shortcut.isEmpty, "reject delayed paste for \(name)")
}

do {
    let host = freshHost()
    host.pick()
    state.finishCopy?(nil)
    suite.expect(state.beeps == 1 && state.delayed == nil, "failed writing never schedules a shortcut")
}
do {
    let host = freshHost()
    state.app.bundleIdentifier = "com.microsoft.rdc.macos"
    host.pick()
    state.finishCopy?(44)
    suite.expect(state.copies == [42] && state.delayed == nil && state.beeps == 0, "remote desktop only copies")
}
var retiring: Host? = freshHost()
retiring?.pick()
retiring = nil
suite.expect(state.current?() == false, "the outstanding request does not keep the bar alive")
suite.finish()
