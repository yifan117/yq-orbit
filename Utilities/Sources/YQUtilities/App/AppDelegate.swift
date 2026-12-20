// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import Carbon.HIToolbox
import os.log
import Combine
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    var configuredFeatureKeys: Set<String> = []
    private var statusController: StatusItemController!
    private let popover = NSPopover()
    private var popoverDismissMonitor: Any?
    private var popoverLocalDismissMonitor: Any?
    private var popoverKeyboardMonitor: Any?
    private var popoverIsClosing = false
    /// Counts close fades, so a fade cut short by a reopen never closes the
    /// panel shown after it.
    private var popoverCloseFadeSerial = 0
    private var popoverIsFadingOut = false
    /// The window being faded, kept for the end of the fade even if the
    /// popover has let go of it by then.
    private weak var fadingPopoverWindow: NSWindow?
    private var popoverIsReopening = false
    private var popoverCloseIsAppRequested = false
    /// The last visible geometry and event destination survive AppKit's teardown.
    private var popoverLastFrame: CGRect?
    private var popoverLastWindowNumber: Int?
    private var popoverForeignReopenAt = Date.distantPast
    private var popoverIsSwitchingAnchor = false
    private var panelPresentation: PanelPresentation?
    private var panelPresentationSerial = 0
    private var panelPresentationObservers: [NSObjectProtocol] = []
    /// The app to hand activation back to when the panel is dismissed, so
    /// YQUtilities does not stay in front. Captured when a click opens the panel
    /// and kept current by the observers below while the panel is shown.
    private var panelActivationSource: NSRunningApplication?

    /// Actions opened from our panel keep the app that was actually active,
    /// even when it has no ordinary window in the current Space.
    var panelActivationSourcePID: pid_t? {
        guard let source = panelActivationSource, !source.isTerminated else { return nil }
        return source.processIdentifier
    }
    private var panelActivationObservers: [NSObjectProtocol] = []
    private var popoverCloseReason: PanelCloseReason?
    private var metricAnchorSwitchSerial = 0
    private var storedMetricReading: MenuBarMetric?
    /// The reading last clicked in the menu bar, while its detail is what the
    /// panel shows. The detail header's back button changes the focus without
    /// telling us, so the stored reading alone would still look active.
    private var activeMetricReading: MenuBarMetric? {
        get {
            guard MenuPanelFocus.shared.activeMetric != nil else { return nil }
            return storedMetricReading
        }
        set { storedMetricReading = newValue }
    }
    private var popoverCloseCompletions: [() -> Void] = []
    private var isTerminating = false
    private var terminationPreparationPending = false
    private var quittingForBundleChange = false
    private var cancellables = Set<AnyCancellable>()
    private var settingsWindow: NSWindow?
    private var settingsKeepsAppRegular = false
    private var feedbackWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var requestedOrbitAudioWorkspace = false
    private var requestedDiscover = CommandLine.arguments.contains("--orbit-discover")
    private var supportIntroWindow: NSWindow?
    private var updateHighlightsWindow: NSWindow?
    private var supportIntroCanClose = false
    private var supportIntroIsReview = false
    private var updateHighlightsIsReview = false
    private var updateShowcaseWindow: NSWindow?
    private var updatePreviewWindow: NSWindow?
    private var whatsNewWindow: NSWindow?
    private var whatsNewIsReview = false
    private var updateWindowsKeepingAppRegular = Set<ObjectIdentifier>()
    private var settingsFloatsForWhatsNew = false

    // MARK: - Lifecycle

    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: OrbitAudioRequest.accepts) {
            requestedDiscover = false
            requestedOrbitAudioWorkspace = true
            OrbitAudioWorkspace.shared.show()
        }
        if urls.contains(where: OrbitAudioRequest.acceptsTools) {
            requestedOrbitAudioWorkspace = false
            requestedDiscover = false
            UtilityNavigation.shared.open(.mine)
            openSettingsWindow()
        }
        if urls.count == 1, let url = urls.first, OrbitAudioRequest.acceptsDiscover(url) {
            requestedOrbitAudioWorkspace = false
            requestedDiscover = true
            UtilityNavigation.shared.open(.discover)
            openSettingsWindow()
            return
        }
        FinderNewFileService.handleOpenURLs(urls.filter {
            !OrbitAudioRequest.accepts($0) && !OrbitAudioRequest.acceptsTools($0) && !OrbitAudioRequest.acceptsDiscover($0)
        })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Before any window exists, so nothing is ever built with the wrong
        // appearance and then repainted.
        AppAppearanceController.shared.apply()
        GlobalShortcut.startObservingKeyboardLayout()
        // UNUserNotificationCenter aborts in a process without a bundle;
        // guard keeps ad-hoc runs of the bare binary alive for probing.
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
        }
        beginStartupWatch()
        Self.boundAccessibilityWaits()
        // Pay the first AppKit process lookup before an input callback needs
        // it. Each click still resolves the current process independently.
        _ = AssistiveKeyboard.isRunning

        // Finish the on-disk rename for installs carried over from a pre-2.5
        // build, or retire a leftover old-named bundle. Returns true when we are
        // quitting to relaunch under the new name, so skip the rest of startup.
        if !AppInfo.managedByOrbit && BundleMigration.run() { return }

        DispatchQueue.global(qos: .utility).async {
            RecorderGIFWorkspace.sweep()
        }

        // Shape a clean install before any feature can create a listener,
        // timer or shortcut. The onboarding can replace this set after the
        // person chooses what they actually want.
        FeaturePreset.prepareFirstRunAvailability(preserving: configuredFeatureKeys)
        // Redo a launch at login registration the system lost. The stored
        // choice is the last thing the user expressed in the app; startup
        // never turns the item off. It runs off the main thread, since
        // Service Management can stall while answering (issue #2539).
        LaunchAtLogin.repairAtStartup()

        // Recover displays before other services read the screen layout. The
        // saved list can outlive an uninstall, so it alone decides whether
        // this launch needs the brightness service for recovery.
        if BrightnessService.hasDisplaysToRestore {
            BrightnessService.shared.restoreDisplaysLeftOff()
        }

        // An accessory (LSUIElement) app gets no default main menu, so the standard
        // keyboard shortcuts (Cmd+H/M/W/Q and the Edit shortcuts Cmd+C/V/X/A) have
        // no menu items to fire and do nothing in the Settings window. Install one.
        installMainMenu()
        HorizontalWheelScrolling.install()
        PanelLayout.resetCollapsedSectionsOnce(for: "2.15.1")

        connectStatusItem()
        setUpPopover()
        bindManagers()
        startFeatureServices()
        observeFeatureChanges()
        let skipWindows = startupOfPreviousRunDidNotFinish
        DispatchQueue.main.async { [weak self] in
            self?.finishLaunch(skipWindows: skipWindows)
        }
    }

    @MainActor
    private func connectStatusItem() {
        statusController = StatusItemController()
        if AppInfo.managedByOrbit {
            DistributedNotificationCenter.default()
                .publisher(for: Notification.Name("com.yifan117.Orbit.caretPlacementChanged"))
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.statusController.applyOrbitBarPlacement() }
                .store(in: &cancellables)
            statusController.applyOrbitBarPlacement()
        }
        statusController.onLeftClick = { [weak self] in
            self?.captureStatusClick()
            self?.toggleMainPopover()
        }
        statusController.onRightClick = { [weak self] button in
            if AppFeature.keepAwake.isAvailable
                && UserDefaults.standard.bool(forKey: DefaultsKey.keepAwakeRightClickToggle) {
                KeepAwakeManager.shared.toggle()
            } else {
                self?.showContextMenu(from: button)
            }
        }
        statusController.onMetricClick = { [weak self] metric, button, anchorRect in
            self?.captureStatusClick()
            self?.showMetricPanel(for: metric, anchoredTo: button, anchorRect: anchorRect)
        }
        statusController.onClipboardPreviewClick = {
            // No captureStatusClick() here, unlike the other click handlers:
            // it only ever helps anchor the main popover to a status item,
            // and this action opens the clipboard quick panel instead, which
            // centers itself on the pointer's screen rather than anchoring to
            // any status item.
            ClipboardHistoryService.shared.toggleHistoryWindow()
        }
        // The shelf drop zone chip anchors itself under the menu bar icon. The
        // provider is registered on the type, so a launch with no shelf
        // installed never builds the service (and its saved items) for it.
        ShelfService.statusItemFrameProvider = { [weak self] in
            guard let item = self?.statusController.statusItem, item.isVisible,
                  let window = self?.statusController.button?.window else { return nil }
            let frame = window.frame
            guard StatusItemAnchorSupport.isTrustworthyStatusFrame(frame) else { return nil }
            return frame
        }
    }

    @MainActor
    private func startFeatureServices() {
        // A marker from an earlier build may name a hotkey id this build no
        // longer owns; give it back before any feature decides what to hold,
        // except the ids the switcher is about to take over again, which stay
        // off rather than flipping on and back. It has to run before the first
        // claim of the launch — keep-awake makes one on the next line — because
        // a claim resolves what every source wants together, and a marker no
        // source has spoken for yet resolves to nothing and is handed back whole.
        SystemShortcutTakeover.recoverIfNeeded(keeping: AppSwitcher.launchTakeoverIDs())
        HotkeyManager.shared.onActivate = { KeepAwakeManager.shared.toggle() }
        HotkeyManager.shared.syncWithPreferences()

        KeepAwakeManager.shared.recoverIfNeeded {
            KeepAwakeManager.shared.activateOnLaunchIfNeeded()
        }
        FanControlService.recoverIfNeeded()
        SpacesOrderHold.recoverIfNeeded()
        // One binding per feature: only available features are touched, so a
        // feature switched off in the hub never even instantiates here.
        FeatureRuntime.shared.syncAtLaunch()
        if !AppFeature.finderNewFile.isAvailable { FinderNewFileService.suspend() }
        if AppFeature.monitorPower.isAvailable, PowerSampler.hasInternalBattery {
            MaxCapacityProbe.shared.refreshIfStale()
        }
        UpdateService.shared.startAutomaticChecks()
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    @MainActor
    private func observeFeatureChanges() {
        func resync<P: Publisher>(_ publisher: P, _ features: [AppFeature])
            where P.Failure == Never, P.Output: Equatable {
            publisher.removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { _ in FeatureRuntime.shared.sync(features) }
                .store(in: &cancellables)
        }
        resync(Permissions.shared.$accessibility, [
            .scrollInverter, .scrollHorizontal, .scrollZoom, .scrollSpeed, .focusFollowsMouse,
            .smoothScroll, .linearScroll, .mouseNavigation, .switcher, .dockPreview, .finderCutPaste,
            .finderRename, .autoQuit, .dockClick, .middleClick, .windowMaximizer, .keyboardDebounce,
            .windowLayout, .textSnippets, .brightness, .radialMenu, .mouseButtonShortcuts,
            .mouseClickDebounce, .superKey, .quitWindowProtection, .mixer, .musicBlock,
        ])
        resync(Permissions.shared.$fullDiskAccess, [.uninstaller])
        resync(Permissions.shared.$screenRecording, [.dockPreview, .screenRecorder])

        // Keep the menu titles in step with the in-app language.
        L10n.shared.$language
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.installMainMenu()
                FeatureRuntime.shared.sync([.finderNewFile])
            }
            .store(in: &cancellables)
    }

    @MainActor
    private func openManagedWorkspace() {
        if requestedOrbitAudioWorkspace {
            OrbitAudioWorkspace.shared.show()
        } else {
            UtilityNavigation.shared.open(requestedDiscover ? .discover : .mine)
            openSettingsWindow()
        }
    }

    // Runs after the status item has had a turn to appear. A failed
    // previous startup suppresses optional windows but still queues news.
    @MainActor
    private func finishLaunch(skipWindows: Bool) {
        #if YQUTILITIES_DEVELOPMENT
        let args = CommandLine.arguments
        let stable = args.firstIndex(of: "--preview-stable-update")
        if let index = stable ?? args.firstIndex(of: "--preview-whats-new") {
            let version = args.dropFirst(index + 1).first.flatMap { $0.hasPrefix("-") ? nil : $0 }
            showWhatsNew(from: version ?? AppInfo.version, includeUnreleased: true, isReview: true,
                         previewVersion: stable == nil ? nil : SupportUpdateIntroInfo.releaseVersion)
            return
        }
        #endif
        if AppInfo.managedByOrbit {
            if CommandLine.arguments.contains("--orbit-audio") { requestedOrbitAudioWorkspace = true }
            openManagedWorkspace()
            return
        }
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: DefaultsKey.hasOnboarded) else {
            if !skipWindows { showOnboarding(mode: .full) }
            return
        }
        let previous = defaults.string(forKey: DefaultsKey.lastUpdateIntroVersion)
        queueBrightnessUpdatePromptIfNeeded(previousVersion: previous)
        queueWhatsNewIfNeeded(previousVersion: previous)
        defaults.set(OnboardingInfo.currentFeatureSet, forKey: DefaultsKey.featuresOnboardingVersion)
        defaults.set(AppInfo.version, forKey: DefaultsKey.lastUpdateIntroVersion)
        guard !skipWindows else { return }
        recoverStatusItemAfterUpdate(previousVersion: previous)
        presentUpdateIntros()
    }

    /// Asking another app about its windows waits for that app to answer, and
    /// the wait allowed by default is a second and a half per question. An app
    /// that is busy saving, or stuck on a slow disk, would hold this one still
    /// for that long each time, and this app asks in places where the whole
    /// session is waiting on it. The limit is set once here, low enough that a
    /// slow answer is dropped rather than felt. The value matches what the
    /// window features already settled on for themselves. It applies to every
    /// question asked from this process, whichever element it is asked of, so
    /// it also covers the places that never set one of their own.
    private static func boundAccessibilityWaits() {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.35)
    }

    // MARK: - Startup that did not finish

    /// A start is marked as under way before anything else happens and cleared
    /// once the app has been running healthily for a while, or when it is
    /// quit properly. Finding the mark still set means the previous run died
    /// on the way up, and this one leaves the optional windows out of it.
    private var startupOfPreviousRunDidNotFinish = false

    /// How long a run has to last before its start counts as having worked.
    /// Comfortably past the point where the reported failures happened.
    private static let healthyStartupSeconds: TimeInterval = 20

    private func beginStartupWatch() {
        let defaults = UserDefaults.standard
        startupOfPreviousRunDidNotFinish = defaults.bool(forKey: DefaultsKey.startupDidNotFinish)
        defaults.set(true, forKey: DefaultsKey.startupDidNotFinish)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.healthyStartupSeconds) {
            UserDefaults.standard.removeObject(forKey: DefaultsKey.startupDidNotFinish)
        }
    }

    private func endStartupWatch() {
        UserDefaults.standard.removeObject(forKey: DefaultsKey.startupDidNotFinish)
    }

    /// The installer is already waiting for our exit, or uninstall has
    /// already removed our data. Only this request may skip the video delay.
    static func terminateForBundleChange() {
        let delegate = NSApp.delegate as? AppDelegate
        delegate?.quittingForBundleChange = true
        defer { delegate?.quittingForBundleChange = false }
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let bundleChange = quittingForBundleChange
        quittingForBundleChange = false
        if terminationPreparationPending { return .terminateLater }
        // Video delivery needs the main queue and may open an editor. Decline
        // this quit before AppKit enters its modal wait or we close admission.
        if !bundleChange, ScreenRecorderService.shared.shouldCancelTerminationForVideo() {
            FeatureRuntime.shared.cancelRelaunch()
            return .terminateCancel
        }
        let finderPending = FinderNewFileService.beginTermination()
        _ = ScreenCaptureService.shared.cancelCountdownIfActive()
        let audioPending = ScreenRecorderService.shared.beginTermination()
        func readyForExit() -> Bool {
            if FeatureRuntime.shared.prepareRelaunchIfRequested() { return true }
            FinderNewFileService.cancelTermination()
            ScreenRecorderService.shared.cancelTermination()
            return false
        }
        guard finderPending || audioPending || InputSourceBorrow.restoreTo != nil else {
            return readyForExit() ? .terminateNow : .terminateCancel
        }
        terminationPreparationPending = true
        // AppKit can wait inside a main-queue callback. Both barriers deliver
        // on the main run loop in its ordinary and modal modes.
        ScreenRecorderService.shared.finishAudioBeforeTermination { [weak self] in
            FinderNewFileService.finishPendingIOBeforeTermination { [weak self] in
                InputSourceBorrow.restore()
                let accepted = readyForExit()
                self?.terminationPreparationPending = false
                sender.reply(toApplicationShouldTerminate: accepted)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        InputSourceBorrow.restore()
        // Quitting properly means the start worked, whenever it happened.
        endStartupWatch()
        if AppFeature.brightness.isAvailable {
            BrightnessService.shared.restoreDisplaysBeforeTermination()
        }
        ExtraBrightnessService.shared.stop()
        ProcessUsageService.shared.stopNetworkMonitoring(force: true)
        URLCleanerService.shared.stop()
        FocusFollowsMouseService.shared.stop()
        WindowMaximizer.shared.stop()
        WindowLayoutService.shared.suspend()
        KeyboardDebounceService.shared.suspend()
        MouseClickDebounceService.shared.suspend()
        TextSnippetService.shared.suspend()
        // Takes the Super key mapping back out before the process goes away.
        SuperKeyService.shared.suspend()
        // Dock's app and window switcher hotkeys persist after quit.
        AppSwitcher.shared.suspend()
        MouseButtonShortcutService.shared.suspend()
        MiddleClickService.shared.suspend()
        ScrollInverter.shared.suspend()
        SmoothScrollService.shared.suspend()
        if AppFeature.mouseAcceleration.isAvailable
            || MouseAccelerationRecovery.hasPendingEntries() {
            MouseAccelerationService.shared.stop()
        }
        MouseNavigationService.shared.suspend()
        DockPreviewService.shared.stop()
        SoundOutputSwitcher.shared.stop()
        PreciseVolumeRollerService.shared.stop()
        MainActor.assumeIsolated { OrbitAudioIntegration.shutdown() }
        AppVolumeMixer.shared.stopAll()
        FanControlService.restoreBeforeTerminationIfNeeded()
        // Restore a singular preferred-microphone override. An active
        // microphone priority selection remains the system input on quit.
        AudioInputDeviceManager.shared.stop()
        // Flushes any scratchpad edit still inside the save debounce.
        ScratchpadService.shared.suspend()
        // Every macOS shortcut a feature took over goes back now, whichever
        // feature held it; not all of them suspend here.
        SystemShortcutTakeover.restoreAll()
        // The clipboard history persists through an async pipeline; the last
        // mutation (often a Clear) must land before the process dies.
        if AppFeature.clipboardHistory.isAvailable {
            ClipboardHistoryService.shared.flushBeforeTermination()
        }
        KeepAwakeManager.shared.deactivate(reason: .quit)
    }

    /// The lifeline when the menu bar icon goes missing. Opening the app again
    /// from Finder, Spotlight or Launchpad while it's already running lands here:
    /// force the icon back and pop the panel so there's immediate proof the app is
    /// alive. Without this, a hidden icon would strand the app running with no way
    /// in. (A cold launch can't happen while running, so this is the recovery path.)
    /// Reopens that Siri and Shortcuts send on their own are ignored.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if AppInfo.managedByOrbit {
            openManagedWorkspace()
            return false
        }
        let requester = ReopenRequestSupport.currentSender()
        guard ReopenRequestSupport.isPersonOpeningApp(requester) else {
            Self.menuBarLog.log("reopen ignored from \(ReopenRequestSupport.logName(requester), privacy: .public)")
            return false
        }
        if let window = supportIntroWindow ?? whatsNewWindow {
            sender.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return false
        }
        guard !flag else { return true }
        // A deliberate reopen with no windows showing is the user's recovery action.
        // Rebuild the menu bar item only when it is actually missing: the
        // pre-rebuild item has a settled frame, so iconIsOnScreen() is trustworthy
        // here (the not-ready-frame caveat below only applies to a freshly created
        // item), and a dropped icon reads off-screen/zero, so recovery still gets
        // its rebuild with fresh placement. A healthy icon is left alone: on
        // macOS 27 a rebuilt item's window can keep reporting the slot it was
        // born in (the far right of the status area) while the icon draws at the
        // user's arranged spot, and that mismatch strands the panel against the
        // screen edge and survives relaunches. An item the app took out of the
        // bar itself, for Dynamic Island or for metrics, is not missing either:
        // a rebuild would only hide it again, and Settings opens below.
        if statusController?.mainItemHiddenByChoice != true, !iconIsOnScreen() {
            statusController?.recreateStatusItem()
        }
        // Decide on the next run-loop turn: a freshly rebuilt status item has no
        // laid-out on-screen frame yet this turn, so iconIsOnScreen() would read a
        // not-ready frame and wrongly skip the panel. After layout: pop the panel
        // when the icon is genuinely on screen, else fall back to the Settings
        // window. Either way the user ALWAYS gets back in.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.iconIsOnScreen(), !self.popover.isShown {
                self.togglePopover()
            }
            if !self.popover.isShown {
                self.openSettingsWindow()
            }
        }
        return true
    }

    /// Whether the menu bar icon is actually visible on a screen, rather than
    /// present in the status bar but clipped or dropped by a crowded/notched menu
    /// bar (in which case the button still has a window, just not an on-screen one).
    private static let menuBarLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "yqutilities",
                                           category: "menubar")
    private static let updateLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "yqutilities",
                                          category: "update")

    private func iconIsOnScreen() -> Bool {
        // A hidden item is not on screen, whatever frame its window last had.
        guard statusController?.statusItem.isVisible == true,
              let frame = statusController?.statusItem.button?.window?.frame else { return false }
        // The band test, not mere intersection: an item macOS never places
        // keeps a full-size window at the main display's bottom-left origin,
        // which intersects that screen and read as "appeared" (#1394).
        return StatusItemPlacementSupport.isPlacedStatusFrame(frame, screenFrames: NSScreen.screens.map(\.frame))
    }

    private func iconIsSettling() -> Bool {
        StatusItemAnchorSupport.isSettlingStatusFrame(
            statusController?.statusItem.button?.window?.frame)
    }

    /// What the recovery saw, in the app's own log. Whether macOS gave the
    /// rebuilt item a place is invisible from the outside, so a report of an
    /// icon that never comes back has nothing to go on without this
    /// (issue #369). Read with:
    /// log show --last 1h --predicate 'category == "menubar"'
    private func logStatusItemPlacement(_ stage: String) {
        let window = statusController?.statusItem.button?.window
        let frame = window?.frame ?? .zero
        let placement = "\(Int(frame.origin.x)),\(Int(frame.origin.y)) \(Int(frame.width))x\(Int(frame.height))"
        let screens = NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" }
            .joined(separator: ",")
        let visible = statusController?.statusItem.isVisible ?? false
        let manager = Self.runningMenuBarManagerName() ?? "none"
        Self.menuBarLog.log("reshow \(stage, privacy: .public) window=\(window != nil) frame=\(placement, privacy: .public) visible=\(visible) screens=\(screens, privacy: .public) organizer=\(manager, privacy: .public)")
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func bindManagers() {
        KeepAwakeManager.shared.onSessionEnded = { reason in
            let strings = L10n.shared.s
            switch reason {
            case .timer:
                Notifier.post(title: strings.notifySessionEndedTitle, body: strings.notifySessionEndedBody)
            case .battery:
                Notifier.post(title: strings.notifyBatteryTitle, body: strings.notifyBatteryBody)
            default:
                break
            }
        }
    }

    // MARK: - Main panel

    private func setUpPopover() {
        // Application-defined (not .transient) so the panel stays open while the
        // user works in our own Settings window and sees changes live. Click
        // monitors below dismiss it when it would block that same Settings window.
        popover.behavior = .applicationDefined
        popover.animates = true
        // On macOS 26 and later the panel paints across the balloon, including
        // the arrow, while its controls stay inside the safe area. Older AppKit
        // versions misplace full-size content, so keep the inset layout and let
        // the popover draw its native material and corners there.
        popover.hasFullSizeContent = PanelSurface.popoverHostsFullSizeContent
        popover.delegate = self
        let host = NSHostingController(rootView: MenuPanelView())
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        AppAppearanceController.shared.follow(panel: popover)
    }

    /// Shown and not on its way out. A click on a panel that is fading out
    /// opens it again rather than being lost to the fade.
    private var popoverIsOpen: Bool {
        popover.isShown && !popoverIsClosing
    }

    private func togglePopover(anchor button: NSStatusBarButton? = nil,
                               anchorRect: NSRect? = nil) {
        if popoverIsOpen {
            closePopover(reason: .statusItem)
            return
        }
        showPopover(anchor: button, anchorRect: anchorRect)
    }

    private func toggleMainPopover() {
        if NotchSupport.routesAppPanel(), NotchService.shared.acceptsSystemFeedback {
            NotchService.shared.openAppPanel(toggle: true)
            return
        }

        let focus = MenuPanelFocus.shared
        let fromReading = focus.activeMetric != nil
        activeMetricReading = nil
        let open = popoverIsOpen
        if fromReading || !open { focus.showNormalPanel() }

        guard open && fromReading else {
            togglePopover(anchorRect: statusController?.mainItemAnchorRect())
            return
        }

        // Let the reading collapse before moving the still-open panel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self, self.popover.isShown, MenuPanelFocus.shared.activeMetric == nil else { return }
            self.reanchorMainPopover()
        }
    }

    /// Moves an open panel from a reading to the main status icon without
    /// closing it, so the main menu and a reading chain both ways.
    private func reanchorMainPopover() {
        guard popover.isShown, let button = statusController?.button else { return }
        reanchorMetricPopover(to: nil, anchoredTo: button,
                              anchorRect: statusController?.mainItemAnchorRect() ?? button.bounds)
    }

    func isOverStatusItem(_ point: NSPoint) -> Bool {
        statusController?.containsStatusItem(at: point) == true
    }

    private func showMetricPanel(for metric: MenuBarMetric,
                                 anchoredTo button: NSStatusBarButton,
                                 anchorRect: NSRect) {
        let detail = metric.detailKind
        if NotchSupport.routesAppPanel(), NotchService.shared.acceptsSystemFeedback,
           NotchSupport.modules().contains(.system) {
            NotchService.shared.showMetric(detail, fromMenuBar: metric)
            return
        }
        let alreadyOpen = popoverIsOpen
        if alreadyOpen, activeMetricReading == metric, MenuPanelFocus.shared.activeMetric == detail {
            activeMetricReading = nil
            metricAnchorSwitchSerial &+= 1
            MenuPanelFocus.shared.clearMetricFocus()
            closePopover(animated: false, reason: .statusItem)
            return
        }
        activeMetricReading = metric
        MenuPanelFocus.shared.focus(detail)
        if alreadyOpen {
            scheduleMetricAnchorSwitch(to: detail, anchoredTo: button, anchorRect: anchorRect)
        } else {
            showPopover(anchor: button, anchorRect: anchorRect)
        }
    }

    private func scheduleMetricAnchorSwitch(to detailKind: MetricDetailKind,
                                            anchoredTo button: NSStatusBarButton,
                                            anchorRect: NSRect) {
        metricAnchorSwitchSerial &+= 1
        let serial = metricAnchorSwitchSerial
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self, weak button] in
            guard let self,
                  let button,
                  self.popover.isShown,
                  self.metricAnchorSwitchSerial == serial,
                  MenuPanelFocus.shared.activeMetric == detailKind else { return }
            self.reanchorMetricPopover(to: detailKind, anchoredTo: button, anchorRect: anchorRect)
        }
    }

    // A nil detail switches back to the main button. Only a reading
    // needs the second, forced presentation when AppKit misses the target.
    private func reanchorMetricPopover(to detailKind: MetricDetailKind?,
                                       anchoredTo button: NSStatusBarButton,
                                       anchorRect: NSRect) {
        guard popover.isShown else {
            guard let detailKind else { return }
            MenuPanelFocus.shared.focus(detailKind)
            showPopover(anchor: button, anchorRect: anchorRect, animate: false, activate: false)
            return
        }
        popoverIsSwitchingAnchor = true
        if detailKind != nil { MenuPanelFocus.shared.setSwitchingMetricAnchor(true) }
        let expected = detailKind == nil ? nil : statusButtonMidX(button, in: anchorRect)
        PanelInteractionState.shared.anchorScreen = statusScreen(for: button)
        popover.animates = false
        popover.show(relativeTo: anchorRect, of: button, preferredEdge: .minY)
        MenuPanelFocus.shared.setPopoverVisible(popover.isShown)
        popover.animates = true
        if popover.isShown && !popoverIsFadingOut {
            popoverCloseReason = nil
            popoverIsClosing = false
            popoverCloseIsAppRequested = false
        }
        popover.contentViewController?.view.window?.makeKey()
        if let window = popover.contentViewController?.view.window {
            configurePopoverWindow(window)
            let target = resolvePanelAnchor(for: button, anchorRect: anchorRect, window: window)
            beginPopoverDriftCorrection(window: window, anchor: target)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self, weak button] in
            guard let self else {
                if detailKind != nil { MenuPanelFocus.shared.setSwitchingMetricAnchor(false) }
                return
            }
            if let detailKind, let button, self.popover.isShown, self.metricAnchorSwitchSerial > 0,
               MenuPanelFocus.shared.activeMetric == detailKind {
                let target = self.popoverAnchor?.midX ?? expected
                let actual = self.popover.contentViewController?.view.window?.frame.midX
                let aligned = target.flatMap { x in actual.map { abs($0 - x) <= 34 } } ?? false
                if !aligned {
                    self.switchMetricPopover(to: detailKind, anchoredTo: button, anchorRect: anchorRect)
                    return
                }
            }
            self.popoverIsSwitchingAnchor = false
            if detailKind != nil { MenuPanelFocus.shared.setSwitchingMetricAnchor(false) }
            if !self.popover.isShown {
                self.statusController.setMicBadgeHeld(false)
                self.releasePanelResources()
                self.endPanelActivationTracking()
            }
        }
    }

    private func statusButtonMidX(_ button: NSStatusBarButton, in rect: NSRect? = nil) -> CGFloat? {
        guard let window = button.window else { return nil }
        return window.convertToScreen(button.convert(rect ?? button.bounds, to: nil)).midX
    }

    /// Where the user last physically clicked a status button, captured at
    /// action time. The deferred metric re-shows fire up to ~0.2s after the
    /// click, and re-reading the pointer there would chase a flicked-away
    /// cursor; the captured point is immune to that. Accessibility presses
    /// (no mouse event) capture nothing, so they never "correct" toward a
    /// pointer parked anywhere on screen.
    private var lastStatusClick: (point: NSPoint, at: Date)?
    private var popoverAnchor: PanelAnchor?
    private var lastGoodPanelAnchor: PanelAnchor?
    private var popoverDriftObservers: [NSObjectProtocol] = []
    private var popoverPositioningPanel: NSPanel?

    /// How long a captured click still counts as "where the icon is".
    private static let statusClickFreshness: TimeInterval = 0.5

    /// The spot an open panel holds: the horizontal middle and the top edge it
    /// must keep across content resizes, plus the screen the menu bar icon was
    /// on. The screen travels with the anchor instead of being read back from
    /// the panel's window, because a window already flung to a corner can
    /// report a different display and would then be clamped against that one.
    private struct PanelAnchor {
        /// The opening popover window's horizontal center, used while direct
        /// frame correction is still responsible for placement.
        let midX: CGFloat
        /// The opening arrow's screen-space tip, used once the popover hangs
        /// from a stable positioning view. With a trustworthy status frame this
        /// is the status button's center, while `midX` is the already-placed
        /// window's center; AppKit's horizontal edge clamp can make them differ.
        /// Fallback anchors know only one x coordinate and use it for both.
        let tipX: CGFloat
        let top: CGFloat
        let screen: NSScreen?
        /// False when it came from a fallback, so a guess never becomes the
        /// remembered good anchor for the rest of the session.
        let trusted: Bool
        /// True when the anchor is known to beat the status item's frame from
        /// the moment the panel opens, because a physical click landed clearly
        /// outside that frame. Otherwise the anchor waits: while the frame
        /// still describes a spot in the menu bar the system places the panel
        /// better than any remembered point can, following the icon as the bar
        /// shuffles items around it.
        let overridesSoundFrame: Bool
        /// The button the anchor was taken from, so "does the frame still
        /// describe the bar?" asks the item the panel is actually hanging off
        /// (a metric item, not necessarily the main icon).
        weak var button: NSStatusBarButton?
    }

    private func captureStatusClick() {
        guard let event = NSApp.currentEvent,
              Self.statusClickEventTypes.contains(event.type),
              (0...Self.statusClickFreshness).contains(ProcessInfo.processInfo.systemUptime - event.timestamp)
        else {
            lastStatusClick = nil
            return
        }
        lastStatusClick = (NSEvent.mouseLocation, Date())
    }

    private var freshStatusClick: NSPoint? {
        guard let click = lastStatusClick,
              (0...Self.statusClickFreshness).contains(Date().timeIntervalSince(click.at)) else { return nil }
        return click.point
    }

    /// The on-screen midX the open panel must center on, or nil when the
    /// button's reported frame can be trusted. A fresh physical click landing
    /// clearly outside the frame the button claims to occupy is the macOS 27
    /// stale-frame mismatch (see StatusItemAnchorSupport): the click marks
    /// where the icon is actually drawn, so the panel centers there. The
    /// positioning rect cannot express this (AppKit intersects it with the
    /// button's bounds), so the correction moves the popover's window instead.
    private func correctedPopoverMidX(for button: NSStatusBarButton, in rect: NSRect?, on screen: NSScreen?) -> CGFloat? {
        guard let click = freshStatusClick else { return nil }

        // A local hit identifies the reading within a wide button. Only use
        // the whole button's hit tolerance when we cannot locate that span.
        guard let rect, let screen,
              let local = statusController.localPoint(click, on: screen, in: button),
              let reported = statusButtonMidX(button, in: rect) else {
            guard let center = statusButtonMidX(button) else { return nil }
            let drift = StatusItemAnchorSupport.anchorDriftX(
                clickX: click.x, reportedMidX: center, buttonWidth: button.bounds.width
            )
            return drift == nil ? nil : click.x
        }

        let center = click.x + rect.midX - local.x
        return abs(center - reported) > 1 ? center : nil
    }

    private static let statusClickEventTypes: Set<NSEvent.EventType> = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
    ]

    /// The screen the menu bar icon lives on, for the panel's height cap and
    /// for clamping it once it is open.
    private func statusScreen(for button: NSStatusBarButton) -> NSScreen? {
        // Replicated bars can disagree with the window, even for vertically
        // stacked screens. Resolve both coordinates against one display list.
        let click = freshStatusClick
        let screens = NSScreen.screens
        let clicked = click.flatMap { point in
            screens.first { NSMouseInRect(point, $0.frame, false) }
        }
        if let clicked { return clicked }

        guard let window = button.window else { return NSScreen.withMenuBar }
        let frame = window.frame
        // A hidden bar may park its window entirely outside the desktop.
        return screens.first { $0.frame.intersects(frame) } ?? window.screen ?? NSScreen.withMenuBar
    }

    /// Whether the item the panel hangs off still reports a frame that sits in
    /// a menu bar. While it does, the system's own placement wins and the
    /// remembered anchor stays out of the way; once it stops (a bar that hides
    /// itself parks the window out of the visible area) the anchor takes over.
    private func frameStillDescribesMenuBar(_ anchor: PanelAnchor) -> Bool {
        guard let frame = anchor.button?.window?.frame,
              let screen = anchor.screen, screen.isStillAttached else { return false }
        return StatusItemAnchorSupport.isTrustworthyStatusFrame(frame, screenFrames: [screen.frame])
    }

    private func statusFrameNeedsAnchorOverride(_ anchor: PanelAnchor) -> Bool {
        anchor.overridesSoundFrame || !frameStillDescribesMenuBar(anchor)
    }

    /// The spot the panel must hold while it is open, decided at the moment it
    /// opens: the user has just clicked the icon, so the menu bar is up and its
    /// frame is at its most trustworthy. Everything after that (a bar that
    /// slides away, a status item stranded at the slot it was born in) is read
    /// from a frame that no longer describes where the icon is.
    private func resolvePanelAnchor(for button: NSStatusBarButton,
                                    anchorRect: NSRect? = nil,
                                    window: NSWindow) -> PanelAnchor {
        let screen = statusScreen(for: button)
        let slot = button.window?.frame
        let correction = correctedPopoverMidX(for: button, in: anchorRect, on: screen)
        func pinned(x: CGFloat, top: CGFloat, tip: CGFloat? = nil, trusted: Bool = true) -> PanelAnchor {
            PanelAnchor(midX: x, tipX: tip ?? x, top: top, screen: screen, trusted: trusted,
                        overridesSoundFrame: true, button: button)
        }
        if let screen, let slot,
           StatusItemAnchorSupport.isTrustworthyStatusFrame(slot, screenFrames: [screen.frame]) {
            if let correction { return pinned(x: correction, top: window.frame.maxY) }
            let center = window.frame.midX
            let tip = statusButtonMidX(button, in: anchorRect) ?? center
            return PanelAnchor(midX: center, tipX: tip, top: window.frame.maxY, screen: screen,
                               trusted: true, overridesSoundFrame: false, button: button)
        }
        if let click = freshStatusClick, let screen, NSMouseInRect(click, screen.frame, false) {
            return pinned(x: correction ?? click.x, top: screen.visibleFrame.maxY)
        }
        if let saved = lastGoodPanelAnchor, let display = saved.screen,
           display.isStillAttached, display.displayID == screen?.displayID {
            return pinned(x: saved.midX, top: saved.top, tip: saved.tipX)
        }
        lastGoodPanelAnchor = nil
        let area = screen?.visibleFrame ?? window.frame
        return pinned(x: area.maxX, top: area.maxY, trusted: false)
    }

    /// Keeps the popover at the opening anchor when its status item stops being
    /// trustworthy. Ordinary menu-bar movement remains AppKit's responsibility;
    /// an untrustworthy frame instead gets a stable screen-space positioning
    /// view so both the window and its arrow survive later geometry changes.
    private func beginPopoverDriftCorrection(window: NSWindow, anchor: PanelAnchor) {
        endPopoverDriftCorrection()
        armPopoverDriftCorrection(window: window, anchor: anchor)
    }

    /// Re-arms drift correction after AppKit re-shows the popover against our
    /// stable positioning view. Keeping the panel out of the ordinary teardown
    /// prevents `popoverDidClose` from closing the new anchor mid-switch.
    private func beginPopoverDriftCorrection(window: NSWindow,
                                             anchor: PanelAnchor,
                                             preserving positioningPanel: NSPanel) {
        endPopoverDriftCorrection(preserving: positioningPanel)
        popoverPositioningPanel = positioningPanel
        positioningPanel.orderFrontRegardless()
        armPopoverDriftCorrection(window: window, anchor: anchor)
    }

    private func armPopoverDriftCorrection(window: NSWindow, anchor: PanelAnchor) {
        popoverAnchor = anchor
        if anchor.trusted { lastGoodPanelAnchor = anchor }
        PanelInteractionState.shared.anchorScreen = anchor.screen
        if popoverPositioningPanel == nil {
            applyPopoverDriftFrame(window)
        } else {
            useStablePopoverPositioningViewIfNeeded(window)
        }
        popoverLastFrame = window.frame
        popoverLastWindowNumber = window.windowNumber

        // AppKit may park the item during a resize. Check again after
        // layout, but never apply a queued correction to a new window.
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            let observer = center.addObserver(forName: name, object: window, queue: .main) {
                [weak self, weak window] change in
                guard let self, let window else { return }
                self.popoverLastFrame = window.frame
                let resized = change.name == NSWindow.didResizeNotification
                let pinned = self.popoverPositioningPanel != nil
                if pinned || resized {
                    let handled = self.useStablePopoverPositioningViewIfNeeded(window)
                    if pinned || handled { return }
                }
                self.applyPopoverDriftFrame(window)
                if resized {
                    DispatchQueue.main.async { [weak self, weak window] in
                        guard let self, let window, self.popover.isShown,
                              self.popover.contentViewController?.view.window === window else { return }
                        self.useStablePopoverPositioningViewIfNeeded(window)
                    }
                }
            }
            popoverDriftObservers.append(observer)
        }
    }

    private func applyPopoverDriftFrame(_ window: NSWindow) {
        guard let anchor = popoverAnchor,
              // A healthy bar places the panel better than the anchor can, and
              // keeps it under an icon that shifts as items come and go, so the
              // anchor stays dormant until that frame stops meaning anything.
              statusFrameNeedsAnchorOverride(anchor),
              let visible = anchorVisibleFrame(anchor, window: window) else { return }
        let frame = window.frame
        let target = StatusItemAnchorSupport.pinnedPanelFrame(size: frame.size,
                                                              anchorMidX: anchor.midX,
                                                              anchorTop: anchor.top,
                                                              visibleFrame: visible)
        // The 2pt tolerance breaks the loop with our own setFrame's didMove.
        guard abs(frame.midX - target.midX) > 2 || abs(frame.maxY - target.maxY) > 2 else { return }
        window.setFrame(target, display: true)
    }

    /// An untrustworthy status-item frame leaves AppKit pointing the arrow at a
    /// parked positioning view. Replace it with a transparent screen-space view
    /// at the opening arrow location, and keep that view current as the popover
    /// or display geometry changes.
    @discardableResult
    private func useStablePopoverPositioningViewIfNeeded(_ window: NSWindow) -> Bool {
        guard let anchor = popoverAnchor,
              popoverPositioningPanel != nil
                || statusFrameNeedsAnchorOverride(anchor),
              let visibleFrame = anchorVisibleFrame(anchor, window: window) else { return false }
        let targetFrame = StatusItemAnchorSupport.pinnedPanelFrame(size: window.frame.size,
                                                                  anchorMidX: anchor.midX,
                                                                  anchorTop: anchor.top,
                                                                  visibleFrame: visibleFrame)
        let tipX = min(max(anchor.tipX, visibleFrame.minX), visibleFrame.maxX)
        let anchorRect = CGRect(x: tipX - 0.5, y: targetFrame.maxY, width: 1, height: 1)
        if let panel = popoverPositioningPanel {
            if abs(panel.frame.minX - anchorRect.minX) > 0.5
                || abs(panel.frame.minY - anchorRect.minY) > 0.5 {
                panel.setFrame(anchorRect, display: false)
            }
            return true
        }
        let panel = makePositioningPanel(at: anchorRect, level: window.level)
        let positioningView = NSView(frame: CGRect(origin: .zero, size: anchorRect.size))
        panel.contentView = positioningView
        popoverPositioningPanel = panel
        panel.orderFrontRegardless()
        return transferPopover(to: positioningView, panel: panel, keeping: anchor)
    }

    private func transferPopover(to positioningView: NSView, panel: NSPanel, keeping anchor: PanelAnchor) -> Bool {
        popoverIsSwitchingAnchor = true
        MenuPanelFocus.shared.setSwitchingMetricAnchor(true)
        popover.animates = false
        popover.show(relativeTo: positioningView.bounds,
                     of: positioningView,
                     preferredEdge: .minY)
        MenuPanelFocus.shared.setPopoverVisible(popover.isShown)
        popover.animates = true
        guard popover.isShown, let popoverWindow = popover.contentViewController?.view.window else {
            endPopoverDriftCorrection()
            panel.close()
            removePopoverDismissMonitor()
            endPositioningTransfer()
            return false
        }
        if !popoverIsFadingOut {
            popoverIsClosing = false
            popoverCloseIsAppRequested = false
            popoverCloseReason = nil
        }
        configurePopoverWindow(popoverWindow)
        popoverWindow.makeKey()
        beginPopoverDriftCorrection(window: popoverWindow,
                                    anchor: anchor,
                                    preserving: panel)
        installPopoverDismissMonitor()
        DispatchQueue.main.async { [weak self] in
            self?.popoverIsSwitchingAnchor = false
            MenuPanelFocus.shared.setSwitchingMetricAnchor(false)
        }
        return true
    }

    private func endPositioningTransfer() {
        popoverIsSwitchingAnchor = false
        MenuPanelFocus.shared.setSwitchingMetricAnchor(false)
        guard !popover.isShown else { return }
        statusController.setMicBadgeHeld(false)
        releasePanelResources()
        endPanelActivationTracking()
    }

    private func makePositioningPanel(at rect: NSRect, level: NSWindow.Level) -> NSPanel {
        let panel = OverlayPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    /// The usable area the panel is clamped to. Prefers the anchor's own screen
    /// and only falls back when that display has since been unplugged.
    private func anchorVisibleFrame(_ anchor: PanelAnchor, window: NSWindow) -> CGRect? {
        if let screen = anchor.screen, screen.isStillAttached {
            return screen.visibleFrame
        }
        return (window.screen ?? NSScreen.withMenuBar)?.visibleFrame
    }

    private func endPopoverDriftCorrection(preserving positioningPanel: NSPanel? = nil) {
        popoverDriftObservers.forEach { NotificationCenter.default.removeObserver($0) }
        popoverDriftObservers.removeAll()
        if popoverPositioningPanel !== positioningPanel {
            popoverPositioningPanel?.close()
        }
        popoverPositioningPanel = nil
        popoverAnchor = nil
        // Nothing is measuring itself against a screen with the panel closed,
        // and holding one keeps a display object alive for no reason.
        PanelInteractionState.shared.anchorScreen = nil
    }

    private func configurePopoverWindow(_ window: NSWindow) {
        // Keep the panel alive next to fullscreen apps and on any Space —
        // without this it blinks shut when another display is fullscreen.
        window.collectionBehavior.insert([.fullScreenAuxiliary, .canJoinAllSpaces])
        if let panel = window as? NSPanel {
            panel.hidesOnDeactivate = false
        }
    }

    private func switchMetricPopover(to detailKind: MetricDetailKind,
                                     anchoredTo button: NSStatusBarButton,
                                     anchorRect: NSRect) {
        popoverIsSwitchingAnchor = true
        MenuPanelFocus.shared.setSwitchingMetricAnchor(true)
        removePopoverDismissMonitor()
        popoverCloseIsAppRequested = true
        popoverIsClosing = true
        closePopoverWithoutAnimation()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self, weak button] in
            guard let self else {
                MenuPanelFocus.shared.setSwitchingMetricAnchor(false)
                return
            }
            func finishSwitch() {
                self.popoverIsSwitchingAnchor = false
                MenuPanelFocus.shared.setSwitchingMetricAnchor(false)
            }

            if let button {
                MenuPanelFocus.shared.focus(detailKind)
                self.showPopover(anchor: button, anchorRect: anchorRect, animate: false, activate: false)
                // Keep the hold through the presentation callbacks.
                DispatchQueue.main.async { finishSwitch() }
                return
            }

            finishSwitch()
            guard !self.popover.isShown else { return }
            self.statusController.setMicBadgeHeld(false)
            self.endPanelActivationTracking()
        }
    }

    private func showPopover(anchor button: NSStatusBarButton? = nil,
                             anchorRect: NSRect? = nil,
                             animate: Bool = true,
                             activate: Bool = true,
                             restoring savedAnchor: PanelAnchor? = nil) {
        let nested = popoverIsReopening
        let interrupted = popover.isShown ? popoverIsFadingOut : popoverIsClosing
        let resuming = nested || interrupted
        let reason = popoverCloseReason

        func settleClose(finishFade: Bool) {
            popoverIsReopening = resuming
            defer { popoverIsReopening = nested }
            if finishFade {
                finishPopoverFadeOut()
                guard popoverIsClosing, !popover.isShown, !popoverIsFadingOut else { return }
                Self.menuBarLog.log("panel open completed a close that never finished")
            }
            finishPopoverClose(recoverForeignClose: false)
        }
        settleClose(finishFade: true)
        defer {
            if interrupted && !nested && !popover.isShown {
                statusController.setMicBadgeHeld(false)
                releasePanelResources()
                returnActivation(to: endPanelActivationTracking(), after: reason)
            }
        }
        guard !popover.isShown, !popoverIsClosing, let source = button ?? statusController.button else { return }

        func present() -> (start: TimeInterval, duration: TimeInterval) {
            PanelInteractionState.shared.anchorScreen = savedAnchor?.screen ?? statusScreen(for: source)
            statusController.setMicBadgeHeld(true)
            if !animate { popover.animates = false }
            MenuPanelFocus.shared.setPopoverVisible(true)
            let start = ProcessInfo.processInfo.systemUptime
            popover.show(relativeTo: anchorRect ?? source.bounds, of: source, preferredEdge: .minY)
            let duration = ProcessInfo.processInfo.systemUptime - start
            MenuPanelFocus.shared.setPopoverVisible(popover.isShown)
            if !animate { popover.animates = true }
            return (start, duration)
        }
        let timing = present()
        if popover.isShown, let window = popover.contentViewController?.view.window {
            configurePopoverWindow(window)
            window.contentView?.layoutSubtreeIfNeeded()
            window.makeKey()
            popoverIsClosing = false
            popoverCloseIsAppRequested = false
            popoverCloseReason = nil
        } else {
            statusController.setMicBadgeHeld(false)
        }
        if activate {
            if !resuming || panelActivationObservers.isEmpty { beginPanelActivationTracking() }
            if isOnFullScreenSpace(statusScreen(for: source)) {
                Self.menuBarLog.log("panel opened on a full-screen Space; activation skipped")
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        // Activation can synchronously close or replace the panel.
        if popover.isShown {
            if let current = popover.contentViewController?.view.window {
                let target = savedAnchor ?? resolvePanelAnchor(for: source, anchorRect: anchorRect, window: current)
                beginPopoverDriftCorrection(window: current, anchor: target)
                beginPanelPresentationWatch(window: current, startedAt: timing.start, showDuration: timing.duration)
            }
            installPopoverDismissMonitor()
        } else if popoverIsClosing {
            settleClose(finishFade: false)
        } else {
            statusController.setMicBadgeHeld(false)
            endPopoverDriftCorrection()
            if !resuming { endPanelActivationTracking() }
        }
    }

    private func installPopoverDismissMonitor() {
        removePopoverDismissMonitor()
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        popoverDismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] event in
            self?.handlePanelPress(event, local: false)
        }
        popoverLocalDismissMonitor = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
            self?.handlePanelPress(event, local: true)
            return event
        }
        popoverKeyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handlePopoverKeyDown(event)
        }
    }

    private func handlePanelPress(_ event: NSEvent, local: Bool) {
        guard popover.isShown else { return }
        let location: NSPoint
        if local {
            // Settings and the panel may stay open side by side.
            guard shouldDismissPopover(forLocalEvent: event) else { return }
            location = NSEvent.mouseLocation
        } else {
            guard !PanelInteractionState.shared.preventsPopoverDismissal else { return }
            location = NSEvent.mouseLocation
            guard !statusController.containsStatusItem(at: location) else { return }
            // Global monitors also receive copies of activation clicks.
            let panel = popover.contentViewController?.view.window
            guard !StatusItemAnchorSupport.isPanelSelfClick(eventWindowNumber: event.windowNumber,
                                                            panelWindowNumber: panel?.windowNumber) else { return }
        }
        logPanelDismissal(source: local ? "settings-overlap" : "outside", event: event, location: location)
        closePopover(reason: .outsideClick)
    }

    // MARK: - Presentation timings

    /// Observation starts after `show()` and initial layout; an update is not
    /// a rendering-completion signal, and resizes during `show()` are excluded.
    private struct PanelPresentation {
        let serial: Int
        let startedAt: TimeInterval
        let showDuration: TimeInterval
        let openingHeight: CGFloat
        let switchingAnchor: Bool
        var firstUpdate: TimeInterval?
        var resizes = 0
        var finalHeight: CGFloat

        mutating func record(_ name: Notification.Name, height: CGFloat) {
            switch name {
            case NSWindow.didResizeNotification:
                finalHeight = height
                resizes += 1
            case NSWindow.didUpdateNotification where firstUpdate == nil:
                firstUpdate = ProcessInfo.processInfo.systemUptime - startedAt
            default:
                break
            }
        }
    }

    private func beginPanelPresentationWatch(window: NSWindow, startedAt: TimeInterval,
                                             showDuration: TimeInterval) {
        logPanelPresentation()
        panelPresentationSerial &+= 1
        let serial = panelPresentationSerial
        let height = window.frame.height
        panelPresentation = PanelPresentation(serial: serial, startedAt: startedAt, showDuration: showDuration,
                                              openingHeight: height, switchingAnchor: popoverIsSwitchingAnchor,
                                              finalHeight: height)
        let names = [NSWindow.didUpdateNotification, NSWindow.didResizeNotification]
        let observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                [weak self, weak window] event in
                guard let self, let window, self.panelPresentation?.serial == serial else { return }
                self.panelPresentation?.record(event.name, height: window.frame.height)
            }
        }
        panelPresentationObservers.append(contentsOf: observers)
        // Long enough to cover AppKit's own show animation, then logged once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.panelPresentation?.serial == serial else { return }
            self.logPanelPresentation()
        }
    }

    private func logPanelPresentation() {
        guard let watch = panelPresentation else { return }
        let firstUpdate = watch.firstUpdate.map { Self.milliseconds($0) } ?? "none"
        Self.menuBarLog.log("panel open show=\(Self.milliseconds(watch.showDuration), privacy: .public) firstUpdate=\(firstUpdate, privacy: .public) postShowHeight=\(Int(watch.openingHeight))->\(Int(watch.finalHeight)) postShowResizes=\(watch.resizes) switching=\(watch.switchingAnchor)")
        endPanelPresentationWatch()
    }

    private func endPanelPresentationWatch() {
        panelPresentationObservers.forEach(NotificationCenter.default.removeObserver)
        panelPresentationObservers.removeAll()
        panelPresentation = nil
    }

    private static func milliseconds(_ interval: TimeInterval) -> String {
        // Log numbers read the same on every machine, whatever the decimal mark.
        String(format: "%.1fms", locale: Locale(identifier: "en_US_POSIX"), interval * 1000)
    }

    private func removePopoverDismissMonitor() {
        let monitors = [popoverDismissMonitor, popoverLocalDismissMonitor, popoverKeyboardMonitor]
        for case let monitor? in monitors { NSEvent.removeMonitor(monitor) }
        popoverDismissMonitor = nil
        popoverLocalDismissMonitor = nil
        popoverKeyboardMonitor = nil
    }

    /// An outside dismissal inside the panel's frame helps diagnose click-through.
    private func logPanelDismissal(source: String, event: NSEvent?, location: NSPoint) {
        let window = popover.contentViewController?.view.window
        let frame = window?.frame ?? .zero
        let inside = window != nil && frame.contains(location)
        let point = "\(Int(location.x)),\(Int(location.y))"
        let box = "\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
        Self.menuBarLog.log("panel dismiss \(source, privacy: .public) inside=\(inside) point=\(point, privacy: .public) frame=\(box, privacy: .public) eventWindow=\(event?.windowNumber ?? 0) panelWindow=\(window?.windowNumber ?? 0)")
    }

    private func shouldDismissPopover(forLocalEvent event: NSEvent) -> Bool {
        guard !PanelInteractionState.shared.preventsPopoverDismissal else { return false }
        guard let settingsWindow,
              event.windowNumber == settingsWindow.windowNumber && event.windowNumber > 0,
              let popoverFrame = popover.contentViewController?.view.window?.frame else {
            return false
        }
        return settingsWindow.frame.intersects(popoverFrame)
    }

    private func handlePopoverKeyDown(_ event: NSEvent) -> NSEvent? {
        guard popover.isShown, let window = popover.contentViewController?.view.window else { return event }
        let deliveredToPanel = event.window === window
        switch event.keyCode {
        case UInt16(kVK_Escape):
            guard deliveredToPanel, (window.firstResponder as? NSTextView)?.hasMarkedText() != true
            else { return event }
            closePopover(reason: .escape)
        default:
            guard PanelInteractionState.shared.viewKeepsPopoverOpen, isPlainPopoverHoldKey(event),
                  !isTextEditingActive(in: window), NSApp.keyWindow === window || deliveredToPanel
            else { return event }
            window.firstResponder?.keyDown(with: event)
        }
        return nil
    }

    private func isPlainPopoverHoldKey(_ event: NSEvent) -> Bool {
        let blockedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        guard event.modifierFlags.intersection(blockedModifiers).isEmpty else { return false }
        return event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76
    }

    private func isTextEditingActive(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if responder is NSTextView || responder is NSTextField {
            return true
        }
        guard let fieldEditor = window.fieldEditor(false, for: nil) else { return false }
        return responder === fieldEditor
    }

    @objc private func appBecameActive() {
        // Coming back to the app is a good moment to surface a fresh release.
        // (Menu bar icon recovery happens on a deliberate reopen, not here: this
        // fires on every activation, so rebuilding here would cause churn/flicker.)
        UpdateService.shared.checkIfStale()
        restoreAfterAppUpdateHandoff()
        if settingsWindow?.isVisible == true {
            NotificationCenter.default.post(name: LaunchAtLoginSupport.settingsRefreshRequested, object: nil)
        }
    }

    /// Some updates finish in another app. With no Dock icon there is no way
    /// back to the window that sent the person there, so returning brings it
    /// forward again, on the same page, while the list reads the truth again.
    private func restoreAfterAppUpdateHandoff() {
        guard AppFeature.appUpdates.isAvailable else { return }
        let service = AppUpdatesService.shared
        service.applicationBecameActive()
        // Only a window still on screen is brought back. A Settings window the
        // person closed themselves stays closed.
        guard service.consumeUpdateHandoffReturn(),
              settingsWindow?.isVisible == true else { return }
        openSettingsWindow()
    }

    /// Callers other than the dismissal paths are panel actions, so `reason`
    /// defaults to one that leaves activation alone.
    func closePopover(animated: Bool = true, after delay: TimeInterval = 0,
                      preservingNotch: Bool = false, reason: PanelCloseReason = .action,
                      completion: (() -> Void)? = nil) {
        if !preservingNotch, NotchSupport.isEnabled() { NotchService.shared.collapse() }
        if delay <= 0 {
            closePopoverNow(animated: animated, reason: reason, completion: completion)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.closePopoverNow(animated: animated, reason: reason, completion: completion)
        }
    }

    private func closePopoverNow(animated: Bool, reason: PanelCloseReason,
                                 completion: (() -> Void)?) {
        guard popover.isShown else { completion?(); return }
        if let completion { popoverCloseCompletions.append(completion) }
        popoverCloseIsAppRequested = true
        // Once another action takes over, further dismissals cannot
        // restore the previous app.
        if popoverCloseReason?.dismissesWithoutTakeover ?? true { popoverCloseReason = reason }
        guard !popoverIsClosing else { return }
        popoverIsClosing = true
        guard animated, let window = popover.contentViewController?.view.window else {
            closePopoverWithoutAnimation()
            return
        }
        fadeOutPopover(window)
    }

    /// AppKit's animated close keeps the popover on screen for about half a
    /// second after it has faded (measured on macOS 15 and 27), and the panel
    /// cannot be shown again until then, so a click on the icon in that time
    /// did nothing. The panel fades itself out and then closes at once.
    private func fadeOutPopover(_ window: NSWindow) {
        popoverCloseFadeSerial &+= 1
        let serial = popoverCloseFadeSerial
        popoverIsFadingOut = true
        fadingPopoverWindow = window
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard let self, self.popoverCloseFadeSerial == serial else { return }
            self.finishPopoverFadeOut()
        }
    }

    private func finishPopoverFadeOut() {
        guard popoverIsFadingOut else { return }
        popoverIsFadingOut = false
        popoverCloseFadeSerial &+= 1
        let window = fadingPopoverWindow ?? popover.contentViewController?.view.window
        fadingPopoverWindow = nil
        closePopoverWithoutAnimation()
        // The popover may present from the same window next time. A direct
        // set also stops a fade AppKit is still stepping, as when a click
        // reopens the panel mid-fade; a zero-length animation does not.
        if let window {
            window.alphaValue = 1
            window.ignoresMouseEvents = false
        }
    }

    private func closePopoverWithoutAnimation() {
        popover.animates = false
        popover.close()
        popover.animates = true
    }

    private func runPopoverCloseCompletions() {
        let completions = popoverCloseCompletions
        popoverCloseCompletions.removeAll()
        completions.forEach { $0() }
    }

    // The SwiftUI panel reports which monitor sections are actually visible; the
    // popover callback only handles update freshness.
    func popoverWillShow(_ notification: Notification) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .menuPanelWillShow, object: nil)
        }
        SystemMonitor.shared.suppressGPUReadsForTransientUI()
        if !popoverIsSwitchingAnchor {
            UpdateService.shared.checkIfStale()
        }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        if popoverCloseIsAppRequested { return true }
        // A status-item click is how the panel switches readings. AppKit can
        // ask to close first, which would turn the switch into a close and
        // make the person click twice. The accessibility frame covers macOS
        // 27's stale status-item window frame.
        let eventType = NSApp.currentEvent?.type
        if eventType == .leftMouseDown || eventType == .leftMouseUp,
           statusController?.containsStatusItem(at: NSEvent.mouseLocation) == true {
            return false
        }
        return !PanelInteractionState.shared.preventsPopoverDismissal
    }

    func popoverWillClose(_ notification: Notification) {
        popoverIsClosing = true
    }

    func popoverDidClose(_ notification: Notification) {
        // A recovered close can still report back after the next presentation.
        guard popoverIsClosing, !popover.isShown else { return }
        finishPopoverClose()
    }

    private func finishPopoverClose(recoverForeignClose: Bool = true) {
        logPanelPresentation()
        if !popover.isShown { MenuPanelFocus.shared.setPopoverVisible(false) }
        let recovery = recoverForeignClose ? anchorAfterForeignClose() : nil
        if recovery != nil {
            popoverIsSwitchingAnchor = true
            MenuPanelFocus.shared.setSwitchingMetricAnchor(true)
        }
        if !popoverIsSwitchingAnchor {
            if !popover.isShown { statusController.setMicBadgeHeld(false) }
            if !popoverIsReopening {
                activeMetricReading = nil
                releasePanelResources()
            }
        }

        removePopoverDismissMonitor()
        endPopoverDriftCorrection()
        let interaction = PanelInteractionState.shared
        interaction.viewKeepsPopoverOpen = false
        interaction.isPresentingPopoverModal = false
        popoverIsClosing = false
        popoverCloseIsAppRequested = false
        let reason = popoverCloseReason
        popoverCloseReason = nil

        // Capture the handoff before calling user actions. They may
        // immediately start a different presentation.
        let continuing = popoverIsSwitchingAnchor || popoverIsReopening
        let source = continuing ? nil : endPanelActivationTracking()
        runPopoverCloseCompletions()
        if let recovery {
            reopenPanelAfterForeignClose(anchor: recovery)
            return
        }
        returnActivation(to: source, after: reason)
    }

    /// Remembers the app in front as the panel opens with activation, and
    /// follows it while the panel is shown. The observers live only as long as
    /// the panel: an anchor switch or an in-place reopen keeps them, a real
    /// close ends them.
    private func beginPanelActivationTracking() {
        endPanelActivationTracking()
        let ownPID = NSRunningApplication.current.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        // Opened while YQUtilities was already in front (from Settings, say):
        // there is nothing to hand back when the panel closes.
        panelActivationSource = front?.processIdentifier == ownPID ? nil : front
        let center = NSWorkspace.shared.notificationCenter
        panelActivationObservers = [
            center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                               object: nil, queue: .main) { [weak self] _ in
                self?.updatePanelActivationSource(.activeSpaceChanged)
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                               object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                        as? NSRunningApplication else { return }
                self?.updatePanelActivationSource(.appActivated(app))
            },
        ]
    }

    private func updatePanelActivationSource(_ change: PanelActivationChange<NSRunningApplication>) {
        let ownPID = NSRunningApplication.current.processIdentifier
        panelActivationSource = StatusItemAnchorSupport.panelActivationSource(
            after: change, current: panelActivationSource,
            isOwnApp: { $0.processIdentifier == ownPID })
    }

    /// Stops following activation and returns the app remembered last.
    @discardableResult
    private func endPanelActivationTracking() -> NSRunningApplication? {
        let center = NSWorkspace.shared.notificationCenter
        panelActivationObservers.forEach { center.removeObserver($0) }
        panelActivationObservers.removeAll()
        let source = panelActivationSource
        panelActivationSource = nil
        return source
    }

    /// Closing the panel leaves YQUtilities active, and macOS keeps reporting it
    /// as the frontmost app until something else is focused, which misleads
    /// window managers and anything that follows the active app.
    private func returnActivation(to source: NSRunningApplication?, after closeReason: PanelCloseReason?) {
        guard let source, let closeReason, closeReason.dismissesWithoutTakeover else { return }
        // Re-evaluate ownership after the dismissal has had a chance to focus a window.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.popover.isShown, !source.isTerminated else { return }
            let target = source.processIdentifier
            let current = NSRunningApplication.current
            let canYield = StatusItemAnchorSupport.shouldReturnActivation(
                to: target,
                ownPID: current.processIdentifier,
                frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                ownWindowIsKey: NSApp.keyWindow != nil || NSApp.modalWindow != nil,
                closeReason: closeReason
            )
            guard canYield, !self.handbackWouldSwitchDesktop(to: target) else { return }

            ActivationHandoff.yield(to: source)
            guard !source.activate(from: current, options: []) else { return }
            _ = source.activate(options: [])
        }
    }

    /// Whether the Space showing on this screen is a native full-screen one.
    private func isOnFullScreenSpace(_ screen: NSScreen?) -> Bool {
        guard let displayID = screen?.displayID ?? NSScreen.main?.displayID,
              let topology = SpaceWindowBridge.topology() else { return false }
        return topology.isFullscreen(on: displayID, separateSpaces: NSScreen.screensHaveSeparateSpaces)
    }

    /// Reads the Spaces of the app's normal windows from the window server.
    /// Windows the app has ordered out (minimized, or kept after a close) do
    /// not make activation travel, so they are left out.
    private func handbackWouldSwitchDesktop(to pid: pid_t) -> Bool {
        guard SpaceWindowBridge.canResolveSpaces else { return false }
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        else { return false }

        var spaces: [[UInt64]] = []
        for window in windows {
            guard let id = normalWindowID(window, ownedBy: pid) else { continue }
            // Unknown ordering still permits a Space lookup.
            if SpaceWindowBridge.isWindowOrderedIn(id) == false { continue }
            spaces.append(SpaceWindowBridge.spaces(of: id))
        }
        return StatusItemAnchorSupport.handbackWouldSwitchDesktop(
            windowSpaces: spaces, visibleSpaces: SpaceWindowBridge.topology()?.visibleSpaces)
    }

    private func normalWindowID(_ info: [String: Any], ownedBy pid: pid_t) -> CGWindowID? {
        func number(_ key: CFString) -> NSNumber? { info[key as String] as? NSNumber }
        guard number(kCGWindowOwnerPID)?.int32Value == pid,
              number(kCGWindowLayer)?.intValue == 0 else { return nil }
        return number(kCGWindowNumber)?.uint32Value
    }

    /// What the panel was holding open only for as long as it was on screen.
    private func releasePanelResources() {
        SystemMonitor.shared.setMenuPanelNeeds(.none)
        MenuPanelFocus.shared.clearMetricFocus()
        // Non-forced stop: the shortened lease lets nettop wind down on its
        // own within a few seconds while keeping the delta baseline, so a
        // quick reopen shows per-app rows immediately instead of re-priming.
        ProcessUsageService.shared.stopNetworkMonitoring()
        ProcessUsageService.shared.clearCachedRows()
        ResponsibleProcess.clearIconCache()
    }

    /// Preserve the corrected anchor, not just the status item's stale frame.
    /// A recent event targeting this panel is required; a parked pointer is not
    /// evidence that an unrelated system close should be undone.
    private func anchorAfterForeignClose() -> PanelAnchor? {
        guard !isTerminating, !popoverIsSwitchingAnchor,
              let anchor = popoverAnchor, anchor.screen?.isStillAttached == true,
              let button = anchor.button, button.window != nil,
              StatusItemAnchorSupport.shouldReopenPanel(
                  closedByApp: popoverCloseIsAppRequested,
                  lastFrame: popoverLastFrame,
                  panelWindowNumber: popoverLastWindowNumber,
                  event: NSApp.currentEvent,
                  secondsSinceLastReopen: Date().timeIntervalSince(popoverForeignReopenAt))
        else { return nil }
        return anchor
    }

    /// Reuses the anchor within the close callback. If presentation fails or
    /// another close follows immediately, release the resources held for recovery.
    private func reopenPanelAfterForeignClose(anchor: PanelAnchor) {
        popoverForeignReopenAt = Date()
        if let button = anchor.button {
            showPopover(anchor: button, animate: false, activate: false, restoring: anchor)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.popoverIsSwitchingAnchor = false
            MenuPanelFocus.shared.setSwitchingMetricAnchor(false)
            if !self.popover.isShown {
                self.statusController.setMicBadgeHeld(false)
                self.releasePanelResources()
                self.endPanelActivationTracking()
            }
        }
    }

    // MARK: - Context menu (right click)

    private func showContextMenu(from button: NSStatusBarButton?) {
        // The panel uses applicationDefined dismissal, so a right-click while it's
        // open won't close it on its own — and the menu would try to open behind it.
        // Close it first so the context menu always appears.
        if popover.isShown {
            closePopover { [weak self] in self?.presentContextMenu(from: button) }
            return
        }

        presentContextMenu(from: button)
    }

    private func presentContextMenu(from button: NSStatusBarButton?) {
        let menu = NSMenu()
        let strings = L10n.shared.s
        let manager = KeepAwakeManager.shared
        func add(_ title: String, _ action: Selector, key: String = "", to parent: NSMenu, tag: Int? = nil) {
            let command = NSMenuItem(title: title, action: action, keyEquivalent: key)
            command.target = self
            if let tag { command.tag = tag }
            parent.addItem(command)
        }

        if AppFeature.keepAwake.isAvailable {
            let title = manager.isActive ? strings.menuDisableAwake : strings.menuEnableAwake
            add(title, #selector(menuToggleAwake), to: menu)
            if !manager.isActive {
                let durations = NSMenu()
                let choices = [(strings.minutes15, 15), (strings.minutes30, 30), (strings.hour1, 60),
                               (strings.hours2, 120), (strings.hours4, 240), (strings.hours8, 480),
                               (strings.indefinitely, 0)]
                for (label, minutes) in choices {
                    add(label, #selector(menuActivateDuration(_:)), to: durations, tag: minutes)
                }
                let parent = NSMenuItem(title: strings.menuActivateFor, action: nil, keyEquivalent: "")
                parent.submenu = durations
                menu.addItem(parent)
            }
        }
        if AppFeature.cleaningMode.isAvailable {
            add(strings.cleaningMenuItem, #selector(menuCleaningMode), to: menu)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        add(strings.menuSettings, #selector(menuOpenSettings), key: ",", to: menu)
        add(strings.menuAbout, #selector(showAbout), to: menu)
        if AppFeature.uninstaller.isAvailable {
            add(strings.uninstallerMenuItem, #selector(menuOpenUninstaller), to: menu)
        }
        if AppFeature.shelf.isAvailable, UserDefaults.standard.bool(forKey: DefaultsKey.shelfEnabled) {
            add(strings.shelfMenuItem, #selector(menuOpenShelf), to: menu)
        }
        add(strings.menuCheckUpdates, #selector(menuCheckUpdates), to: menu)
        menu.addItem(.separator())
        add(strings.menuQuit, #selector(quitApp), key: "q", to: menu)

        let host = statusController.menuHost(for: button)
        host.menu = menu
        host.button?.performClick(nil)
        DispatchQueue.main.async { host.menu = nil }
    }

    @objc private func menuToggleAwake() {
        KeepAwakeManager.shared.toggle()
    }

    @objc private func menuCleaningMode() {
        CleaningModeManager.shared.activate()
    }

    @objc private func menuActivateDuration(_ sender: NSMenuItem) {
        KeepAwakeManager.shared.activate(minutes: sender.tag)
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func menuOpenUninstaller() {
        SettingsRouter.shared.page = .uninstaller
        openSettingsWindow()
    }

    /// Opens the Uninstaller already reviewing `appURL`. When `select` says
    /// no, a removal already running is still worth showing; anything else
    /// the Uninstaller refused stays closed rather than opening on nothing.
    func openUninstaller(for appURL: URL, trashMove: UninstallerSupport.TrashMove? = nil) {
        let uninstaller = AppUninstaller.shared
        guard AppFeature.uninstaller.isAvailable,
              uninstaller.select(appURL: appURL, trashMove: trashMove) || (trashMove == nil && uninstaller.isRemoving)
        else { return }
        SettingsRouter.shared.page = .uninstaller
        openSettingsWindow()
    }

    @objc private func menuOpenShelf() {
        ShelfService.shared.expandDocked()
    }

    @objc private func menuCheckUpdates() {
        UpdateService.shared.check(manual: true)
        openSettingsWindow()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSAttributedString(
            string: L10n.shared.s.aboutDescription,
            attributes: [.font: NSFont.systemFont(ofSize: 11)]
        )
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    // MARK: - Application menu

    /// Builds and installs the standard application menu (App / Edit / Go / Window).
    ///
    /// Because the app runs as an accessory, AppKit never gives it the default main
    /// menu a regular app gets, so `NSApp.mainMenu` stays nil and the standard key
    /// equivalents (which live on menu items) never resolve. That is why nothing
    /// happens for Cmd+H/M/W/Q or Cmd+C/V/X/A inside the Settings window. A minimal
    /// standard menu restores them. The menu bar only appears while one of the
    /// app's own windows is focused; otherwise the app is as invisible as before.
    /// Most items use the responder chain (nil target) so they act on the key
    /// window or the focused text field; About and Settings route to our handlers.
    func installMainMenu() {
        let strings = L10n.shared.s
        let mainMenu = NSMenu()

        // Application menu (the bold, app-named first menu).
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        let about = NSMenuItem(title: strings.menuAbout, action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(.separator())

        let settings = NSMenuItem(title: strings.menuSettings, action: #selector(menuOpenSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())

        appMenu.addItem(NSMenuItem(title: strings.menuHide,
                                   action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: strings.menuHideOthers,
                                    action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(NSMenuItem(title: strings.menuShowAll,
                                   action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: strings.menuQuit,
                                   action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        // Edit menu, so text fields in Settings respond to the editing shortcuts.
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: Strings.editMenuTitle(L10n.shared.language))
        editMenuItem.submenu = editMenu

        editMenu.addItem(NSMenuItem(title: strings.menuUndo, action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: strings.menuRedo, action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: strings.menuCut, action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: strings.menuCopy, action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: strings.menuPaste, action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: strings.menuSelectAll, action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))

        // Drivers and other running copies of YQUtilities may translate side buttons
        // into menu commands before this process ever receives a raw mouse event.
        let navigationMenuItem = NSMenuItem()
        navigationMenuItem.submenu = SettingsWindow.navigationMenu(language: L10n.shared.language)
        mainMenu.addItem(navigationMenuItem)

        // Window menu (Minimize / Zoom / Close). Settings is .miniaturizable so
        // Cmd+M actually minimizes; AppKit manages enabling once windowsMenu is set.
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: strings.menuWindow)
        windowMenuItem.submenu = windowMenu

        windowMenu.addItem(NSMenuItem(title: strings.menuMinimize,
                                      action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenu.addItem(NSMenuItem(title: strings.menuZoom,
                                      action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        windowMenu.addItem(.separator())
        windowMenu.addItem(NSMenuItem(title: strings.menuClose,
                                      action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    // MARK: - Windows

    private func makeSettingsWindow(on screen: NSScreen?) -> NSWindow {
        let host = NSHostingController(rootView: SettingsView())
        // Settings owns its size across page changes.
        host.sizingOptions = []
        let window = SettingsWindow(contentViewController: host)
        window.isMouseButtonCaptureActive = { MouseButtonShortcutService.isCaptureActive }
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.collectionBehavior = SettingsWindowSupport.collectionBehavior
        let minimum = NSSize(width: SettingsWindowSupport.minContentWidth, height: SettingsWindowSupport.minContentHeight)
        host.view.widthAnchor.constraint(greaterThanOrEqualToConstant: minimum.width).isActive = true
        host.view.heightAnchor.constraint(greaterThanOrEqualToConstant: minimum.height).isActive = true
        window.minSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: minimum)).size
        window.contentMinSize = minimum
        let defaults = UserDefaults.standard
        let visible = screen?.visibleFrame ?? NSScreen.pointerVisibleFrame
        let size = SettingsWindowSupport.initialContentSize(
            savedWidth: defaults.double(forKey: DefaultsKey.settingsWindowWidth),
            savedHeight: defaults.double(forKey: DefaultsKey.settingsWindowHeight),
            availableHeight: Double(visible.height - 40))
        window.setContentSize(NSSize(width: size.width, height: size.height))
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.hidesOnDeactivate = false
        window.canHide = false
        window.delegate = self
        return window
    }

    func openSettingsWindow() {
        // Intentionally does NOT close the panel: the panel uses applicationDefined
        // dismissal, so it stays open beside Settings for a live preview.
        // Capture the destination before activation changes the key window.
        let targetScreen = (popover.isShown
            ? popoverAnchor?.screen ?? popover.contentViewController?.view.window?.screen
            : nil) ?? NSScreen.withMouse
        let created = settingsWindow == nil
        let window = settingsWindow ?? makeSettingsWindow(on: targetScreen)
        settingsWindow = window
        window.title = L10n.shared.s.settingsTitle
        positionSettingsWindow(window, force: created, on: targetScreen)

        let overFullScreenApp = !window.styleMask.contains(.fullScreen) && isOnFullScreenSpace(targetScreen)
        if SettingsWindowSupport.keepsAppRegular(overFullScreenApp: overFullScreenApp) {
            if !settingsKeepsAppRegular {
                settingsKeepsAppRegular = true
                WindowActivationPolicy.retain()
            }
        } else if settingsKeepsAppRegular {
            // Reopened over a full-screen app after opening on a desktop.
            settingsKeepsAppRegular = false
            WindowActivationPolicy.release()
        }
        // Order first only when activation could move us to another Space.
        if overFullScreenApp { window.makeKeyAndOrderFront(nil) }
        NSApp.activate(ignoringOtherApps: true)
        if overFullScreenApp {
            Self.menuBarLog.log("settings opened over a full-screen app")
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        // Reopening on the very page that was showing at close never runs
        // that page's own onAppear, since its view was never removed from
        // the hierarchy; the window itself is the only reliable signal here.
        SecureInputMonitor.shared.setSettingsWindowOpen(true)
        SettingsWindowVisibility.shared.set(true)
        NotificationCenter.default.post(name: LaunchAtLoginSupport.settingsRefreshRequested, object: nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.settingsWindow else { return }
            self.positionSettingsWindow(window, force: false, on: targetScreen)
        }
    }

    func openFeedbackWindow(kind: FeedbackKind = .bug) {
        if AppInfo.managedByOrbit {
            NSWorkspace.shared.open(URL(string: "https://account.getorbitmac.com/#suggestions")!)
            return
        }
        closePopover()
        let host = NSHostingController(rootView: FeedbackView(initialKind: kind) { [weak self] in
            self?.feedbackWindow?.close()
        })
        if let window = feedbackWindow {
            window.contentViewController = host
        } else {
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.delegate = self
            window.center()
            feedbackWindow = window
        }
        feedbackWindow?.title = FeatureStrings.feedback(L10n.shared.language).windowTitle
        NSApp.activate(ignoringOtherApps: true)
        feedbackWindow?.makeKeyAndOrderFront(nil)
    }

    private func positionSettingsWindow(_ window: NSWindow, force: Bool, on targetScreen: NSScreen? = nil) {
        window.contentView?.layoutSubtreeIfNeeded()
        let panel = popover.isShown ? popover.contentViewController?.view.window : nil
        let preferred = targetScreen?.isStillAttached == true ? targetScreen : nil
        let screen = preferred ?? panel?.screen ?? window.screen
        let area = screen?.visibleFrame ?? NSScreen.pointerVisibleFrame
        let current = window.frame
        let center = force || screen?.displayID != window.screen?.displayID || !area.intersects(current)
        let minimum = window.frameRect(forContentRect: NSRect(
            x: 0, y: 0, width: SettingsWindowSupport.minContentWidth,
            height: SettingsWindowSupport.minContentHeight))
        func dimension(_ value: CGFloat, minimum: CGFloat, available: CGFloat) -> CGFloat {
            min(max(minimum, value), max(1, available - 40))
        }
        var frame = NSRect(x: current.minX, y: current.minY,
                           width: dimension(current.width, minimum: minimum.width, available: area.width),
                           height: dimension(current.height, minimum: minimum.height, available: area.height))
        if center {
            frame.origin = NSPoint(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2)
        }
        if let obstacle = panel?.frame, area.intersects(obstacle), frame.intersects(obstacle) {
            let solution = SettingsWindowSupport.panelPlacement(preferredFrame: frame, panelFrame: obstacle,
                                                                 visibleFrame: area)
            frame = solution.frame
            if solution.closesPanel { closePopover() }
        } else if center {
            frame.origin.x = min(max(frame.minX, area.minX + 20), area.maxX - frame.width - 20)
            frame.origin.y = min(max(frame.minY, area.minY + 20), area.maxY - frame.height - 20)
        }
        window.setFrame(frame.integral, display: false)
    }

    /// Only the first launch of a newer version gets this bounded check. Normal
    /// launches and activations must not disturb an arranged menu bar.
    private func recoverStatusItemAfterUpdate(previousVersion: String?) {
        guard let previousVersion, !AppInfo.isDeveloperBuild,
              let previous = UpdateServiceSupport.SemanticVersion(raw: previousVersion),
              let current = UpdateServiceSupport.SemanticVersion(raw: AppInfo.version), current > previous,
              let item = statusController?.statusItem else { return }
        let screens = NSScreen.screens.map(\.frame)
        guard !screens.isEmpty else { return }
        verifyPostUpdateStatusItem(item, screenFrames: screens,
                                   deadline: Date().addingTimeInterval(30))
    }

    private func verifyPostUpdateStatusItem(_ item: NSStatusItem,
                                            screenFrames: [CGRect],
                                            deadline: Date,
                                            attemptsLeft: Int = 12,
                                            recreated: Bool = false) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reshowVerifyInterval) { [weak self, weak item] in
            // Reopening or explicitly recovering the app replaces this item,
            // cancelling these callbacks. A sleep, display change or hidden bar
            // is not evidence of failed placement, so those stop the check too.
            guard let self, let item, self.statusController?.statusItem === item,
                  !self.isTerminating, !self.isReshowingStatusItem,
                  !self.popover.isShown, item.menu == nil, item.isVisible,
                  NSEvent.pressedMouseButtons == 0,
                  Date() < deadline,
                  !UserDefaults.standard.bool(forKey: DefaultsKey.menuBarHideIconWithMetrics),
                  NSScreen.screens.map(\.frame) == screenFrames,
                  NSMenu.menuBarVisible(),
                  NSApp.currentSystemPresentationOptions.intersection(
                    [.autoHideMenuBar, .hideMenuBar, .fullScreen]).isEmpty,
                  let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                  SessionActivitySupport.isOnConsole(session),
                  !KeepAwakeAutomationSupport.isScreenLocked(sessionDictionary: session),
                  Self.runningMenuBarManagerName() == nil else { return }
            switch (self.iconIsOnScreen(), attemptsLeft > 1, recreated) {
            case (true, _, _):
                self.logStatusItemPlacement("post-update appeared")
            case (false, true, _):
                self.verifyPostUpdateStatusItem(item, screenFrames: screenFrames, deadline: deadline,
                                                attemptsLeft: attemptsLeft - 1, recreated: recreated)
            case (false, false, true):
                self.logStatusItemPlacement("post-update still hidden")
            case (false, false, false):
                // Automatic recovery never discards the saved position.
                self.logStatusItemPlacement("post-update recreating")
                self.statusController?.recreateStatusItem()
                guard let replacement = self.statusController?.statusItem else { return }
                self.verifyPostUpdateStatusItem(replacement, screenFrames: screenFrames,
                                                deadline: deadline, recreated: true)
            }
        }
    }

    /// Rebuilds the menu bar item so the icon reappears when the OS has dropped it
    /// from a crowded or notched menu bar. Backs the "Show menu bar icon" button.
    /// The rebuild can silently lose to a full bar or to a menu bar manager app
    /// stuffing the fresh item into its hidden section, so
    /// after the frame settles this checks the icon really made it on screen
    /// and, if not, says so instead of looking like the button did nothing.
    func reshowStatusItem() {
        // The button is an explicit "I want the icon back": neither hiding
        // option may immediately re-hide what the user just asked to see
        // (and then trip the "still hidden" alert).
        UserDefaults.standard.set(false, forKey: DefaultsKey.menuBarHideIconWithMetrics)
        UserDefaults.standard.set(false, forKey: DefaultsKey.notchHidesMenuBarIcon)
        guard !isReshowingStatusItem else { return }
        isReshowingStatusItem = true
        statusController?.recreateStatusItem()
        verifyIconReappeared(attemptsLeft: Self.reshowVerifyAttempts)
    }

    /// macOS places a rebuilt status item on its own schedule, and a busy bar
    /// can take longer than one look to settle. Judging it once meant a slow
    /// placement read as a failure and the person was told the bar was full
    /// when it was not, so the answer is asked for several times before
    /// anything is said. A newborn item also reports a zero-height frame for
    /// a few seconds (#1394); that settling grace is separate from the
    /// "still hidden" countdown so recovery does not burn the arranged spot
    /// while macOS is still placing the window.
    private var isReshowingStatusItem = false
    private static let reshowVerifyAttempts = 6
    private static let reshowSettlingGraceAttempts = 8
    private static let reshowVerifyInterval: TimeInterval = 0.8

    private func verifyIconReappeared(attemptsLeft: Int,
                                      settlingGraceLeft: Int = AppDelegate.reshowSettlingGraceAttempts,
                                      placementWasReset: Bool = false) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reshowVerifyInterval) { [weak self] in
            guard let self else { return }
            let hiddenByChoice = UserDefaults.standard.bool(forKey: DefaultsKey.menuBarHideIconWithMetrics)
                || MenuBarSpacingSupport.islandHidesStatusIcon(
                    in: .standard, hiddenInFullscreen: self.statusController?.islandHiddenInFullscreen == true)
            if hiddenByChoice || self.iconIsOnScreen() {
                self.isReshowingStatusItem = false
                if !hiddenByChoice { self.logStatusItemPlacement("appeared") }
                return
            }

            // Settlement spends grace instead of a normal attempt.
            let settling = StatusItemPlacementSupport.shouldKeepWaitingForSettlement(
                isOnScreen: false, isSettling: self.iconIsSettling(), settlingGraceLeft: settlingGraceLeft)
            if settling || attemptsLeft > 1 {
                if settling { self.logStatusItemPlacement("settling") }
                self.verifyIconReappeared(attemptsLeft: settling ? attemptsLeft : attemptsLeft - 1,
                                          settlingGraceLeft: settling ? settlingGraceLeft - 1 : settlingGraceLeft,
                                          placementWasReset: placementWasReset)
                return
            }
            let denied = MenuBarAllowanceSupport.currentAllowance() == .disallowed
            if !denied && !placementWasReset {
                self.logStatusItemPlacement("resetting placement")
                self.statusController?.resetStatusItemPlacementIdentity()
                self.verifyIconReappeared(attemptsLeft: Self.reshowVerifyAttempts, placementWasReset: true)
                return
            }
            self.isReshowingStatusItem = false
            self.logStatusItemPlacement(denied ? "disallowed by system" : "still hidden")
            let strings = L10n.shared.s
            var message = denied ? strings.menuBarIconDisallowedBody : strings.menuBarIconStillHiddenBody
            if !denied, let manager = Self.runningMenuBarManagerName() {
                message += "\n\n" + String(format: strings.menuBarIconManagerHintFormat, manager, manager)
            }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = strings.menuBarIconStillHiddenTitle
            alert.informativeText = message
            alert.runModal()
        }
    }

    /// Known menu bar organizers, by bundle id; any of them can be holding
    /// the icon in its hidden section, which explains it never reappearing
    /// on this machine. The hint names whichever one is running by its own
    /// localized app name.
    private static let menuBarManagerBundlePrefixes = [
        "com.jordanbaird.Ice",
        "com.surteesstudios.Bartender",
        "com.dwarvesv.minimalbar",
        "com.mortenjust.Dozer",
    ]

    private static func runningMenuBarManagerName() -> String? {
        for app in NSWorkspace.shared.runningApplications {
            guard let bundleID = app.bundleIdentifier else { continue }
            if menuBarManagerBundlePrefixes.contains(where: { bundleID.hasPrefix($0) }) {
                return app.localizedName
            }
        }
        return nil
    }

    /// Quits and reopens the app. Full Disk Access only applies to a fresh
    /// process, so this is how the uninstaller picks up a just-granted grant.
    func relaunchApp() {
        FeatureRuntime.shared.relaunchApp()
    }

    private func configureIntro(_ window: NSWindow, movable: Bool = true) {
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        if movable { window.isMovableByWindowBackground = true }
        if let panel = window as? NSPanel {
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
        }
        window.delegate = self
    }

    // The second layout pass belongs only to the original window. Each
    // presentation retains its own slot even if another intro opens.
    private func presentIntro(_ window: NSWindow, storing slot: ReferenceWritableKeyPath<AppDelegate, NSWindow?>,
                              besideSettings: Bool = false) {
        self[keyPath: slot] = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self[keyPath: slot] === window else { return }
            self.centerIntroWindow(window)
            if besideSettings { self.positionTourBesideSettings(window) }
        }
    }

    func showOnboarding(mode: OnboardingMode = .full) {
        closePopover()
        if let window = onboardingWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: OnboardingView(mode: mode) { [weak self] in
            self?.markOnboardingComplete()
            self?.onboardingWindow?.close()
        })
        host.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: host)
        let isFirstRun = !UserDefaults.standard.bool(forKey: DefaultsKey.hasOnboarded)
        window.title = mode.title(L10n.shared.s)
        window.styleMask = isFirstRun
            ? [.titled, .fullSizeContentView]
            : [.titled, .closable, .fullSizeContentView]
        window.standardWindowButton(.closeButton)?.isHidden = isFirstRun
        configureIntro(window)
        centerIntroWindow(window)
        presentIntro(window, storing: \.onboardingWindow)
    }

    /// Beta updates only introduce their new feature; other update surfaces
    /// retain their own release gates.
    private func presentUpdateIntros() {
        // Each presenter consumes the slot only when it actually opens a window.
        let presented = showWhatsNewIfNeeded() || showUpdateHighlightsIfNeeded()
        guard !presented else { return }

        let presentedReleaseIntro = !AppInfo.isBeta
            && (showSupportUpdateIntroIfNeeded() || showUpdateShowcaseIntroIfNeeded())
        if !presentedReleaseIntro { showBrightnessUpdatePromptIfNeeded() }
    }

    private func brightnessSetupNeeded() -> Bool {
        let defaults = UserDefaults.standard
        return BrightnessUpdatePromptInfo.needsSetup(
            notchAvailable: AppFeature.notch.isAvailable,
            brightnessAvailable: AppFeature.brightness.isAvailable,
            notchEnabled: defaults.bool(forKey: DefaultsKey.notchEnabled),
            notchBrightness: defaults.bool(forKey: DefaultsKey.notchBrightness),
            brightnessEnabled: defaults.bool(forKey: DefaultsKey.brightnessControlEnabled))
    }

    private func queueBrightnessUpdatePromptIfNeeded(previousVersion: String?) {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: DefaultsKey.brightnessUpdatePromptState) == nil,
              !AppInfo.isDeveloperBuild,
              BrightnessUpdatePromptInfo.isUpgrade(appVersion: AppInfo.version,
                                                   previousVersion: previousVersion) else { return }
        defaults.set(brightnessSetupNeeded() ? BrightnessUpdatePromptInfo.pending : BrightnessUpdatePromptInfo.handled,
                     forKey: DefaultsKey.brightnessUpdatePromptState)
    }

    private func showBrightnessUpdatePromptIfNeeded() {
        let defaults = UserDefaults.standard
        guard !isTerminating,
              defaults.string(forKey: DefaultsKey.brightnessUpdatePromptState)
                == BrightnessUpdatePromptInfo.pending else { return }
        guard brightnessSetupNeeded() else {
            defaults.set(BrightnessUpdatePromptInfo.handled, forKey: DefaultsKey.brightnessUpdatePromptState)
            return
        }
        let language = L10n.shared.language
        let strings = FeatureStrings.brightness(language)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = strings.islandPromptTitle
        alert.informativeText = strings.islandPromptMessage
        alert.addButton(withTitle: FeatureStrings.commandBar(language).actionOpenSettings)
        // The invitation is not repeated, so the other choice says what stays.
        alert.addButton(withTitle: strings.islandPromptKeepOff)
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        defaults.set(BrightnessUpdatePromptInfo.handled, forKey: DefaultsKey.brightnessUpdatePromptState)
        if response == .alertFirstButtonReturn {
            SettingsRouter.shared.request(AppFeature.brightness.settingsDestination)
            openSettingsWindow()
        }
    }

    private func showUpdateHighlightsIfNeeded() -> Bool {
        guard UpdateHighlightsInfo.shouldShow(
            appVersion: AppInfo.version,
            lastSeenVersion: UserDefaults.standard.string(forKey: DefaultsKey.updateHighlightsSeenVersion)
        ) else { return false }
        showUpdateHighlights()
        return true
    }

    func showUpdateHighlights(isReview: Bool = false) {
        closePopover()
        if let window = updateHighlightsWindow {
            centerIntroWindow(window)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: UpdateHighlightsView(
            onSelect: { [weak self] destination in
                self?.updateHighlightsWindow?.close()
                switch destination {
                case .mine: UtilityNavigation.shared.open(.mine)
                case .tasks: UtilityNavigation.shared.open(.tasks)
                case .find: UtilityNavigation.shared.open(.find)
                case .orbit: SettingsRouter.shared.request(FeatureSettingsDestination(.notch))
                }
                self?.openSettingsWindow()
            },
            onFinish: { [weak self] in self?.updateHighlightsWindow?.close() }
        ))
        host.sizingOptions = .preferredContentSize
        let window = NSPanel(contentViewController: host)
        window.title = L10n.shared.s.highlightsTitle
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        configureIntro(window)
        centerIntroWindow(window)
        updateHighlightsIsReview = isReview
        presentIntro(window, storing: \.updateHighlightsWindow)
    }

    func openSettingsFromHighlights() {
        openSettingsWindow()
        // Run after Settings has applied its own initial placement. Ordering the
        // panel does not take keyboard focus away from the configuration controls.
        DispatchQueue.main.async { [weak self] in
            guard let self, let tour = self.updateHighlightsWindow, tour.isVisible else { return }
            self.positionTourBesideSettings(tour)
            tour.orderFront(nil)
        }
    }

    private func positionTourBesideSettings(_ tour: NSWindow) {
        guard let settings = settingsWindow, settings.isVisible else { return }
        let visible = tour.screen?.visibleFrame ?? NSScreen.pointerVisibleFrame
        let placement = SettingsWindowSupport.tourPlacement(
            settingsSize: settings.frame.size, tourSize: tour.frame.size, visibleFrame: visible)
        settings.setFrameOrigin(placement.settings.origin)
        tour.setFrameOrigin(placement.tour.origin)
    }

    private func markUpdateHighlightsSeen() {
        guard let marker = UpdateHighlightsInfo.seenVersion(for: AppInfo.version) else { return }
        UserDefaults.standard.set(marker,
                                  forKey: DefaultsKey.updateHighlightsSeenVersion)
    }

    /// Records an update the What's New window still has to cover. A second
    /// update before it opens keeps the older starting point.
    private func queueWhatsNewIfNeeded(previousVersion: String?) {
        // The Developer build takes its version from whichever worktree built
        // it, so its versions jump around; it previews with a launch flag.
        guard !AppInfo.isDeveloperBuild else { return }
        let pending = WhatsNewInfo.pendingVersion(
            current: AppInfo.version, previous: previousVersion,
            seen: UserDefaults.standard.string(forKey: DefaultsKey.whatsNewSeenVersion),
            pending: UserDefaults.standard.string(forKey: DefaultsKey.whatsNewPendingVersion))
        UserDefaults.standard.set(pending, forKey: DefaultsKey.whatsNewPendingVersion)
    }

    private func showWhatsNewIfNeeded() -> Bool {
        guard !isTerminating,
              let previous = UserDefaults.standard.string(forKey: DefaultsKey.whatsNewPendingVersion)
        else { return false }
        // Turned off in Settings, or nothing in the update touches what this
        // Mac uses: the update counts as read.
        guard UserDefaults.standard.bool(forKey: DefaultsKey.releaseNotesOnUpdate),
              showWhatsNew(from: previous) else {
            markWhatsNewSeen()
            return false
        }
        return true
    }

    private func markWhatsNewSeen() {
        UserDefaults.standard.removeObject(forKey: DefaultsKey.whatsNewPendingVersion)
        UserDefaults.standard.set(AppInfo.version, forKey: DefaultsKey.whatsNewSeenVersion)
        UserDefaults.standard.set(WhatsNewInfo.knownFeaturesValue, forKey: DefaultsKey.whatsNewKnownFeatures)
    }

    /// Opens What's New for the changes since `previous`. Returns false, and
    /// opens nothing, when none of them concern this Mac's features.
    @discardableResult
    func showWhatsNew(from previous: String, includeUnreleased: Bool = false, isReview: Bool = false,
                      previewVersion: String? = nil) -> Bool {
        if let window = whatsNewWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return true
        }
        let defaults = UserDefaults.standard
        var digest = ReleaseDigest.make(from: previous, to: AppInfo.version,
                                       changelog: ReleaseNotes.bundledChangelog() ?? "",
                                       includeUnreleased: includeUnreleased)
        if isReview, let previewVersion {
            // Keep this build's beta and unreleased notes in the preview;
            // the stable changelog has not been assembled yet.
            digest = ReleaseDigest(previousVersion: digest.previousVersion, version: previewVersion,
                                   versions: digest.versions, summary: digest.summary, changes: digest.changes)
        }
        let strings = L10n.shared.s
        let language = L10n.shared.language
        let hub = FeatureStrings.hub(language)
        var sections = WhatsNewSupport.sections(
            digest: digest,
            newFeatures: WhatsNewInfo.newFeatures(
                known: defaults.string(forKey: DefaultsKey.whatsNewKnownFeatures),
                isSupported: { $0.group != .dynamicIsland && $0.isHardwareSupported }),
            sidebarItems: SettingsDirectory.sidebarItems(strings, language: language,
                                                         isAvailable: { $0.isAvailable }),
            isAvailable: { $0.isAvailable },
            title: { $0.hubTitle(strings, hub: hub) },
            generalTitle: strings.tabGeneral)
        // Older release notes can mention retired tools. Never offer to install them.
        sections.notInstalled.removeAll { $0.feature?.group == .dynamicIsland }
        guard sections.hasContentForYou || (isReview && !sections.rows.isEmpty) else { return false }
        closePopover()
        let visible = NSScreen.pointerVisibleFrame
        let rows = sections.rows
        let host = NSHostingController(rootView: WhatsNewDigestView(
            digest: digest, sections: sections, availableSize: visible.size,
            retitle: {
                // Titles follow a language change made while the window is open.
                let strings = L10n.shared.s
                let language = L10n.shared.language
                let hub = FeatureStrings.hub(language)
                return WhatsNewSupport.titles(
                    of: rows,
                    sidebarItems: SettingsDirectory.sidebarItems(strings, language: language,
                                                                 isAvailable: { _ in true }),
                    title: { $0.hubTitle(strings, hub: hub) },
                    generalTitle: strings.tabGeneral)
            },
            onOpenSettings: { [weak self] in self?.openSettingsFromWhatsNew() },
            onFinish: { [weak self] in self?.whatsNewWindow?.close() }
        ))
        host.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: host)
        window.title = strings.tabReleaseNotes
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        configureIntro(window, movable: false)
        keepUpdateWindowReachable(window)
        centerIntroWindow(window)
        whatsNewIsReview = isReview
        presentIntro(window, storing: \.whatsNewWindow)
        return true
    }

    /// Settings opens beside What's New, so the change just read and the
    /// option it mentions are both on screen. Where the screen is too narrow
    /// for both, Settings stays in front, since its controls are the point.
    private func openSettingsFromWhatsNew() {
        openSettingsWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let tour = self.whatsNewWindow, tour.isVisible else { return }
            self.positionTourBesideSettings(tour)
            guard let settings = self.settingsWindow else { return }
            let overlap = settings.frame.intersects(tour.frame)
            if overlap {
                self.settingsFloatsForWhatsNew = true
                settings.level = .floating
            } else {
                self.restoreSettingsLevelAfterWhatsNew()
            }
            (overlap ? settings : tour).orderFront(nil)
        }
    }

    private func keepUpdateWindowReachable(_ window: NSWindow) {
        window.level = .floating
        window.hidesOnDeactivate = false
        window.canHide = false
        window.collectionBehavior.remove(.ignoresCycle)
        window.collectionBehavior.insert(.participatesInCycle)
        if updateWindowsKeepingAppRegular.insert(ObjectIdentifier(window)).inserted {
            WindowActivationPolicy.retain()
        }
    }

    private func restoreSettingsLevelAfterWhatsNew() {
        guard settingsFloatsForWhatsNew else { return }
        settingsWindow?.level = .normal
        settingsFloatsForWhatsNew = false
    }

    private func showUpdateShowcaseIntroIfNeeded() -> Bool {
        let release = UpdateShowcaseInfo.releaseVersion
        guard AppInfo.version == release,
              UserDefaults.standard.string(forKey: DefaultsKey.updateShowcaseIntroVersion) != release else {
            UpdateShowcaseInfo.cleanupCache()
            return false
        }
        showUpdateShowcaseIntro()
        return true
    }

    private func showUpdateShowcaseIntro() {
        closePopover()
        if let window = updateShowcaseWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: UpdateShowcaseIntroView(
            onClose: { [weak self] in
                self?.markUpdateShowcaseIntroSeen()
                self?.updateShowcaseWindow?.close()
            }
        ))
        host.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: host)
        window.title = L10n.shared.s.updateShowcaseTitle
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        configureIntro(window)
        centerIntroWindow(window)
        presentIntro(window, storing: \.updateShowcaseWindow)
    }

    private func showSupportUpdateIntroIfNeeded() -> Bool {
        // Stable patches share one invitation, even if the first installed
        // version in this release series is a hotfix.
        guard SupportUpdateIntroInfo.shouldShow(
            appVersion: AppInfo.version,
            lastSeenVersion: UserDefaults.standard.string(forKey: DefaultsKey.supportUpdateIntroVersion)
        ) else { return false }
        showSupportUpdateIntro()
        return true
    }

    private func showSupportUpdateIntro(isReview: Bool = false) {
        guard !isTerminating, isReview || !AppInfo.isBeta else { return }
        closePopover()
        if let window = supportIntroWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: UpdateSupportIntroView(
            onFinish: { [weak self] in
                self?.supportIntroCanClose = true
                self?.supportIntroWindow?.close()
            }
        ))
        host.sizingOptions = .preferredContentSize
        let window = NSPanel(contentViewController: host)
        window.title = L10n.shared.s.supportIntroTitle
        window.styleMask = [.titled, .fullSizeContentView]
        window.standardWindowButton(.closeButton)?.isHidden = true
        configureIntro(window)
        supportIntroCanClose = false
        supportIntroIsReview = isReview
        keepUpdateWindowReachable(window)
        centerIntroWindow(window)
        presentIntro(window, storing: \.supportIntroWindow, besideSettings: true)
    }

    /// Centers one of the windows whose content decides its own size (the
    /// onboarding, the tour, the release notes and the two intros). The size
    /// always comes from the view itself: asking for any other size leaves
    /// the layout engine correcting a window that was already placed, and on
    /// some systems that ends the app instead of settling. The origin is kept
    /// inside the visible area, so a window taller than the screen starts at
    /// the top instead of hanging below it.
    private func centerIntroWindow(_ window: NSWindow) {
        let visible = (window.screen ?? popover.contentViewController?.view.window?.screen)?.visibleFrame ?? NSScreen.pointerVisibleFrame
        if let host = window.contentViewController as? NSHostingController<UpdateHighlightsView>,
           host.rootView.availableSize != visible.size {
            host.rootView.availableSize = visible.size
        }
        if let host = window.contentViewController as? NSHostingController<WhatsNewDigestView>,
           host.rootView.availableSize != visible.size {
            host.rootView.availableSize = visible.size
        }
        window.contentView?.layoutSubtreeIfNeeded()
        if let fitting = window.contentViewController?.view.fittingSize,
           fitting.width > 0, fitting.height > 0 {
            window.setContentSize(fitting)
        }
        let size = window.frame.size
        let x = min(max(visible.midX - size.width / 2, visible.minX), max(visible.minX, visible.maxX - size.width))
        let y = min(max(visible.midY - size.height / 2, visible.minY), max(visible.minY, visible.maxY - size.height))
        window.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    /// The pre-install update preview, shown before any download from BOTH the
    /// Settings install button and the menu panel's update banner (the blue
    /// button most people use), so the changelog is seen first unless the
    /// person chose to skip it. In the Developer build `downloadAndInstall()`
    /// is a no-op, so confirming is safe.
    func showUpdatePreview() {
        guard case let .available(version) = UpdateService.shared.state else { return }
        if let window = updatePreviewWindow {
            closePopover()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        // The panel stays open, so its banner shows the download's progress.
        guard UserDefaults.standard.bool(forKey: DefaultsKey.showReleaseNotesBeforeUpdate) else {
            if AppInfo.isDeveloperBuild {
                // The Developer build never installs; say so instead of
                // ignoring the click.
                Self.updateLog.log("release notes skipped; the Developer build does not install updates")
            }
            UpdateService.shared.downloadAndInstall()
            return
        }
        closePopover()
        let host = NSHostingController(rootView: UpdatePreviewView(
            version: version,
            notes: UpdateService.shared.availableNotes,
            onUpdate: { [weak self] in
                self?.updatePreviewWindow?.close()
                UpdateService.shared.downloadAndInstall()
            },
            onCancel: { [weak self] in
                self?.updatePreviewWindow?.close()
            }
        ))
        host.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: host)
        window.title = L10n.shared.s.tabReleaseNotes
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        configureIntro(window)
        centerIntroWindow(window)
        presentIntro(window, storing: \.updatePreviewWindow)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        if sender === settingsWindow {
            let minFrame = sender.frameRect(forContentRect: NSRect(
                x: 0, y: 0,
                width: SettingsWindowSupport.minContentWidth,
                height: SettingsWindowSupport.minContentHeight
            )).size
            return NSSize(
                width: max(frameSize.width, minFrame.width),
                height: max(frameSize.height, minFrame.height)
            )
        }
        return frameSize
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        saveSettingsWindowSize(window)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        // Minimized, on another Space or covered, Settings draws for nobody too.
        SettingsWindowVisibility.shared.set(window.isVisible && window.occlusionState.contains(.visible))
    }

    /// Remembers the user-chosen Settings size (as content size, so the
    /// restore is title bar independent).
    private func saveSettingsWindowSize(_ window: NSWindow) {
        guard let size = window.contentView?.frame.size else { return }
        guard SettingsWindowSupport.isValidContentSize(width: Double(size.width),
                                                      height: Double(size.height)) else { return }
        UserDefaults.standard.set(Double(size.width), forKey: DefaultsKey.settingsWindowWidth)
        UserDefaults.standard.set(Double(size.height), forKey: DefaultsKey.settingsWindowHeight)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === supportIntroWindow else { return true }
        return supportIntroCanClose || isTerminating
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        // Opened over a full-screen app, Settings leaves YQUtilities an accessory
        // app. In its own full screen it is no longer over that app.
        guard let window = notification.object as? NSWindow, window === settingsWindow,
              !settingsKeepsAppRegular else { return }
        settingsKeepsAppRegular = true
        WindowActivationPolicy.retain()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let retained = updateWindowsKeepingAppRegular.remove(ObjectIdentifier(window)) != nil
        defer {
            if retained { DispatchQueue.main.async { WindowActivationPolicy.release() } }
        }

        // Clear the owning reference even during shutdown. Only completed
        // non-review introductions advance the saved update sequence.
        let review: Bool
        let markSeen: () -> Void
        switch window {
        case _ where window === settingsWindow:
            restoreSettingsLevelAfterWhatsNew()
            saveSettingsWindowSize(window)
            if settingsKeepsAppRegular {
                settingsKeepsAppRegular = false
                WindowActivationPolicy.release()
            }
            SecureInputMonitor.shared.setSettingsWindowOpen(false)
            SettingsWindowVisibility.shared.set(false)
            return
        case _ where window === onboardingWindow:
            onboardingWindow = nil
            if !isTerminating { markOnboardingComplete() }
            return
        case _ where window === updatePreviewWindow:
            updatePreviewWindow = nil
            return
        case _ where window === supportIntroWindow:
            supportIntroWindow = nil
            supportIntroCanClose = false
            let reviewingSupport = supportIntroIsReview
            supportIntroIsReview = false
            guard !reviewingSupport else { return }
            review = false
            markSeen = markSupportUpdateIntroSeen
        case _ where window === updateShowcaseWindow:
            updateShowcaseWindow = nil
            review = false
            markSeen = markUpdateShowcaseIntroSeen
        case _ where window === updateHighlightsWindow:
            updateHighlightsWindow = nil
            review = updateHighlightsIsReview
            updateHighlightsIsReview = false
            markSeen = markUpdateHighlightsSeen
        case _ where window === whatsNewWindow:
            restoreSettingsLevelAfterWhatsNew()
            whatsNewWindow = nil
            review = whatsNewIsReview
            whatsNewIsReview = false
            markSeen = markWhatsNewSeen
        default:
            return
        }
        guard !isTerminating else { return }
        if !review { markSeen() }
        DispatchQueue.main.async { [weak self] in
            if review { self?.showSupportUpdateIntro(isReview: true) }
            else { self?.presentUpdateIntros() }
        }
    }

    /// Marks both the first run and this version's feature tour as seen, so
    /// neither reappears on the next launch.
    private func markOnboardingComplete() {
        UserDefaults.standard.set(true, forKey: DefaultsKey.hasOnboarded)
        UserDefaults.standard.set(OnboardingInfo.currentFeatureSet, forKey: DefaultsKey.featuresOnboardingVersion)
        UserDefaults.standard.set(AppInfo.version, forKey: DefaultsKey.lastUpdateIntroVersion)
        UserDefaults.standard.set(BrightnessUpdatePromptInfo.handled,
                                  forKey: DefaultsKey.brightnessUpdatePromptState)
        markSupportUpdateIntroSeenIfCurrentUpdate()
        markUpdateShowcaseIntroSeenIfCurrentUpdate()
        // A clean install that just saw everything in onboarding should not
        // then get the update tour; only people who updated get it.
        markUpdateHighlightsSeen()
        // Nor treat the features it was just offered as new on the next
        // update, or a restored backup's older version as an update.
        if UserDefaults.standard.string(forKey: DefaultsKey.whatsNewKnownFeatures) == nil {
            UserDefaults.standard.set(WhatsNewInfo.knownFeaturesValue, forKey: DefaultsKey.whatsNewKnownFeatures)
        }
        UserDefaults.standard.set(
            WhatsNewInfo.later(UserDefaults.standard.string(forKey: DefaultsKey.whatsNewSeenVersion), AppInfo.version),
            forKey: DefaultsKey.whatsNewSeenVersion)
        // Setup just picked the installed features; a beta adds the companion
        // for a Command Bar user now.
        Defaults.installCompanionForBetaCommandBar(in: .standard)
    }

    private func markSupportUpdateIntroSeenIfCurrentUpdate() {
        guard SupportUpdateIntroInfo.matchesRelease(AppInfo.version) else { return }
        markSupportUpdateIntroSeen()
    }

    private func markSupportUpdateIntroSeen() {
        UserDefaults.standard.set(SupportUpdateIntroInfo.seenVersion,
                                  forKey: DefaultsKey.supportUpdateIntroVersion)
    }

    private func markUpdateShowcaseIntroSeenIfCurrentUpdate() {
        guard AppInfo.version == UpdateShowcaseInfo.releaseVersion else { return }
        markUpdateShowcaseIntroSeen()
    }

    private func markUpdateShowcaseIntroSeen() {
        UserDefaults.standard.set(UpdateShowcaseInfo.releaseVersion,
                                  forKey: DefaultsKey.updateShowcaseIntroVersion)
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let transactionID = Notifier.whatsAppOrganizerTransactionID(from: response) {
            DispatchQueue.main.async {
                WhatsAppDownloadOrganizer.shared.undoLastRun(transactionID: transactionID)
            }
        }
        completionHandler()
    }
}
