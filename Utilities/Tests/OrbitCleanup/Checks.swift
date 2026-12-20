// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
import ApplicationServices
import Foundation

final class Batch {
    // BATCH
    private static var starts: [pid_t: UInt64] = [:]
    private static var attempts = [pid_t]()
    private static func isProtected(pid: pid_t) -> Bool { pid == 10 }
    private static func identityMatches(_ target: KillTarget) -> Bool { starts[target.pid] == target.startedAt }
    private static func currentStartDescription(pid: pid_t) -> String? {
        if pid == 14 { starts[pid] = 2 }
        return "Mon Jan 1 12:00:00 2024"
    }
    private static func attemptDirectKill(target: KillTarget, force: Bool) -> DirectKillResult {
        attempts.append(target.pid)
        return target.pid == 12 ? .alreadyGone : .needsAdmin
    }
    private enum FeatureStrings {
        static func killProcess(_ language: String) -> FeatureStringsFixture { FeatureStringsFixture() }
        struct FeatureStringsFixture { let adminPromptFormat = "Review %@" }
    }
    private struct L10n {
        static let shared = L10n()
        let language = "en"
    }
    private enum AdminShell {
        static var prompts = 0
        static func runSync(_ command: String, prompt: String) -> Bool {
            prompts += 1
            precondition(prompt == "Review demo")
            precondition(command.contains("/bin/kill -15 13;") && command.contains("/bin/kill -15 15;"))
            precondition(!command.contains("-p 14 ") && !command.contains("-p 11 "))
            starts[13] = nil
            return true
        }
    }
    func check() {
        let rows = (10...15).map { KillTarget(pid: pid_t($0), startedAt: 1) }
        for row in rows { Self.starts[row.pid] = row.pid == 11 ? 2 : 1 }
        let removed = killBatch(rows, force: false, adminPromptProcessName: "demo")
        precondition(Self.attempts == [12, 13, 14, 15])
        precondition(removed == [12, 13] && AdminShell.prompts == 1)
    }
}

enum AutoQuitSupport {
    // SUPPORT
}

final class WindowScan {
    typealias AXUIElement = NSNumber
    private var observers: [pid_t: Bool] = [42: true]
    private var minimizedWindows: [pid_t: AutoQuitSupport.MinimizedWindows<AXUIElement>] = [:]
    private var watched = [AXUIElement]()
    private static var listed = [AXUIElement]()
    private static var minimized = [AXUIElement: Bool]()
    private enum AXWindowResolver {
        static func prepareForRequest(_ element: AXUIElement, deadline: TimeInterval) -> Bool { deadline > 0 }
        static func windowID(for window: AXUIElement) -> CGWindowID? { window.uint32Value }
    }
    private struct NSRunningApplication {
        init?(processIdentifier: pid_t) {}
        let bundleIdentifier = "org.fixture"
    }
    private enum WindowServerSupport {
        static func onScreenWindowInfo() -> [[String: Any]] {
            [[kCGWindowNumber as String: 7, kCGWindowOwnerPID as String: 42,
              kCGWindowIsOnscreen as String: true, kCGWindowAlpha as String: 1]]
        }
    }
    private func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ key: CFString,
                                                _ value: inout CFTypeRef?) -> AXError {
        value = Self.listed as NSArray
        return .success
    }
    private static func boolAttribute(_ window: AXUIElement, _ key: String) -> Bool? { minimized[window] }
    private static func windowAttribute(_ app: AXUIElement, _ key: String, onFailure: () -> Void) -> AXUIElement? {
        listed.first
    }
    private static func ownerPID(of window: AXUIElement) -> pid_t? { 42 }
    private static func minimizedTagForRestore(_ id: CGWindowID) -> Bool? { false }
    private static func isStandardWindow(_ window: AXUIElement, minimized: Bool?, pid: pid_t, deadline: TimeInterval,
                                         bundleIdentifier: @autoclosure () -> String?) -> Bool? { minimized }
    private func watch(window: AXUIElement, observer: Bool, refcon: UnsafeMutableRawPointer,
                       deadline: TimeInterval) -> Bool {
        watched.append(window)
        return true
    }
    // SCAN
    func check() {
        Self.listed = [6, 7, 7]
        Self.minimized[7] = true
        let veto = standardWindows(of: 42, pid: 42, deadline: .infinity, beforeQuit: true)
        precondition(veto.windows == [7] && watched == [7])
        _ = standardWindows(of: 42, pid: 42, deadline: .infinity, beforeQuit: true)
        precondition(watched == [7])
        Self.minimized[7] = false
        _ = standardWindows(of: 42, pid: 42, deadline: .infinity)
        precondition(minimizedWindows[42] == nil)
        let uncertain = standardWindows(of: 42, pid: 42, deadline: .infinity, beforeQuit: true)
        precondition(uncertain.evidence.keepsAppAlive { _ in false })
    }
}
Batch().check()
WindowScan().check()
print("Process identity and window evidence checks passed")
