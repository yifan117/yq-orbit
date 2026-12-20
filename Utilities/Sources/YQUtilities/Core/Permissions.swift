// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.
// Modified by YQ Software Solutions, 20 December 2026. Share permission request and guidance routing.

import AppKit
import ApplicationServices
import AVFoundation
import Combine
import CoreGraphics
import EventKit
import UserNotifications

/// Central place to check, request and watch the TCC permissions the app uses.
/// Accessibility powers the scroll inverter and the switcher's event tap;
/// Screen Recording powers window titles and thumbnails in the switcher.
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var accessibility = false
    @Published private(set) var screenRecording = false
    /// Optional — only used to make the uninstaller's scan more thorough by
    /// reaching protected locations. There is no API prompt for it; the user
    /// grants it in System Settings.
    @Published private(set) var fullDiskAccess = false
    /// Refreshed inside refresh() only (launch and activation); notifications
    /// have no cheap poll and the portal calls refresh() when it appears.
    @Published private(set) var notifications: NotificationPermissionState = .unknown
    /// Camera access for the preview mirror. The status read is free, so it
    /// rides the same refresh() moments as the rest.
    @Published private(set) var camera: CameraPermissionState = .unknown
    private let calendarReader = CalendarPermissionReader()
    @Published private(set) var calendarAccess: EKAuthorizationStatus?
    @Published private(set) var requestingCalendar = false
    @Published private(set) var calendarRequestFailed = false
    private var calendarPermissionResolution: TimeInterval?

    var keepsCalendarPrompt: Bool {
        NotchSupport.keepsPermissionSurface(requesting: requestingCalendar,
                                            resolvedAt: calendarPermissionResolution,
                                            now: ProcessInfo.processInfo.systemUptime)
    }
    /// Optional microphone access, used only while a recording that asked for
    /// it is active.
    @Published private(set) var microphone: MicrophonePermissionState = .unknown

    enum NotificationPermissionState {
        case granted, denied, undetermined, unknown
    }

    enum CameraPermissionState {
        case granted, denied, undetermined, unknown
    }

    enum MicrophonePermissionState {
        case granted, denied, undetermined, unknown
    }

    private var activePermissionTimer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var defaultsObserver: NSObjectProtocol?
    private var permissionSurfaceDemands: Set<UUID> = []

    private init() {
        refresh()
        // Watch Accessibility and Screen Recording only while a running
        // feature or visible permission surface can use the result. One-shot
        // tools refresh when invoked, so their mere availability must not keep
        // a timer alive in the background.
        // Full Disk Access is deliberately NOT polled here: it can only change
        // across a relaunch (a running process never gains or is meant to lose
        // it mid-session), and probing it touches protected paths, so polling it
        // would just be repeated denied accesses for no gain.
        scheduleActivePermissionPolling()
        // Re-check everything the instant the user returns from System Settings
        // (e.g. after relaunching for Full Disk Access), so the state reflects
        // immediately instead of waiting for the next poll.
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
            self?.scheduleActivePermissionPolling()
        }
        // A preference written away from the main thread must not wait for
        // it here (see `DefaultsChangeObserver`).
        defaultsObserver = DefaultsChangeObserver.observe { [weak self] in
            self?.scheduleActivePermissionPolling()
        }
    }

    deinit {
        activePermissionTimer?.invalidate()
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    private func scheduleActivePermissionPolling() {
        func monitored(_ permission: AppPermission) -> Bool {
            AppFeature.activeFeatures(using: permission).contains { $0.monitorsPermissionChanges }
        }
        let cadence = PermissionPollingSupport.interval(
            visibleSurfaceCount: permissionSurfaceDemands.count,
            accessibilityIsNeeded: monitored(.accessibility),
            screenRecordingIsNeeded: monitored(.screenRecording),
            accessibilityIsGranted: accessibility,
            screenRecordingIsGranted: screenRecording)

        // The installed timer owns the cadence. A preference change that
        // leaves it unchanged must not postpone the next tick.
        guard activePermissionTimer?.timeInterval != cadence else { return }
        activePermissionTimer?.invalidate()
        activePermissionTimer = cadence.map { seconds in
            let poll = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
                self?.refreshActivePermissions()
            }
            poll.tolerance = 0.4 * seconds
            RunLoop.main.add(poll, forMode: .common)
            return poll
        }
    }

    /// Visible permission UI owns a stable demand identifier so repeated
    /// SwiftUI appearances cannot accidentally leave an unbalanced timer.
    func setActivePermissionSurface(_ id: UUID, visible: Bool) {
        if visible {
            permissionSurfaceDemands.insert(id)
            refreshActivePermissions()
        } else {
            permissionSurfaceDemands.remove(id)
        }
        scheduleActivePermissionPolling()
    }

    /// Full refresh including Full Disk Access. Runs at launch and on activation.
    func refresh() {
        refreshActivePermissions()
        refreshNotificationPermission()
        refreshCapture(.video, key: \.camera, granted: .granted, denied: .denied,
                       pending: .undetermined, unknown: .unknown)
        if !requestingCalendar {
            calendarReader.refresh { [weak self] status in
                guard let self, !self.requestingCalendar else { return }
                self.publish(status, at: \.calendarAccess)
            }
        }
        refreshCapture(.audio, key: \.microphone, granted: .granted, denied: .denied,
                       pending: .undetermined, unknown: .unknown)
        // A denied directory listing can block. Only full refreshes perform
        // this work, never the periodic AX/screen checks.
        DispatchQueue.global(qos: .utility).async {
            let granted = DiskAccess().check()
            DispatchQueue.main.async { self.publish(granted, at: \.fullDiskAccess) }
        }
    }

    private func publish<Value: Equatable>(_ value: Value, at key: ReferenceWritableKeyPath<Permissions, Value>) {
        if self[keyPath: key] != value { self[keyPath: key] = value }
    }

    private func refreshCapture<State: Equatable>(_ media: AVMediaType,
                                                  key: ReferenceWritableKeyPath<Permissions, State>,
                                                  granted: State, denied: State, pending: State, unknown: State) {
        let next: State
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: next = granted
        case .denied, .restricted: next = denied
        case .notDetermined: next = pending
        @unknown default: next = unknown
        }
        DispatchQueue.main.async { self.publish(next, at: key) }
    }

    private func refreshNotificationPermission() {
        // Asking the system for the notification centre ends the process
        // outright when it cannot resolve this app, which is what happens
        // when the bundle is replaced or moved out from under a running copy.
        // An update does exactly that, so reporting nothing beats dying.
        guard Bundle.main.bundleIdentifier != nil,
              FileManager.default.fileExists(atPath: Bundle.main.bundlePath) else {
            if notifications != .unknown { notifications = .unknown }
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let state: NotificationPermissionState
            switch settings.authorizationStatus {
            case .authorized, .provisional: state = .granted
            case .denied: state = .denied
            case .notDetermined: state = .undetermined
            @unknown default: state = .unknown
            }
            DispatchQueue.main.async {
                self?.publish(state, at: \.notifications)
            }
        }
    }

    /// Accessibility and Screen Recording only — free, side-effect-free checks
    /// suitable for frequent polling.
    private func refreshActivePermissions() {
        let ax = AXIsProcessTrusted()
        let sr = CGPreflightScreenCaptureAccess()
        DispatchQueue.main.async {
            self.publish(ax, at: \.accessibility)
            self.publish(sr, at: \.screenRecording)
            // A flip can change which cadence applies (e.g. the last grant
            // landed while the app was in the background).
            self.scheduleActivePermissionPolling()
        }
    }

    /// Protected directories safe to use both as access probes and as
    /// registration attempts. Request-only paths stay separate because every
    /// entry here must remain a reliable signal that access was granted.
    private static let fdaGatedDirectories = [
        "Library/Safari",
        "Library/Mail",
        "Library/Messages",
        "Library/Cookies",
        "Library/Suggestions",
        "Library/Application Support/MobileSync",
    ]

    private struct DiskAccess {
        private let home = NSHomeDirectory() as NSString
        private let registrationDirectory = "Library/Application Support/com.apple.TCC"

        private var database: String {
            home.appendingPathComponent(registrationDirectory + "/TCC.db")
        }

        private func readByte() -> Bool {
            guard let file = FileHandle(forReadingAtPath: database) else { return false }
            defer { try? file.close() }
            return (try? file.read(upToCount: 1)) != nil
        }

        private func canList(_ relative: String) -> Bool {
            let path = home.appendingPathComponent(relative)
            return (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil
        }

        func check() -> Bool {
            // A missing database is inconclusive. Even an empty listing
            // counts, provided the directory itself is gated.
            readByte() || Permissions.fdaGatedDirectories.contains(where: canList)
        }

        func register() {
            // Registration attempts every location, including the TCC
            // directory itself. That directory cannot prove access.
            _ = try? Data(contentsOf: URL(fileURLWithPath: database), options: .mappedIfSafe)
            _ = readByte()
            _ = canList(registrationDirectory)
            for path in Permissions.fdaGatedDirectories { _ = canList(path) }
        }
    }

    /// Shows the system Accessibility prompt (once per TCC reset) and floats
    /// the little guide card for the System Settings round trip.
    func requestAccessibility() {
        requestActivePermission(.accessibility)
    }

    /// Shows the system Screen Recording prompt (once per TCC reset) and
    /// floats the guide card, like the Accessibility path.
    func requestScreenRecording() {
        requestActivePermission(.screenRecording)
    }

    private func requestActivePermission(_ kind: PermissionKind) {
        let granted: KeyPath<Permissions, Bool>
        switch kind {
        case .accessibility:
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            granted = \.accessibility
        case .screenRecording:
            CGRequestScreenCaptureAccess()
            granted = \.screenRecording
        default: return
        }
        refreshActivePermissions()
        if !self[keyPath: granted] { PermissionGuideOverlay.shared.show(for: kind) }
    }

    /// Drops this app's entry from the list and asks again. The entry macOS
    /// keeps is bound to the app's code signature, so a copy signed
    /// differently (a local build, an update signed another way) finds the
    /// switch on and the permission gone; nothing short of removing the entry
    /// makes the system ask afresh. `tccutil` does that for the calling
    /// user's own entries with no privilege, and is the command Apple
    /// documents for the purpose.
    func startOver(_ kind: PermissionKind) {
        guard kind == .accessibility || kind == .screenRecording,
              let bundleID = Bundle.main.bundleIdentifier else { return }
        let service = kind == .accessibility ? "Accessibility" : "ScreenCapture"
        // Off the main thread through the bounded runner, like
        // `SelfUninstall.resetTCC`: a stuck tccutil must not hang the UI. The
        // hop back also lets the button's click finish before the card that
        // holds the button is rebuilt by the new request.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            _ = Shell.run("/usr/bin/tccutil", ["reset", service, bundleID])
            DispatchQueue.main.async {
                guard let self else { return }
                self.refreshActivePermissions()
                self.requestActivePermission(kind)
            }
        }
    }

    func openAccessibilitySettings() {
        open(pane: "Privacy_Accessibility")
    }

    func openScreenRecordingSettings() {
        open(pane: "Privacy_ScreenCapture")
    }

    func openFullDiskAccessSettings() {
        open(pane: "Privacy_AllFiles")
    }

    func openFilesAndFoldersSettings() {
        open(pane: "Privacy_FilesAndFolders")
    }

    /// Full Disk Access has no prompt API, and an app only shows up (toggled
    /// off) in its System Settings list once it has attempted to read a
    /// protected location. Touch likely protected paths to register the app,
    /// then open the pane after a short delay so tccd has recorded the denial
    /// before System Settings reads the list. If it still does not appear, the
    /// user can add the app with the list's "+" button.
    func requestFullDiskAccess() {
        DispatchQueue.global(qos: .userInitiated).async {
            DiskAccess().register()

            // Let tccd persist the denial before the pane loads its list.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                self.openFullDiskAccessSettings()
            }
        }
    }

    /// Reading calendar events requires full access even though the app never writes them.
    func requestCalendar() {
        guard !requestingCalendar else { return }
        requestingCalendar = true
        calendarRequestFailed = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let store = EKEventStore()
            store.requestFullAccessToEvents { [weak self, store] _, error in
                _ = store
                let failed = error != nil
                DispatchQueue.main.async { [weak self] in self?.resolveCalendarRequest(hasError: failed) }
            }
        }
    }

    private func resolveCalendarRequest(hasError: Bool) {
        calendarReader.refresh { [weak self] status in
            guard let self else { return }
            self.calendarPermissionResolution = ProcessInfo.processInfo.systemUptime
            self.calendarRequestFailed = NotchCalendarSupport.requestFailed(status: status, hasError: hasError)
            self.calendarAccess = status
            self.requestingCalendar = false
        }
    }

    func openCalendarSettings() {
        open(pane: "Privacy_Calendars")
    }

    func requestCamera() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func requestMicrophone(completion: ((Bool) -> Void)? = nil) {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            DispatchQueue.main.async {
                self?.microphone = granted ? .granted : .denied
                completion?(granted)
            }
        }
    }

    func openCameraSettings() {
        open(pane: "Privacy_Camera")
    }

    func openMicrophoneSettings() {
        open(pane: "Privacy_Microphone")
    }

    func openNotificationSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
        NSWorkspace.shared.open(url)
    }

    func openAutomationSettings() {
        open(pane: "Privacy_Automation")
    }

    func openAudioCaptureSettings() {
        open(pane: "Privacy_AudioCapture")
    }

    func openAppManagementSettings() {
        let pane = URL(string:
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AppBundles")!
        if NSWorkspace.shared.open(pane) { return }

        // A general Privacy & Security page is still useful if a future macOS
        // version stops accepting the pane identifier.
        let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security")!
        NSWorkspace.shared.open(fallback)
    }

    private func open(pane: String) {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
        NSWorkspace.shared.open(url)
    }

    // MARK: - Automation (Apple Events)

    enum AutomationTarget: String, CaseIterable {
        case finder = "com.apple.finder"
    }

    enum AutomationStatus {
        case granted, denied, undetermined, notDeterminable
    }

    /// Never prompts (askUserIfNeeded false). A target that is not running
    /// cannot be checked and reads as notDeterminable. Call off the main
    /// thread; the check can block briefly.
    static func automationStatus(for target: AutomationTarget) -> AutomationStatus {
        var descriptor = AEAddressDesc()
        let bundleID = target.rawValue
        let created = bundleID.withCString { pointer in
            AECreateDesc(typeApplicationBundleID, pointer, bundleID.utf8.count, &descriptor)
        }
        guard created == noErr else { return .notDeterminable }
        defer { AEDisposeDesc(&descriptor) }
        switch AEDeterminePermissionToAutomateTarget(&descriptor, typeWildCard, typeWildCard, false) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .undetermined
        default: return .notDeterminable
        }
    }
}
