// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Route chooser results by outcome and selected tool together.

import AppKit
import Combine

/// Shared state for the chooser. Every overlay panel observes the same value,
/// so changing a mode on one display updates the controls on all displays.
final class ScreenCaptureSelectionOptions: ObservableObject {
    let availableTools: [ScreenCaptureTool]
    let showsCaptureMenu: Bool
    /// The selection was opened by the Copy text shortcut, so confirming
    /// text reads OCR only. Switching to QR still reads the code.
    let dedicatedTextCapture: Bool
    let controlsInNotch: Bool
    var hasFocusedControl = false
    var onPresentationReady: (() -> Void)?
    var onSelectionProgressChange: ((Bool) -> Void)?
    var onCaptureControlsSurfaceChange: ((CGRect, CGFloat) -> Void)?
    let recorderAudio = RecorderSelectionAudioOptions()
    @Published private(set) var selectedTool: ScreenCaptureTool
    @Published var offersRepeatLastRegion = false
    var onSelectionChange: (() -> Void)?

    init(availableTools: [ScreenCaptureTool], selectedTool: ScreenCaptureTool,
         showsCaptureMenu: Bool, controlsInNotch: Bool = false,
         dedicatedTextCapture: Bool = false) {
        precondition(availableTools.contains(selectedTool))
        self.availableTools = availableTools
        self.selectedTool = selectedTool
        self.showsCaptureMenu = showsCaptureMenu
        self.controlsInNotch = controlsInNotch
        self.dedicatedTextCapture = dedicatedTextCapture
    }

    func select(_ tool: ScreenCaptureTool) {
        guard availableTools.contains(tool), selectedTool != tool else { return }
        selectedTool = tool
        onSelectionChange?()
    }
}

/// One selection surface for every capture tool. Each tool has its own
/// shortcut; the feature services own what happens after selection.
final class ScreenCaptureService: ObservableObject {
    static let shared = ScreenCaptureService()

    /// The tools whose own shortcut could not be registered, so each tool's
    /// settings can say so.
    @Published private(set) var toolShortcutRegistrationFailures: Set<ScreenCaptureTool> = []

    /// One hotkey per tool, built from the tool list so a new mode cannot be
    /// added without one. Ids continue past the hand-assigned quick tool
    /// range, which ends at 24.
    private let toolHotkeys: [ScreenCaptureTool: QuickToolHotkey] = {
        var next: UInt32 = 25
        var hotkeys: [ScreenCaptureTool: QuickToolHotkey] = [:]
        for tool in ScreenCaptureTool.allCases {
            hotkeys[tool] = QuickToolHotkey(id: next)
            next += 1
        }
        return hotkeys
    }()
    private var selection: ScreenshotSelectionController?
    private var options: ScreenCaptureSelectionOptions?
    private var countdown: DispatchWorkItem?
    private var countdownTools: [ScreenCaptureTool]?
    private var countdownRemaining = 0
    private var countdownGeneration = 0

    var protectedWindowIDs: Set<CGWindowID> {
        selection?.protectedWindowIDs ?? []
    }

    private init() {
        for (tool, hotkey) in toolHotkeys {
            hotkey.onPress = { [weak self] in self?.capture(initial: tool, fromShortcut: true) }
        }
    }

    func syncWithPreferences() {
        let availableTools = ScreenCaptureTool.available()
        guard !availableTools.isEmpty else {
            toolShortcutRegistrationFailures = []
            toolHotkeys.values.forEach { $0.unregister() }
            cancelSelection()
            return
        }
        if let activeTools = options?.availableTools ?? countdownTools,
           ScreenshotSupport.captureAvailabilityChanged(activeTools: activeTools,
                                                        availableTools: availableTools) {
            cancelSelection()
        }
        syncToolShortcuts(availableTools: availableTools, defaults: UserDefaults.standard)
    }

    /// A tool's own shortcut opens the same chooser already on that mode. A
    /// tool whose feature is not installed leaves its combination free for
    /// whatever else wants it.
    private func syncToolShortcuts(availableTools: [ScreenCaptureTool],
                                   defaults: UserDefaults) {
        var failures: Set<ScreenCaptureTool> = []
        for (tool, hotkey) in toolHotkeys {
            let keys = tool.dedicatedShortcut
            let enabled = availableTools.contains(tool) && defaults.bool(forKey: keys.enabledKey)
            if !hotkey.sync(enabled: enabled, shortcut: keys.role.savedShortcut,
                            storageKey: keys.role.storageKey) {
                failures.insert(tool)
            }
        }
        toolShortcutRegistrationFailures = failures
    }

    func suspend() {
        toolHotkeys.values.forEach { $0.unregister() }
        cancelSelection()
    }

