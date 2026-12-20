// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import Carbon.HIToolbox
import Combine
import IOKit

/// Watches macOS Secure Event Input and reports the app that was active when
/// it turned on, the only lead macOS gives on who holds it.
///
/// There is no notification for a secure input state change, so the state has
/// to be sampled, and it is sampled only while a surface that shows it
/// registers a demand.
final class SecureInputMonitor: ObservableObject {
    static let shared = SecureInputMonitor()

    @Published private(set) var holder: SecureInputSupport.Holder = .off

    private var observingSurfaces: Set<UUID> = []
    /// Set by AppDelegate around the Settings window's own open/close, not by
    /// any page's onAppear/onDisappear: those do not always run when the
    /// window closes, and do not run at all when the window reopens on a
    /// page that was never removed from the view hierarchy, so `demand`
    /// alone cannot tell whether anything is actually on screen.
    private var isWindowOpen = false
    private var timer: Timer?

    private static let pollInterval: TimeInterval = 2

    private init() {}

    /// Visible UI owns a stable identifier so repeated SwiftUI appearances
    /// cannot leave an unbalanced timer, matching `Permissions`.
    func setObservingSurface(_ id: UUID, visible: Bool) {
        if visible {
            observingSurfaces.insert(id)
            refresh()
        } else {
            observingSurfaces.remove(id)
            if observingSurfaces.isEmpty { publish(.off) }
        }
        schedulePolling()
    }

    /// Called from the Settings window's own delegate callbacks, not from a
    /// page's view lifecycle: a page's demand is left untouched by a close,
    /// so the same demand that was live before the window closed resumes
    /// polling the moment it reopens, on that same page or a different one.
    func setSettingsWindowOpen(_ open: Bool) {
        guard isWindowOpen != open else { return }
        isWindowOpen = open
        if open {
            if !observingSurfaces.isEmpty { refresh() }
        } else {
            // Clearing without a read: a stale `.app(X)` would keep warning
            // about a holder nobody can see while the window is closed.
            publish(.off)
        }
        schedulePolling()
    }

    /// Brings the app that was active when it turned on forward, so the user
    /// can dismiss its password field. Nothing to reveal when there is no
    /// app to point at.
    func revealHolder() {
        guard case .app(_, let pid) = holder,
              let app = NSRunningApplication(processIdentifier: pid) else { return }
        ActivationHandoff.yield(to: app)
        if !app.activate(from: NSRunningApplication.current, options: []) {
            app.activate(options: [])
        }
    }

    private func schedulePolling() {
        guard SecureInputSupport.shouldPoll(observingSurfaceCount: observingSurfaces.count,
                                            windowIsOpen: isWindowOpen) else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let poll = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in self?.refresh() }
        poll.tolerance = 0.4 * Self.pollInterval
        RunLoop.main.add(poll, forMode: .common)
        timer = poll
    }

    private func refresh() {
        guard IsSecureEventInputEnabled() else {
            publish(.off)
            return
        }
        publish(SecureInputSupport.holder(
            isEnabled: true,
            read: Self.recordedHolder(),
            ownPid: getpid(),
            runningApp: Self.owner,
            isProcessAlive: { pid in
                // A system process can exist without accepting our signals.
                kill(pid, 0) == 0 || errno == EPERM
            }))
    }

    private static func owner(_ pid: pid_t) -> (name: String, pid: pid_t)? {
        guard let app = ResponsibleProcess.regularAppOwner(of: pid) else { return nil }
        let id = app.processIdentifier
        return (ResponsibleProcess.displayName(pid: id, fallback: ""), id)
    }

    private func publish(_ next: SecureInputSupport.Holder) {
        DispatchQueue.main.async {
            if self.holder != next { self.holder = next }
        }
    }

    /// The app the window server recorded for this session's secure input.
    ///
    /// It is the session's foreground app at the moment secure input turned
    /// on, not the process that asked for it. On macOS 27.2 a command-line
    /// tool, an accessory app and a background-only app holding it each got
    /// the app in front recorded, never themselves. The window server only
    /// republishes the value when secure input turns on or off, the session
    /// changes, or the foreground empties (which drops the key), so switching
    /// apps afterwards does not move it.
    ///
    /// Three details are load-bearing. The property hangs off `IOResources`,
    /// not the service plane root, which answers nil. The key is absent, not
    /// zero, whenever secure input is off. And the value bridges as
    /// `NSNumber`, so a direct `pid_t` cast fails and silently reads as "no
    /// holder" on a session that has one.
    private static func recordedHolder() -> SecureInputSupport.RegistryRead {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources")
        guard entry != MACH_PORT_NULL else { return .unavailable }
        defer { IOObjectRelease(entry) }
        guard let sessions = IORegistryEntryCreateCFProperty(
            entry, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]] else { return .unavailable }
        return sessionHolder(in: sessions, user: getuid())
    }

    private static func sessionHolder(in sessions: [[String: Any]], user: uid_t) -> SecureInputSupport.RegistryRead {
        for session in sessions {
            let id = session["kCGSSessionUserIDKey"] as? NSNumber
            guard id?.uint32Value == user else { continue }
            let pid = (session["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value ?? 0
            return pid > 0 ? .holder(pid) : .noHolder
        }
        return .unavailable
    }
}
