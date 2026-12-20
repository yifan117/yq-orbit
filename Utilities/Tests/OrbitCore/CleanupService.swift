// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

// Compile only in the isolated service executable. Exercise the real serial
// queue and observers against an in-memory board and private signal sources.
import Foundation

enum NSWorkspace {
    static let shared = StubWorkspace()
    struct StubWorkspace { let notificationCenter = NotificationCenter() }
    static let willSleepNotification = Notification.Name("sleep")
    static let screensDidSleepNotification = Notification.Name("displays")
}

enum DistributedNotificationCenter {
    static let signals = NotificationCenter()
    static func `default`() -> NotificationCenter { signals }
}

enum AppFeature {
    static let clipboardHistory = Feature()
    final class Feature { var isAvailable = true }
}

enum DefaultsKey {
    static let clipboardAutoClearDelay = "duration"
    static let clipboardAutoClearOnDelay = "poll"
    static let clipboardAutoClearOnSleep = "sleep"
    static let clipboardAutoClearOnDisplaySleep = "display"
    static let clipboardAutoClearOnScreenLock = "lock"
}

enum Defaults {
    static func sanitizedClipboardAutoClearDelay(_ value: Int) -> Int { value }
}

final class UserDefaults {
    static let standard = UserDefaults()
    var enabled = Set<String>()
    func bool(forKey key: String) -> Bool { enabled.contains(key) }
    func integer(forKey key: String) -> Int { 10 }
}

final class NSPasteboard {
    static let general = NSPasteboard()
    var changeCount = 40
    func clearContents() -> Int {
        precondition(!Thread.isMainThread)
        changeCount += 1
        return changeCount
    }
}

final class ClipboardHistoryService {
    static let shared = ClipboardHistoryService()
    var ignored = [Int]()
    var refreshes = 0
    func ignoreNextChange(upTo revision: Int) {
        precondition(Thread.isMainThread)
        ignored.append(revision)
    }
    func pasteboardWasCleared() { refreshes += 1 }
}

@main
struct CleanupServiceTests {
    static func main() {
        let queue = GeneralPasteboardAccess.shared
        func drain() {
            var done = false
            queue.async({ true }, then: { done = $0 })
            let end = Date().addingTimeInterval(3)
            while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            precondition(done)
        }
        let service = ClipboardAutoClearService.shared
        let prefs = UserDefaults.standard
        let history = ClipboardHistoryService.shared
        let board = NSPasteboard.general
        let signals = NSWorkspace.shared.notificationCenter
        func sleep() { signals.post(name: NSWorkspace.willSleepNotification, object: nil) }
        func lock() { DistributedNotificationCenter.signals.post(name: .init("com.apple.screenIsLocked"), object: nil) }

        prefs.enabled = ["sleep", "display", "lock", "poll"]
        service.syncWithPreferences()
        drain()
        precondition(history.ignored.isEmpty)
        sleep()
        signals.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        lock()
        drain()
        precondition(history.ignored == [41] && history.refreshes == 1)
        board.changeCount = 42

        // Disable while a sleep clear waits behind another client.
        let gate = DispatchSemaphore(value: 0)
        queue.async { gate.wait() }
        sleep()
        prefs.enabled = []
        service.syncWithPreferences()
        gate.signal()
        drain()
        precondition(board.changeCount == 42)
        prefs.enabled = ["lock"]
        service.syncWithPreferences()
        sleep()
        drain()
        precondition(board.changeCount == 42)
        lock()
        drain()
        precondition(history.ignored == [41, 43] && history.refreshes == 2)
        board.changeCount = 44
        AppFeature.clipboardHistory.isAvailable = false
        lock()
        drain()
        precondition(board.changeCount == 44 && history.refreshes == 2)
        print("Clipboard cleanup service checks passed")
    }
}