    /// Opens the same chooser from every feature surface. A feature-specific
    /// button merely picks the initial mode; the person can switch before
    /// selecting anything.
    func capture(initial preferred: ScreenCaptureTool? = nil, fromShortcut: Bool = false) {
        if preferred == .scrolling, ScreenshotService.shared.finishScrollingCaptureIfActive() { return }
        let recorder = ScreenRecorderService.shared
        if preferred == .recording, AppFeature.screenRecorder.isAvailable,
           recorder.stopOrCancelActiveCapture() {
            return
        }
        guard !ScreenshotService.shared.hasActiveCapture, !cancelCountdownIfActive() else { return }
        let duringRecording = recorder.hasActiveCapture
        if duringRecording {
            guard let preferred, preferred.opensDuringRecording(fromShortcut: fromShortcut) else { return }
        }
        guard selection == nil, !ScreenshotSelectionController.isSessionOnScreen else { return }

        let available = ScreenCaptureTool.available()
        guard let first = available.first else { return }
        let tools: [ScreenCaptureTool]
        let selected: ScreenCaptureTool
        if duringRecording {
            // Do not let a digit switch an overlay to another tool mid-recording.
            guard let preferred, available.contains(preferred) else { return }
            selected = preferred
            tools = [preferred]
        } else {
            selected = [preferred, .screenshot].compactMap { $0 }.first(where: available.contains) ?? first
            tools = available
        }

        guard Permissions.shared.screenRecording else {
            // Color sampling itself needs no capture permission, so its
            // direct action keeps the native path when capture access is off.
            if selected == .color {
                ColorSamplerService.shared.pickNative()
            } else {
                Permissions.shared.requestScreenRecording()
            }
            return
        }
        if selected == .recording,
           !ScreenRecorderService.shared.prepareForSelection() {
            return
        }

        let showsCaptureMenu = selected.showsCaptureMenu(fromShortcut: fromShortcut)
        // Only the Copy text shortcut forces OCR. Every other text capture
        // still honors Read QR codes, which is the combined mode.
        let dedicatedTextCapture = fromShortcut && selected == .text
        let delay = selected == .screenshot || selected == .scrolling
            ? ScreenshotSupport.sanitizedDelay(
                UserDefaults.standard.integer(forKey: DefaultsKey.screenshotDelay))
            : 0
        performAfterDelay(delay, tools: tools) { [weak self] in
            self?.beginSelection(tools: tools, selected: selected,
                                 showsCaptureMenu: showsCaptureMenu,
                                 dedicatedTextCapture: dedicatedTextCapture)
        }
    }

    /// The direct full-screen shortcut and the chooser share one countdown.
    /// Pressing either while the other is waiting cancels the pending action.
    func performAfterDelay(_ delay: Int, tools: [ScreenCaptureTool]? = nil, action: @escaping () -> Void) {
        guard delay > 0 else {
            action()
            return
        }
        guard countdown == nil else { return }
        countdownGeneration &+= 1
        countdownRemaining = delay
        countdownTools = tools
        tickCountdown(action: action)
    }

    private func tickCountdown(action: @escaping () -> Void) {
        let remaining = countdownRemaining
        if remaining <= 0 {
            // Release the slot first so the action can start a fresh countdown.
            countdown = nil
            countdownTools = nil
            QuickToolHUD.endCountdown(for: .screenshot)
            action()
            return
        }

        // Both the HUD and the clock can outlive the request that created them.
        let current = { [weak self, generation = countdownGeneration] () -> ScreenCaptureService? in
            guard let self, self.countdownGeneration == generation else { return nil }
            return self
        }
        let tick = DispatchWorkItem {
            guard let service = current(), service.countdown != nil else { return }
            service.countdownRemaining -= 1
            service.tickCountdown(action: action)
        }
        countdown = tick
        QuickToolHUD.showCountdown(remaining, for: .screenshot) {
            _ = current()?.cancelCountdownIfActive()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: tick)
    }

    private func beginSelection(tools: [ScreenCaptureTool], selected: ScreenCaptureTool,
                               showsCaptureMenu: Bool, dedicatedTextCapture: Bool) {
        guard selection == nil, !ScreenshotSelectionController.isSessionOnScreen else { return }
        let options = ScreenCaptureSelectionOptions(availableTools: tools,
                                                    selectedTool: selected,
                                                    showsCaptureMenu: showsCaptureMenu,
                                                    controlsInNotch: NotchSupport.routesCaptureControls() && NotchService.shared.acceptsSystemFeedback,
                                                    dedicatedTextCapture: dedicatedTextCapture)
        self.options = options
        startSelection(options: options)
    }

