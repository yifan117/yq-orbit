// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Unified preview configuration and event handling.

import AppKit
import AVFoundation
import Carbon.HIToolbox
import SwiftUI

/// A quick mirror before video calls: a small floating panel with the live
/// camera image, summoned from the panel, the quick panel or a global
/// shortcut. The capture session exists only while the panel is on screen,
/// so the camera light and every resource die the moment it closes.
final class CameraPreviewService: ObservableObject {
    static let shared = CameraPreviewService()

    enum PreviewState {
        case idle, waitingPermission, starting, running, denied, noCamera, unavailable
    }

    @Published private(set) var shortcutRegistrationFailed = false
    @Published private(set) var state: PreviewState = .idle
    @Published private(set) var devices: [AVCaptureDevice] = []
    @Published private(set) var selectedDeviceID: String?
    @Published private(set) var isEmbeddedPresented = false
    private var captureGeneration = UUID()
    private var sessionRequest: CameraPreviewRequest?
    private var sessionObservers: [NSObjectProtocol] = []

    /// The session is created on show and destroyed on hide. The view builds
    /// its preview layer from it while the panel is up.
    private(set) var session: AVCaptureSession?

    private let hotkey = QuickToolHotkey(id: 16)
    /// startRunning blocks for a moment, so every session mutation happens
    /// here and only state lands back on the main thread.
    private let sessionQueue = DispatchQueue(label: "com.yqsoftware.utilities.camera-preview")
    private var panel: NSPanel?
    private var eventMonitors: [Any] = []
    private var activationObserver: NSObjectProtocol?
    private var deviceObservers: [NSObjectProtocol] = []
    /// When the permission dialog resolves, the app that was frontmost
    /// before it reactivates a beat later; that activation must not count
    /// as the user clicking away from a mirror they just allowed.
    private var permissionResolvedAt: Date?

    private init() {
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    func syncWithPreferences() {
        let key = DefaultsKey.cameraPreviewShortcut
        let available = AppFeature.cameraPreview.isAvailable
        let registered = hotkey.sync(
            enabled: available && UserDefaults.standard.bool(forKey: DefaultsKey.cameraPreviewShortcutEnabled),
            shortcut: .saved(for: key, fallback: .cameraPreviewDefault),
            storageKey: key
        )
        shortcutRegistrationFailed = !registered
        guard available else { return hide() }
        if !NotchCameraSupport.isEnabled() { hideEmbedded() }
    }

    func suspend() {
        hotkey.unregister()
        hide()
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    private var isPresented: Bool { isVisible || isEmbeddedPresented }

    private var recentPermissionResponse: Bool {
        guard let permissionResolvedAt else { return false }
        return Date().timeIntervalSince(permissionResolvedAt) < 1
    }

    var keepsNotchPermissionPrompt: Bool {
        isEmbeddedPresented && (state == .waitingPermission || recentPermissionResponse)
    }

    private var canEmbed: Bool {
        let notch = NotchService.shared
        return NotchCameraSupport.canPresent(
            expanded: notch.expanded, selected: notch.selected,
            appPanel: notch.showingAppPanel, captureControls: notch.captureControls != nil
        )
    }

    func showEmbedded() {
        guard SessionActivity.shared.isActive, canEmbed, !isEmbeddedPresented else { return }
        hide()
        isEmbeddedPresented = true
        beginCapture()
    }

    func hideEmbedded() {
        guard isEmbeddedPresented else { return }
        hide()
    }

    func toggle() {
        isPresented ? hide() : show()
    }

    func show() {
        guard AppFeature.cameraPreview.isAvailable, SessionActivity.shared.isActive,
              !showInNotchIfEnabled(), !isVisible else { return }
        hideEmbedded()
        let panel = ensurePanel()
        present(panel)
        beginCapture()
    }

    private func present(_ panel: NSPanel) {
        installMonitors(for: panel)
        position(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            panel.animator().alphaValue = 1
        }
    }

    @discardableResult
    func showInNotchIfEnabled() -> Bool {
        guard SessionActivity.shared.isActive, NotchCameraSupport.isEnabled() else { return false }
        NotchService.shared.open(.camera)
        guard canEmbed else { return false }
        showEmbedded()
        return isEmbeddedPresented
    }

    func hide() {
        captureGeneration = UUID()
        isEmbeddedPresented = false
        permissionResolvedAt = nil
        removeMonitors()
        unsubscribe(&deviceObservers)
        stopSession()
        panel?.orderOut(nil)
        state = .idle
        devices = []
        selectedDeviceID = nil
    }

    // MARK: - Capture

    private func beginCapture() {
        let ticket = UUID()
        captureGeneration = ticket
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: startSession()
        case .notDetermined: requestPermission(for: ticket)
        default: state = .denied
        }
    }

    private func requestPermission(for ticket: UUID) {
        state = .waitingPermission
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            DispatchQueue.main.async {
                Permissions.shared.refresh()
                guard let self, self.isPresented, ticket == self.captureGeneration else { return }
                self.permissionResolvedAt = Date()
                // The permission sheet can interrupt the panel animation.
                self.panel?.alphaValue = 1
                guard allowed else {
                    self.state = .denied
                    return
                }
                self.startSession()
            }
        }
    }

