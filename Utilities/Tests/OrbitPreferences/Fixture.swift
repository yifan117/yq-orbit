// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions, 20 December 2026.

enum PermissionKind { case accessibility, screenRecording, microphone }
struct Prompt {
    func takeUnretainedValue() -> String { "testPrompt" }
}
let kAXTrustedCheckOptionPrompt = Prompt()
enum PermissionGuideOverlay {
    static let shared = Guide()
    final class Guide {
        var shown: [PermissionKind] = []
        func show(for kind: PermissionKind) { shown.append(kind) }
    }
}
final class Permissions {
    var accessibility = false
    var screenRecording = false
    var requests: [PermissionKind] = []
    var refreshes = 0
    func AXIsProcessTrustedWithOptions(_ options: CFDictionary) {
        if (options as NSDictionary)["testPrompt"] as? Bool == true { requests.append(.accessibility) }
    }
    func CGRequestScreenCaptureAccess() { requests.append(.screenRecording) }
    func refreshActivePermissions() { refreshes += 1 }
    // REQUESTS
}

final class Monitor {
    var observingSurfaces = Set<UUID>()
    var isWindowOpen = false
    var timer: Timer?
    static let pollInterval: TimeInterval = 2
    var refreshes = 0
    var cleared = 0
    func publish(_ next: SecureInputSupport.Holder) { if next == .off { cleared += 1 } }
    func refresh() { refreshes += 1 }
    // POLLING

    static func read(_ sessions: [[String: Any]]) -> SecureInputSupport.RegistryRead {
        sessionHolder(in: sessions, user: 9)
    }
}

let suite = TestSuite()
let permissions = Permissions()
permissions.screenRecording = true
permissions.requestAccessibility()
permissions.requestScreenRecording()
suite.expect(permissions.requests == [.accessibility, .screenRecording] && permissions.refreshes == 2,
             "Each prompt checks the active grants")
suite.expect(PermissionGuideOverlay.shared.shown == [.accessibility], "Only missing grants show a guide")
let monitor = Monitor()
let id = UUID()
monitor.setObservingSurface(id, visible: true)
suite.expect(monitor.timer == nil && monitor.refreshes == 1, "A closed window cannot start a poll")
monitor.setSettingsWindowOpen(true)
let first = monitor.timer
monitor.setObservingSurface(id, visible: true)
suite.expect(first != nil && monitor.timer === first, "Repeated appearances keep a single timer")
monitor.setSettingsWindowOpen(false)
suite.expect(first?.isValid == false && monitor.cleared == 1, "Closing clears the holder and timer")
monitor.setSettingsWindowOpen(true)
suite.expect(monitor.timer != nil && monitor.refreshes == 4, "Reopening resumes the retained demand")
monitor.setObservingSurface(id, visible: false)
suite.expect(monitor.timer == nil && monitor.cleared == 2, "A single disappearance removes repeated demand")
let other = ["kCGSSessionUserIDKey": 8, "kCGSSessionSecureInputPID": 2]
let own = ["kCGSSessionUserIDKey": 9, "kCGSSessionSecureInputPID": 42]
suite.expect(Monitor.read([other]) == .unavailable && Monitor.read([other, own]) == .holder(42),
             "Session ownership limits attribution")
suite.finish()