    private func startSelection(options: ScreenCaptureSelectionOptions) {
        guard selection == nil, !ScreenshotSelectionController.isSessionOnScreen,
              self.options === options else { return }
        let defaults = UserDefaults.standard
        let policy = ScreenshotSupport.unifiedCapturePolicy(
            for: options.selectedTool,
            screenshotFreeze: defaults.bool(forKey: DefaultsKey.screenshotFreeze),
            screenshotIncludePointer: defaults.bool(forKey: DefaultsKey.screenshotIncludePointer),
            screenshotHideYQUtilitiesWindows: defaults.bool(
                forKey: DefaultsKey.screenshotHideYQUtilitiesWindows))
        let controller = ScreenshotSelectionController(
            freeze: policy.freeze,
            includePointer: policy.includePointer,
            showLastRegion: defaults.bool(forKey: DefaultsKey.screenshotShowLastRegion),
            hideYQUtilitiesWindows: policy.hideYQUtilitiesWindows,
            protectedWindowIDs: { [weak options] in
                var windows: Set<CGWindowID> = []
                if AppFeature.screenshot.isAvailable {
                    // The tool can still change while the selection is up, so it
                    // is read here rather than captured. A session on its way out
                    // leaves no tool, and keeps both kinds out.
                    let tool = options?.selectedTool
                    windows = ScreenshotService.shared.protectedWindowIDsForCapture(
                        honoursVisibilityPreference: tool != nil && tool != .recording)
                }
                // The island follows its own preference even without the
                // screenshot feature, and the capture controls it turns into
                // never belong in the pixels.
                if NotchSupport.isEnabled() { windows.formUnion(NotchService.shared.protectedWindowIDs) }
                return windows
            },
            purpose: FeatureStrings.screenshot(L10n.shared.language).screenCaptureTitle,
            mode: policy.usesGeometry ? .geometry : .image,
            supportsScrollingCapture: options.availableTools.contains(.screenshot),
            screenCaptureOptions: options)
        if options.controlsInNotch {
            connectCaptureControlsSurface(options, controller: controller)
            options.onPresentationReady = { [weak self, weak options] in
                guard let self, let options, self.options === options else { return }
                NotchService.shared.presentCaptureControls(options) { [weak self] in self?.cancelSelection() }
            }
        }
        selection = controller
        controller.begin { [weak self, weak controller, weak options] outcome in
            guard let self, let controller, let options,
                  self.selection === controller else { return }
            NotchService.shared.endCaptureControls()
            options.onPresentationReady = nil
            options.onCaptureControlsSurfaceChange = nil
            self.selection = nil
            self.options = nil
            self.route(outcome, selected: options.selectedTool,
                       dedicatedTextCapture: options.dedicatedTextCapture,
                       recorderAudio: options.recorderAudio)
        }
    }

    private func connectCaptureControlsSurface(_ options: ScreenCaptureSelectionOptions,
                                               controller: ScreenshotSelectionController) {
        options.onCaptureControlsSurfaceChange = { [weak self, weak options, weak controller] screenFrame, surfaceHeight in
            guard let self, let options, let controller,
                  self.options === options, self.selection === controller else { return }
            controller.placeFullScreenControlBelowNotch(
                screenFrame: screenFrame,
                surfaceHeight: surfaceHeight)
        }
    }

    private func route(_ outcome: ScreenshotSelectionController.Outcome,
                       selected: ScreenCaptureTool,
                       dedicatedTextCapture: Bool,
                       recorderAudio: RecorderSelectionAudioOptions) {
        guard ScreenshotSupport.captureRouteIsAuthorized(selected: selected) else { return }
        switch (outcome, selected) {
        case (.cancelled, _):
            return
        case (.captured(let image), .screenshot):
            ScreenshotService.shared.receiveUnifiedCapture(image)
        case (.captured(let image), .qr):
            ScreenTextService.shared.receiveQRCapture(image)
        case (.captured(let image), .text):
            if selected.textCaptureRead(dedicatedTextShortcut: dedicatedTextCapture) == .text {
                ScreenTextService.shared.receiveDedicatedTextCapture(image)
            } else {
                ScreenTextService.shared.receiveUnifiedCapture(image)
            }
        case (.region(let region), .recording):
            ScreenRecorderService.shared.record(region, audioOptions: recorderAudio)
        case (.scrollingRegion(let area), .scrolling), (.scrollingRegion(let area), .screenshot):
            ScreenshotService.shared.receiveUnifiedScrollingRegion(area)
        case (.color(let color), .color):
            ColorSamplerService.shared.receiveUnifiedColor(color)
        default:
            showFailure(for: selected)
        }
    }

    private func showFailure(for tool: ScreenCaptureTool) {
        if tool == .recording {
            let strings = FeatureStrings.recorder(L10n.shared.language)
            QuickToolHUD.show(icon: "record.circle", message: strings.recordFailed)
        } else {
            let strings = FeatureStrings.screenshot(L10n.shared.language)
            QuickToolHUD.show(icon: "camera.viewfinder", message: strings.captureFailed)
        }
    }

    @discardableResult
    func cancelCountdownIfActive() -> Bool {
        guard let work = countdown else { return false }
        work.cancel()
        countdown = nil
        countdownTools = nil
        countdownRemaining = 0
        QuickToolHUD.endCountdown(for: .screenshot)
        return true
    }

    private func cancelSelection() {
        NotchService.shared.endCaptureControls()
        options?.onPresentationReady = nil
        options?.onCaptureControlsSurfaceChange = nil
        cancelCountdownIfActive()
        selection?.cancel()
        selection = nil
        options = nil
    }
}