    private func observe(_ names: [Notification.Name], on object: AnyObject? = nil,
                         perform action: @escaping (CameraPreviewService) -> Void) -> [NSObjectProtocol] {
        names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                if let self, self.isPresented { action(self) }
            }
        }
    }

    private func unsubscribe(_ tokens: inout [NSObjectProtocol]) {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
    }

    private func startSession() {
        guard isPresented else { return }
        stopSession()
        state = .starting
        if deviceObservers.isEmpty {
            deviceObservers = observe([.AVCaptureDeviceWasConnected, .AVCaptureDeviceWasDisconnected]) {
                $0.handleDevicesChanged()
            }
        }
        refreshDevices()
        let preferred = AVCaptureDevice.userPreferredCamera.flatMap { choice in
            containsCamera(choice.uniqueID) ? choice : nil
        }
        guard let device = preferred ?? devices.first else {
            state = .noCamera
            return
        }
        selectedDeviceID = device.uniqueID
        let capture = AVCaptureSession()
        sessionRequest = CameraPreviewRequest()
        session = capture
        sessionObservers = observe([AVCaptureSession.runtimeErrorNotification,
                                    AVCaptureSession.wasInterruptedNotification], on: capture) { service in
            guard service.session === capture else { return }
            service.stopSession()
            service.state = .unavailable
        }
        configure(device, starting: true)
    }

    // Replacing an input keeps the session running. Only the initial
    // configuration chooses a preset and starts capture.
    private func configure(_ device: AVCaptureDevice, starting: Bool) {
        guard let capture = session, let ticket = sessionRequest else { return }
        sessionQueue.async { [weak self] in
            guard !ticket.isCancelled else { return }
            capture.beginConfiguration()
            if starting {
                if capture.canSetSessionPreset(.medium) { capture.sessionPreset = .medium }
            } else {
                capture.inputs.forEach(capture.removeInput)
            }
            if let source = try? AVCaptureDeviceInput(device: device), capture.canAddInput(source) {
                capture.addInput(source)
            }
            capture.commitConfiguration()
            let connected = !capture.inputs.isEmpty
            if starting && connected && !ticket.isCancelled { capture.startRunning() }
            let running = connected && capture.isRunning
            DispatchQueue.main.async {
                guard let self, self.session === capture, self.isPresented else { return }
                self.state = running ? .running : .unavailable
                if !running { self.stopSession() }
            }
        }
    }

    private func stopSession() {
        unsubscribe(&sessionObservers)
        sessionRequest?.cancel()
        sessionRequest = nil
        guard let retiring = session else { return }
        session = nil
        sessionQueue.async {
            if retiring.isRunning { retiring.stopRunning() }
            retiring.inputs.forEach(retiring.removeInput)
        }
    }

    func retryCapture() {
        if isPresented && state == .unavailable { beginCapture() }
    }

    func selectCamera(_ device: AVCaptureDevice) {
        guard selectedDeviceID != device.uniqueID else { return }
        selectedDeviceID = device.uniqueID
        // A disconnect must never replace this explicit preference.
        AVCaptureDevice.userPreferredCamera = device
        configure(device, starting: false)
    }

    private func refreshDevices() {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        devices = discovery.devices
    }

    private func containsCamera(_ id: String?) -> Bool {
        devices.contains { $0.uniqueID == id }
    }

    private func handleDevicesChanged() {
        refreshDevices()
        switch state {
        case .noCamera where !devices.isEmpty:
            startSession()
        case .starting, .running:
            guard !containsCamera(selectedDeviceID) else { return }
            guard let replacement = devices.first else {
                stopSession()
                state = .noCamera
                return
            }
            selectedDeviceID = replacement.uniqueID
            configure(replacement, starting: false)
        default: return
        }
    }

    // MARK: - Panel

    /// Borderless panels refuse key status by default; the preview needs it
    /// so Esc closes it without a click.
    private final class KeyablePreviewPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = KeyablePreviewPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                                        styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered,
                                        defer: false)
        panel.title = AppInfo.name
        panel.isReleasedWhenClosed = false
        // A mirror is something the user drags next to the meeting window.
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingController(rootView: CameraPreviewView())
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        self.panel = panel
        return panel
    }

    /// Near the top center of the screen with the mouse, where the camera
    /// sits, so the eyes stay close to the lens while checking the image.
    private func position(_ panel: NSPanel) {
        panel.contentViewController?.view.layoutSubtreeIfNeeded()
        let size = panel.contentViewController?.view.fittingSize ?? NSSize(width: 320, height: 240)
        let screen = NSScreen.pointerVisibleFrame
        let x = screen.midX - size.width / 2
        let y = screen.maxY - size.height - 48
        panel.setFrame(NSRect(x: max(screen.minX + 16, min(x, screen.maxX - size.width - 16)),
                              y: max(screen.minY + 16, y),
                              width: size.width,
                              height: size.height),
                       display: true,
                       animate: false)
    }

    // MARK: - Monitors

    /// While the system permission prompt may be up, an outside click or the
    /// prompt's own activation must not tear the panel down mid-question.
    private var dismissesOnOutsideInteraction: Bool {
        state != .waitingPermission
    }

    private func dismissIfOutside(_ panel: NSPanel?, event: NSEvent, global: Bool) {
        guard let panel, panel.isVisible, dismissesOnOutsideInteraction else { return }
        let belongsToPanel = global ? event.windowNumber == panel.windowNumber : event.window === panel
        guard !belongsToPanel, !Self.mouseIsInside(panel) else { return }
        if global && AssistiveKeyboard.ownsCocoaPoint(NSEvent.mouseLocation) { return }
        hide()
    }

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel, event.keyCode == UInt16(kVK_Escape) else { return event }
            self.hide()
            return nil
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak panel] event in
            self?.dismissIfOutside(panel, event: event, global: false)
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak panel] event in
            self?.dismissIfOutside(panel, event: event, global: true)
        }
        eventMonitors = [escape, local, global].compactMap { $0 }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, self.dismissesOnOutsideInteraction,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.bundleIdentifier == Bundle.main.bundleIdentifier || app.bundleIdentifier == AssistiveKeyboard.bundleID { return }
            if !self.recentPermissionResponse { self.hide() }
        }
    }

    private func removeMonitors() {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors.removeAll()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    private static func mouseIsInside(_ panel: NSPanel) -> Bool {
        panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }
}
