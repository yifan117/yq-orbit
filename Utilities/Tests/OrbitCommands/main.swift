// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation
import Combine

// No Accessibility, process, preferences, timer or file operations.
func AXIsProcessTrusted() -> Bool { true }
struct Foreground {
    let processIdentifier: Int32 = 1
    let bundleIdentifier = "example.fixture"
}
final class NSWorkspace {
    static let shared = NSWorkspace()
    static let didWakeNotification = Notification.Name("fixture.wake")
    let notificationCenter = NotificationCenter()
    let frontmostApplication: Foreground? = Foreground()
}
enum SelectedTextReader {
    static var value = ""
    static var marker = false
    static func read(processID: Int32) -> (text: String, fromTextMarkers: Bool)? {
        (value, marker)
    }
}

struct CommandBarLink {
    let id = UUID()
    let destination = "/fixture"
}
enum CommandBarLinks {
    static func resultText(_ output: String) -> String? { output.isEmpty ? nil : output }
}
enum Shell {
    static let release = DispatchSemaphore(value: 0)
    static func run(_ path: String, _ arguments: [String], maxOutputBytes: Int) -> (Int32, String) {
        precondition(path == "/fixture" && maxOutputBytes == 65536 && arguments == ["a|b"])
        precondition(release.wait(timeout: .now() + 5) == .success)
        return (0, "answer")
    }
}
struct L10n {
    static let shared = L10n()
    let language = "en"
}
struct FeatureStrings {
    let notificationFormat = "%d %@ %d"
    let notificationTitle = "Fixture"
    let scriptRunFailed = "Failed"
    static func commandBar(_ language: String) -> Self { Self() }
    static func whatsAppDownloads(_ language: String) -> Self { Self() }
}
enum Notifier {
    static func post(title: String, body: String) { fatalError("Notifications are disabled") }
}
enum DefaultsKey {
    case whatsAppDownloadsAutomaticEnabled, whatsAppDownloadsAccessConfirmed
    case whatsAppDownloadsAutomaticStartDate, whatsAppDownloadsIncludeExisting
    case whatsAppDownloadsLastAutoRun, whatsAppDownloadsNotify
}
final class UserDefaults {
    static let standard = UserDefaults()
    var values: [DefaultsKey: Double] = [:]
    func double(forKey key: DefaultsKey) -> Double { values[key] ?? 0 }
    func bool(forKey key: DefaultsKey) -> Bool {
        key == .whatsAppDownloadsAutomaticEnabled || key == .whatsAppDownloadsAccessConfirmed
    }
    func set(_ value: Double, forKey key: DefaultsKey) { values[key] = value }
}
enum AppFeature {
    case cleaner
    var isAvailable: Bool { true }
}
enum WhatsAppDownloadSupport {
    static var isEnabled = true
    static func missedAutomaticCheck(now: Date, lastRun: Date?) -> Bool { false }
    static func nextAutomaticCheck(after: Date) -> Date? { after.addingTimeInterval(3600) }
}
final class Timer {
    var tolerance: Double = 0
    var action: ((Timer) -> Void)?
    init(fire: Date, interval: Double, repeats: Bool, block: @escaping (Timer) -> Void) {
        action = block
    }
    func invalidate() { action = nil }
    func trigger() { action?(self) }
}
final class RunLoop {
    enum Mode { case common }
    static let main = RunLoop()
    var timer: Timer!
    func add(_ item: Timer, forMode: Mode) { timer = item }
}
final class WhatsAppDownloadOrganizer {
    static let shared = WhatsAppDownloadOrganizer()
    var isBusy = false
}
final class WhatsAppDownloadManager {
    static let shared = WhatsAppDownloadManager()
    enum Phase: Equatable {
        case idle, scanning, results, cleaning, done(Int, Int64, Int), failed
    }
    @Published var phase = Phase.idle
    var reviewVisible = false
    var selectedCount = 0
    var selections = 0
    func scan() { phase = .scanning }
    func selectAutomaticRules() { selections += 1 }
    func cleanSelected(automatic: Bool) { fatalError("No fixture selected") }
    func completeAutomaticWithoutCleaning() { phase = .done(0, 0, 0) }
}

let limit = CommandBarSelectionReader.maximumLength
let text = String(repeating: "👩‍💻", count: limit)
SelectedTextReader.value = "\n" + text + " "
SelectedTextReader.marker = true
precondition(CommandBarSelectionReader.readSelection() == (text, SelectedTextReader.value, false))
SelectedTextReader.value += "x"
precondition(CommandBarSelectionReader.readSelection() == ("", "", false))

let runner = CommandBarScriptRunner()
let link = CommandBarLink()
let manager = WhatsAppDownloadManager.shared
let scheduler = WhatsAppDownloadScheduler.shared
let loop = RunLoop.main
let defaults = UserDefaults.standard

func exerciseScheduler() {
    scheduler.syncWithPreferences()
    precondition(defaults.double(forKey: .whatsAppDownloadsAutomaticStartDate) > 0)
    WhatsAppDownloadOrganizer.shared.isBusy = true
    loop.timer.trigger()
    precondition(manager.phase == .idle)
    WhatsAppDownloadOrganizer.shared.isBusy = false
    loop.timer.trigger()
    precondition(manager.phase == .scanning)
    manager.reviewVisible = true
    manager.phase = .results
    DispatchQueue.main.async {
        precondition(manager.selections == 0 && defaults.values[.whatsAppDownloadsLastAutoRun] == nil)
        manager.reviewVisible = false
        loop.timer.trigger()
        precondition(manager.phase == .scanning)
        manager.phase = .results
        DispatchQueue.main.async {
            precondition(manager.selections == 1)
            DispatchQueue.main.async {
                precondition(defaults.double(forKey: .whatsAppDownloadsLastAutoRun) > 0)
                scheduler.stop()
                precondition(scheduler.nextFire == nil && loop.timer.action == nil)
                print("Selection, script and cleanup fixtures passed")
                exit(0)
            }
        }
    }
}

DispatchQueue.main.asyncAfter(deadline: .now() + 10) { fatalError("Missing completion") }
runner.runNow(link: link, argument: "a|b") { _ in fatalError("Stale handler") }
runner.runNow(link: link, argument: "a|b") { answer in
    precondition(answer.text == "answer" && !runner.isAwaiting)
    precondition(runner.cachedResult(linkID: link.id, argument: "a|b") == answer)
    runner.reset()
    precondition(runner.cachedResult(linkID: link.id, argument: "a|b") == nil)
    exerciseScheduler()
}
Shell.release.signal()
dispatchMain()
