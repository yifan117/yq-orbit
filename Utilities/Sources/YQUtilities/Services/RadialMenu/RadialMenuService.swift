// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for the Mac launcher refactor.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The radial menu: a wheel of user-configured actions summoned by a global
/// shortcut. Its configurable activation mode can keep the wheel open after
/// a press, run a pointed action on release, or preserve both gestures.
/// At rest the feature holds only the Carbon hotkey and a pre-warmed, hidden
/// panel (so the wheel appears instantly); every event monitor lives only
/// while a wheel is on screen, and switching the feature off frees it all.
final class RadialMenuService: ObservableObject {
    static let shared = RadialMenuService()

    /// Wheels from root to the currently shown submenu; the last entry is on
    /// screen. Empty means no session.
    @Published private(set) var stack: [[RadialMenuItem]] = []
    /// The profile active in the current session.
    @Published private(set) var activeProfile: RadialMenuProfile?
    /// Names of the submenus that were descended into, for the hub's back hint.
    @Published private(set) var trail: [String] = []
    @Published private(set) var highlightedIndex: Int?
    @Published private(set) var nowPlayingState = RadialNowPlayingState.nothingPlaying
    /// True while a hold-capable session still owns its shortcut or mouse
    /// button; release behavior is determined by `sessionActivationMode`.
    @Published private(set) var holdPhase = false
    /// True when macOS refused a shortcut (taken by another app).
    @Published private(set) var registrationFailed = false
    /// True while the app is actually able to watch for the chosen mouse
    /// button. Off means the button can never open the wheel, whatever the
    /// setting says, and the settings screen can say so instead of leaving
    /// the user guessing.
    @Published private(set) var isWatchingMouseButton = false
    /// The last extra mouse button that arrived while the settings screen was
    /// asking. Nil means nothing has arrived yet.
    @Published private(set) var lastMouseButtonSeen: Int?
    /// Set only while the settings screen is on screen.
    private var isReportingMouseButtons = false

    /// Starts and stops reporting which extra mouse buttons arrive. Costs
    /// nothing: it only decides whether the tap that already exists writes
    /// down what it sees.
    func setReportingMouseButtons(_ reporting: Bool) {
        isReportingMouseButtons = reporting
        if !reporting, lastMouseButtonSeen != nil { lastMouseButtonSeen = nil }
        // A tap the system disabled behind our back reads exactly like a
        // button that never arrives, so the state is refreshed on the way in.
        if reporting { syncMouseTap() }
    }

    /// Drives the wheel's arrival and departure: false while the panel is
    /// being placed, true once it is on screen, and false again the moment a
    /// session starts closing, which is what lets the wheel shrink away
    /// instead of blinking out.
    @Published private(set) var visible = false

    private var hotkeys: [UUID: QuickToolHotkey] = [:]
    private var panel: NSPanel?
    private var wheelCenter: CGPoint = .zero
    private var openPointerLocation: CGPoint = .zero
    private var pointerActivated = false
    private var sessionShortcut: GlobalShortcut?
    private var sessionActivationMode = RadialMenuActivationMode.pressOrHold
    private var sessionUsesSuperKey = false
    private var sessionID = 0
    /// Set while a session was summoned by a mouse button and it is still
    /// down; releasing it runs the pointed slice, mirroring the chord.
    private var holdButton: Int64?
    private var mouseTap: CFMachPort?
    private var mouseTapSource: CFRunLoopSource?
    private var eventMonitors: [Any] = []
    private var activationObserver: NSObjectProtocol?
    private var promptedForAccessibility = false
    private let dismissal = PanelDismissal()

    private init() {
        // A filter tap owned by a switched-away login session keeps its place
        // in the chain, so the account on screen waits out this tap's timeout
        // on every extra-button click it makes (issue #1075). Hand the tap
        // back on resign and build it again from preferences on the way in.
        // The open wheel goes with it: this tap is the only thing that sees a
        // held summoner released, so a wheel still up when the tap is handed
        // back would come back stuck in hold phase with no release coming.
        SessionActivity.shared.onChange { [weak self] active in
            if !active { self?.endSession() }
            self?.syncMouseTap()
        }
    }

    var sessionActive: Bool { !stack.isEmpty && !dismissal.isActive }

    private var currentItems: [RadialMenuItem] { stack.last ?? [] }

    // MARK: - Lifecycle

    func syncWithPreferences() {
        // The trackpad tap is recognized by the middle click's contact reader.
        defer { MiddleClickService.shared.syncWithPreferences() }
        let defaults = UserDefaults.standard
        let enabled = AppFeature.radialMenu.isAvailable
            && defaults.bool(forKey: DefaultsKey.radialMenuEnabled)
        guard enabled else {
            suspend()
            registrationFailed = false
            return
        }

        let profiles = RadialMenuSupport.decodeProfiles(
            defaults.data(forKey: DefaultsKey.radialMenuProfiles),
            defaults: defaults
        )

        clearHotkeys()
        var failures = 0
        for index in profiles.indices {
            let profile = profiles[index]
            guard !profile.shortcut.isEmpty, let binding = GlobalShortcut(storageValue: profile.shortcut)
            else { continue }

            let registration = QuickToolHotkey(id: UInt32(index) + 1700)
            registration.onPress = { [weak self] in self?.hotkeyPressed(for: profile) }
            let key = DefaultsKey.radialMenuProfiles + "." + profile.id.uuidString
            if !registration.sync(enabled: true, shortcut: binding, storageKey: key) { failures += 1 }
            hotkeys[profile.id] = registration
        }
        registrationFailed = failures > 0

        syncMouseTap(profiles: profiles)
        // First render of a hosting view costs real time; pay it now so the
        // wheel appears the instant the shortcut fires.
        ensurePanel().contentView?.layoutSubtreeIfNeeded()
    }

    private func clearHotkeys() {
        hotkeys.values.forEach { $0.unregister() }
        hotkeys.removeAll()
    }

    func suspend() {
        clearHotkeys()
        tearDownMouseTap()
        endSession()
        panel = nil
    }

    // MARK: - Mouse button trigger (a tap so the click never also reaches the
    // app under the pointer; alive only while a button is configured, torn
    // down with the feature)

    /// Whether the button tap has a job right now. The feature check is here
    /// rather than only in `syncWithPreferences`, because the resign handler
    /// and the capture row call the sync directly and so never pass that
    /// guard. The capture row wants the tap even with the feature switched
    /// off, so it can tell a button this app cannot see from one that is
    /// simply set to something else.
    private func mouseTapWanted(profiles: [RadialMenuProfile]?) -> Bool {
        let defaults = UserDefaults.standard
        // Asked of the stored buttons alone when the caller has no profiles in
        // hand: this only needs to know whether any wheel is bound to a button,
        // and the full decode pays for every item and icon to answer it.
        let hasAnyButton = profiles.map { list in
            list.contains { RadialMenuMouseTrigger.sanitized($0.mouseButton).buttonNumber != nil }
        } ?? !RadialMenuSupport.claimedMouseButtons(
            defaults.data(forKey: DefaultsKey.radialMenuProfiles),
            defaults: defaults
        ).isEmpty
        let enabled = AppFeature.radialMenu.isAvailable
            && defaults.bool(forKey: DefaultsKey.radialMenuEnabled)
        return (hasAnyButton && enabled) || isReportingMouseButtons
    }

    private func syncMouseTap(profiles: [RadialMenuProfile]? = nil) {
        // Accessibility is asked of the system and not of `Permissions.shared`,
        // whose answer is a poll up to `PermissionPollingSupport.interval` old.
        // The re-arm hands a tap it declines to put back to this sync to be
        // stopped, and a stale grant here would install it straight back.
        guard SessionActivitySupport.tapShouldRun(
            featureWanted: mouseTapWanted(profiles: profiles),
            accessibilityGranted: AXIsProcessTrusted(),
            sessionIsActive: SessionActivity.shared.isActive
        ) else {
            tearDownMouseTap()
            return
        }
        // A tap the system disabled (Accessibility revoked and regranted)
        // never revives on its own; rebuild it instead of keeping the corpse.
        if let mouseTap, !CGEvent.tapIsEnabled(tap: mouseTap) {
            tearDownMouseTap()
        }
        guard mouseTap == nil else { return }
        let mask = (CGEventMask(1) << CGEventType.otherMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.otherMouseUp.rawValue)
        guard let tap = MainHandledTap.create(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<RadialMenuService>.fromOpaque(userInfo).takeUnretainedValue()
                return service.handleMouseTap(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        mouseTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        mouseTapSource = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        if !isWatchingMouseButton { isWatchingMouseButton = true }
    }

    private func tearDownMouseTap() {
        if let mouseTap {
            CGEvent.tapEnable(tap: mouseTap, enable: false)
        }
        MainHandledTap.retire(mouseTap, source: mouseTapSource)
        mouseTap = nil
        mouseTapSource = nil
        if isWatchingMouseButton { isWatchingMouseButton = false }
    }

    private func handleMouseTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // This tap's callback runs on the main run loop, so the session
            // flag is read where it is written. A tap put straight back is a
            // tap put back into whatever session is on screen now, which is
            // the stall the gate exists to end (issue #1075). Accessibility is
            // asked for the same reason as the sync: this tap swallows the
            // click, so a revoked grant has to end it rather than put it back.
            if SessionActivitySupport.tapShouldRun(
                featureWanted: mouseTapWanted(profiles: nil),
                accessibilityGranted: AXIsProcessTrusted(),
                sessionIsActive: SessionActivity.shared.isActive
            ), let mouseTap {
                CGEvent.tapEnable(tap: mouseTap, enable: true)
            } else {
                // Invalidating the port from its own callback stack is unsafe;
                // finish this callback fail-open, then release the tap.
                DispatchQueue.main.async { [weak self] in self?.syncMouseTap() }
            }
            return Unmanaged.passUnretained(event)
        }
        let pressed = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        // While the mouse button shortcuts capture row is listening, the
        // press belongs to it, even this wheel's own summoner: that capture
        // tap swallows the gesture and tells the user the button is taken.
        if MouseButtonShortcutService.isCaptureActive {
            return Unmanaged.passUnretained(event)
        }
        // While the settings screen is asking, every extra button that
        // arrives is reported, so the user can tell a button this app cannot
        // see from one that is simply set to something else. Nothing new
        // watches for it: the tap that is already required does the telling.
        if isReportingMouseButtons, type == .otherMouseDown {
            lastMouseButtonSeen = pressed
        }
        let defaults = UserDefaults.standard
        let button = Int64(pressed)
        // Every press and release of every extra button lands here, so the
        // cheap question comes first: the wheels themselves are decoded only
        // once a press turns out to be a summoner, and only to open one.
        guard RadialMenuSupport.claimedMouseButtons(
            defaults.data(forKey: DefaultsKey.radialMenuProfiles),
            defaults: defaults
        ).contains(button) else {
            return Unmanaged.passUnretained(event)
        }

        // The handler of this tap already runs on the main thread, so
        // acting synchronously keeps a quick click ordered (the down
        // opens the wheel before its own up arrives). The claimed button is
        // the wheel's alone: both halves of every click are consumed, so the
        // app under the pointer never sees half a gesture (the Settings
        // caption promises exactly that).
        if type == .otherMouseDown {
            if sessionActive {
                if !holdPhase { endSession() }
                return nil
            }
            let saved = defaults.data(forKey: DefaultsKey.radialMenuProfiles)
            let profiles = RadialMenuSupport.decodeProfiles(saved, defaults: defaults)
            for profile in profiles where RadialMenuMouseTrigger.sanitized(profile.mouseButton).buttonNumber == button {
                beginSession(for: profile, hold: false, heldButton: button)
                break
            }
        } else if holdPhase && button == holdButton {
            endHoldPhase()
        }
        return nil
    }

    // MARK: - Session

    private func hotkeyPressed(for profile: RadialMenuProfile) {
        // Carbon hot keys never autorepeat, so a press during a session is
        // always the user asking to close, even with the modifiers still
        // held from the summoning chord.
        if sessionActive {
            if activeProfile?.id == profile.id {
                endSession()
                return
            }
            endSession()
        }
        beginSession(for: profile, hold: true)
    }

    /// A four-finger tap: opens the wheel that claims it as a sticky session,
    /// or closes it, like a second press of its shortcut.
    func toggleFromTrackpad() {
        let defaults = UserDefaults.standard
        guard AppFeature.radialMenu.isAvailable,
              defaults.bool(forKey: DefaultsKey.radialMenuEnabled),
              let profile = RadialMenuSupport.decodeProfiles(
                  defaults.data(forKey: DefaultsKey.radialMenuProfiles), defaults: defaults
              ).first(where: \.trackpadTap) else { return }
        if sessionActive {
            let sameWheel = activeProfile?.id == profile.id
            endSession()
            if sameWheel { return }
        }
        beginSession(for: profile, hold: false)
    }

    /// The Settings page's try-it button: a sticky session with the saved
    /// placement, exactly like a quick press of the shortcut.
    func presentPreview(for profile: RadialMenuProfile? = nil) {
        endSession()
        let defaults = UserDefaults.standard
        let profiles = RadialMenuSupport.decodeProfiles(
            defaults.data(forKey: DefaultsKey.radialMenuProfiles),
            defaults: defaults
        )
        let targetProfile = profile ?? profiles.first ?? RadialMenuProfilePreset.general.createProfile()
        beginSession(for: targetProfile, hold: false)
    }

    private func beginSession(for profile: RadialMenuProfile, hold: Bool, heldButton: Int64? = nil) {
        let defaults = UserDefaults.standard
        let items = availableItems(profile.items)
        guard !items.isEmpty else {
            NSSound.beep()
            return
        }
        // Summoned again mid-close, the wheel is taken back rather than left
        // to be emptied by the closing it was already in the middle of.
        dismissal.cancel { forgetSession() }
        // Small and clear until the panel is placed, so the wheel has somewhere
        // to grow from.
        visible = false
        activeProfile = profile
        if RadialMenuSupport.containsNowPlaying(items) {
            let nowPlaying = RadialNowPlayingService.shared
            nowPlaying.dismissDetails()
            nowPlaying.refresh { [weak self] state in self?.nowPlayingState = state }
        } else {
            nowPlayingState = .nothingPlaying
        }

        let activeSessionID = configureHold(profile, requested: hold, button: heldButton, defaults: defaults)
        stack = [items]
        trail = []
        highlightedIndex = nil
        pointerActivated = false
        openPointerLocation = NSEvent.mouseLocation

        presentWheel(atPointer: defaults.bool(forKey: DefaultsKey.radialMenuAtPointer))
        refreshHighlight()
        // On the next turn, so the wheel has been drawn small once and has a
        // state to grow out of.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sessionActive, self.sessionID == activeSessionID else { return }
            self.visible = true
        }
    }

    private func configureHold(_ profile: RadialMenuProfile, requested: Bool, button: Int64?,
                               defaults: UserDefaults) -> Int {
        let key = GlobalShortcut(storageValue: profile.shortcut) ?? .radialMenuDefault
        let mode = RadialMenuActivationMode.sanitized(defaults.string(forKey: DefaultsKey.radialMenuActivationMode))
        let held = mode.startsHeld(requestedHold: requested, hasHeldButton: button != nil,
                                   shortcutHasModifiers: !key.modifiers.isEmpty)
        sessionActivationMode = mode
        sessionShortcut = held && button == nil ? key : nil
        sessionUsesSuperKey = sessionShortcut != nil && SuperKeyService.isEngaged && SuperKeyService.shared.isHeld
        holdButton = held ? button : nil
        holdPhase = held
        sessionID &+= 1
        let token = sessionID
        if sessionUsesSuperKey {
            SuperKeyService.shared.onHoldEnded = { [weak self] released in
                self?.superKeyEnded(released: released, token: token)
            }
        }
        return token
    }

    private func superKeyEnded(released: Bool, token: Int) {
        guard sessionUsesSuperKey && sessionID == token else { return }
        // Stop flagsChanged from consuming this release before the queued callback.
        sessionShortcut = nil
        DispatchQueue.main.async {
            guard self.sessionID == token && self.sessionUsesSuperKey else { return }
            if released { self.endHoldPhase() } else { self.endSession() }
        }
    }

    private func presentWheel(atPointer: Bool) {
        let screen = NSScreen.pointerVisibleFrame
        let center = atPointer ? NSEvent.mouseLocation : CGPoint(x: screen.midX, y: screen.midY)
        wheelCenter = clampedCenter(center, in: screen)
        let side = RadialMenuLayout.panelSize
        let square = NSRect(x: wheelCenter.x - side / 2, y: wheelCenter.y - side / 2, width: side, height: side)
        let panel = ensurePanel()
        panel.setFrame(square, display: false)
        WheelMotion.present(panel)
        installMonitors(for: panel)
    }

    private func endSession() {
        // A closing already under way finishes on its own.
        if dismissal.isActive { return }
        removeMonitors()
        stopTrackingSuperKeyHold()
        guard let panel, panel.isVisible, !stack.isEmpty else {
            forgetSession()
            return
        }
        // The wheel keeps its slices while it shrinks: emptying the stack now
        // would leave a bare disc fading out where a menu used to be.
        visible = false
        dismissal.begin(panel) { [weak self] in self?.forgetSession() }
    }

    /// Everything a session leaves behind, dropped once the wheel is gone.
    private func forgetSession() {
        visible = false
        panel?.orderOut(nil)
        stack = []
        activeProfile = nil
        trail = []
        highlightedIndex = nil
        holdPhase = false
        holdButton = nil
        sessionShortcut = nil
        sessionActivationMode = .pressOrHold
        // A try-it session can run with the feature off; nothing may stay
        // resident for it once the wheel closes.
        if !AppFeature.radialMenu.isAvailable
            || !UserDefaults.standard.bool(forKey: DefaultsKey.radialMenuEnabled) {
            panel = nil
        }
    }

    /// Wheels only show what can actually run today: tools whose feature was
    /// uninstalled in the hub disappear instead of leaving a dead slice.
    private func availableItems(_ items: [RadialMenuItem]) -> [RadialMenuItem] {
        items.compactMap { original in
            switch original.kind {
            case .tool: return original.tool?.isRunnable() == false ? nil : original
            case .quickToggle: return (original.quickToggle?.feature ?? .quickToggles).isAvailable ? original : nil
            case .windowLayout: return AppFeature.windowLayout.isAvailable ? original : nil
            case .submenu:
                let children = availableItems(original.children)
                guard !children.isEmpty else { return nil }
                var branch = original
                branch.children = children
                return branch
            default: return original
            }
        }
    }

    private func clampedCenter(_ wanted: CGPoint, in frame: NSRect) -> CGPoint {
        let half = RadialMenuLayout.panelSize / 2
        guard frame.width > RadialMenuLayout.panelSize,
              frame.height > RadialMenuLayout.panelSize else { return wanted }
        return CGPoint(x: min(max(wanted.x, frame.minX + half), frame.maxX - half),
                       y: min(max(wanted.y, frame.minY + half), frame.maxY - half))
    }

    // MARK: - Selection

    private func refreshHighlight() {
        let pointer = NSEvent.mouseLocation
        if !pointerActivated {
            let dx = pointer.x - openPointerLocation.x
            let dy = pointer.y - openPointerLocation.y
            // Until the pointer really travels, it owns nothing: a trackpad
            // tremor must not erase a highlight the arrow keys picked.
            guard (dx * dx + dy * dy).squareRoot() >= RadialMenuLayout.moveActivationDistance else {
                return
            }
            pointerActivated = true
        }
        let index = RadialMenuGeometry.highlightedIndex(dx: pointer.x - wheelCenter.x,
                                                        dyUp: pointer.y - wheelCenter.y,
                                                        deadZoneRadius: RadialMenuLayout.deadZoneRadius,
                                                        itemCount: currentItems.count)
        if index != highlightedIndex { highlightedIndex = index }
    }

    /// The wheel view's tap. Where the click lands decides: past the wheel's
    /// edge dismisses, the hub steps back, a highlighted slice runs, and the
    /// rest (a slice direction the pointer has not armed yet) does nothing.
    func activatePointer() {
        guard sessionActive else { return }
        let pointer = NSEvent.mouseLocation
        let dx = pointer.x - wheelCenter.x
        let dyUp = pointer.y - wheelCenter.y
        let distance = (dx * dx + dyUp * dyUp).squareRoot()
        if distance > RadialMenuLayout.wheelDiameter / 2 {
            endSession()
        } else if distance < RadialMenuLayout.deadZoneRadius {
            stepBack()
        } else if let index = highlightedIndex {
            select(index)
        }
    }

    func select(_ index: Int) {
        guard sessionActive, currentItems.indices.contains(index) else { return }
        let item = currentItems[index]
        if item.kind == .submenu {
            stack.append(item.children)
            trail.append(item.name)
            highlightedIndex = nil
            // A hold-release over a submenu lands here; browsing children is
            // a sticky affair by nature. Re-arming the pointer keeps a
            // double-click from running the child that happens to sit in the
            // parent slice's direction.
            enterStickyPhase()
            pointerActivated = false
            openPointerLocation = NSEvent.mouseLocation
            return
        }
        endSession()
        run(item)
    }

    /// Esc or a click on the hub: leave the submenu, then the wheel.
    func stepBack() {
        guard sessionActive else { return }
        if stack.count > 1 {
            stack.removeLast()
            trail.removeLast()
            highlightedIndex = nil
            refreshHighlight()
        } else {
            endSession()
        }
    }

    private func rotateHighlight(by delta: Int) {
        let count = currentItems.count
        guard count > 0 else { return }
        let current = highlightedIndex ?? (delta > 0 ? -1 : 0)
        highlightedIndex = ((current + delta) % count + count) % count
    }

    // MARK: - Monitors (session-scoped, removed the moment the wheel closes)

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()

        func local(_ mask: NSEvent.EventTypeMask, _ process: @escaping (NSEvent) -> NSEvent?) {
            if let observer = NSEvent.addLocalMonitorForEvents(matching: mask, handler: process) {
                eventMonitors.append(observer)
            }
        }
        func global(_ mask: NSEvent.EventTypeMask, _ process: @escaping (NSEvent) -> Void) {
            if let observer = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: process) {
                eventMonitors.append(observer)
            }
        }

        local(.keyDown) { [weak self, weak panel] event in
            guard let panel, panel === event.window, let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
        local(.flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event.modifierFlags)
            return event
        }
        let motion = RadialMenuSupport.sessionMoveMask
        local(motion) { [weak self] event in
            self?.pointerMoved()
            return event
        }
        global(motion) { [weak self] _ in self?.pointerMoved() }

        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let dismiss: (NSEvent, Bool) -> Void = { [weak self, weak panel] event, remote in
            guard let self, let panel, panel.isVisible else { return }
            let inside = remote ? event.windowNumber == panel.windowNumber : event.window === panel
            if !inside && !Self.pointerInside(panel) { self.endSession() }
        }
        local(clicks) { event in
            dismiss(event, false)
            return event
        }
        global(clicks) { dismiss($0, true) }

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier
            else { return }
            self.endSession()
        }
    }

    private func removeMonitors() {
        eventMonitors.forEach { NSEvent.removeMonitor($0) }
        eventMonitors = []
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    private static func pointerInside(_ panel: NSPanel) -> Bool {
        panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation)
    }

    private func pointerMoved() {
        guard sessionActive else { return }
        // A chord release can slip past the flags monitor when it lands
        // between the press and the monitor's install; the next pointer move
        // settles it. Button-held sessions end through the tap instead.
        if holdPhase, holdButton == nil { handleFlagsChanged(NSEvent.modifierFlags) }
        refreshHighlight()
    }

    private func handleFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        guard sessionActive, holdPhase, let shortcut = sessionShortcut else { return }
        guard !RadialMenuSupport.shortcutIsStillHeld(
            modifiersHeld: shortcut.requiredModifiersHeld(in: flags),
            superKeyHeld: sessionUsesSuperKey && SuperKeyService.isEngaged
                && SuperKeyService.shared.isHeld
        ) else { return }
        endHoldPhase()
    }

    /// Resolve the summoner release according to the mode captured when this
    /// session opened. Reading it once per session prevents a Settings change
    /// mid-gesture from producing a half-old, half-new interaction.
    private func endHoldPhase() {
        guard sessionActive, holdPhase else { return }
        switch sessionActivationMode.releaseAction(hasSelection: highlightedIndex != nil) {
        case .stayOpen:
            enterStickyPhase()
        case .dismiss:
            endSession()
        case .select:
            guard let index = highlightedIndex else { return }
            select(index)
        }
    }

    private func enterStickyPhase() {
        holdPhase = false
        holdButton = nil
        stopTrackingSuperKeyHold()
    }

    private func stopTrackingSuperKeyHold() {
        guard sessionUsesSuperKey else { return }
        sessionUsesSuperKey = false
        SuperKeyService.shared.onHoldEnded = nil
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        switch key {
        case kVK_Escape: stepBack()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if let highlightedIndex { select(highlightedIndex) }
        case kVK_LeftArrow, kVK_UpArrow, kVK_RightArrow, kVK_DownArrow:
            if sessionActivationMode != .hold { enterStickyPhase() }
            rotateHighlight(by: key == kVK_LeftArrow || key == kVK_UpArrow ? -1 : 1)
        default:
            guard let number = event.charactersIgnoringModifiers?.first?.wholeNumberValue,
                  (1...9).contains(number), currentItems.indices.contains(number - 1) else { return false }
            select(number - 1)
        }
        return true
    }

    // MARK: - Actions

    private func run(_ item: RadialMenuItem) {
        switch item.kind {
        case .app, .file:
            let path = (item.payload as NSString).expandingTildeInPath
            let target = URL(fileURLWithPath: path)
            if item.kind == .app {
                NSWorkspace.shared.openApplication(at: target, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    if error != nil { DispatchQueue.main.async { NSSound.beep() } }
                }
            } else if FileManager.default.fileExists(atPath: path) {
                NSWorkspace.shared.open(target)
            } else {
                NSSound.beep()
            }
        case .url:
            guard let text = RadialMenuSupport.normalizedURL(item.payload), let url = URL(string: text) else { return }
            NSWorkspace.shared.open(url)
        case .shortcut, .media:
            let post: () -> Void
            if let key = item.mediaKey {
                guard key != .nowPlaying else {
                    RadialNowPlayingService.shared.presentDetails(at: wheelCenter)
                    return
                }
                post = { Self.postMediaKey(key) }
            } else if item.kind == .shortcut, let binding = GlobalShortcut(storageValue: item.payload) {
                post = { Self.postShortcut(binding) }
            } else { return }
            postWhenModifiersReleased(attempt: 0) { post() }
        case .tool:
            if let tool = item.tool { run(tool) }
        case .quickToggle:
            if let toggle = item.quickToggle { run(toggle) }
        case .windowLayout:
            if let layout = item.windowLayoutAction { run(layout) }
        case .submenu: return
        }
    }

    private func run(_ tool: RadialMenuTool) {
        guard tool.isRunnable() else { return }
        // The same beat the quick panel gives screen-touching tools, so the
        // wheel is really gone before anything captures or presents.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            switch tool {
            case .screenshot: ScreenshotService.shared.capture()
            case .screenRecorder: ScreenRecorderService.shared.toggle()
            case .colorPicker: ColorSamplerService.shared.pick()
            case .screenOCR: ScreenTextService.shared.capture()
            case .micMute: MicMuteService.shared.toggle()
            case .clipboardHistory: ClipboardHistoryService.shared.showHistoryWindow()
            case .quickLauncher: QuickLauncherService.shared.show()
            case .cameraPreview: CameraPreviewService.shared.show()
            case .scratchpad: ScratchpadService.shared.show()
            case .shelf: ShelfService.shared.summon()
            case .cleaner: Self.openSettings(at: .cleaner)
            case .uninstaller: Self.openSettings(at: .uninstaller)
            case .appUpdates:
                AppUpdatesService.shared.check()
                Self.openSettings(at: .appUpdates)
            case .cleaningMode: CleaningModeManager.shared.activate()
            case .keepAwake: KeepAwakeManager.shared.toggle()
            }
        }
    }

    private static func openSettings(at page: SettingsPage) {
        SettingsRouter.shared.page = page
        appDelegate()?.openSettingsWindow()
    }

    private func run(_ action: RadialMenuQuickToggle) {
        guard action.feature.isAvailable else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let toggles = QuickTogglesService.shared
            switch action {
            case .darkMode: toggles.toggleDarkMode()
            case .emptyTrash: toggles.emptyTrash()
            case .quitAllApps: toggles.showQuitApps()
            case .ejectDisks: toggles.ejectAllDisks()
            case .hiddenFiles: toggles.toggleHiddenFiles()
            case .desktopIcons: toggles.toggleDesktopIcons()
            case .lockScreen: toggles.lockScreen()
            case .displayOff: toggles.turnDisplayOff()
            case .screenSaver: toggles.startScreenSaver()
            }
        }
    }

    private func run(_ action: WindowLayoutAction) {
        guard AppFeature.windowLayout.isAvailable, ensureAccessibilityPermission() else { return }
        // Let the non-activating wheel disappear before resolving the window
        // that was active behind it, matching the delay used by visual tools.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if case .failure = WindowLayoutService.shared.apply(action) { NSSound.beep() }
        }
    }

    // MARK: - Accessibility-gated actions (asked once and in context)

    private func ensureAccessibilityPermission() -> Bool {
        guard AXIsProcessTrusted() else {
            if promptedForAccessibility {
                NSSound.beep()
            } else {
                promptedForAccessibility = true
                Permissions.shared.requestAccessibility()
            }
            return false
        }
        return true
    }

    /// Waits for the summoning chord to leave the keyboard before posting, or
    /// the synthetic key merges with the still-held modifiers (checked every
    /// 15 ms for up to ~1.5 s, with an extra beat once clean).
    private func postWhenModifiersReleased(attempt: Int, then post: @escaping () -> Void) {
        guard ensureAccessibilityPermission() else { return }
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl])
        if held.isEmpty || attempt >= 100 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: post)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
            self?.postWhenModifiersReleased(attempt: attempt + 1, then: post)
        }
    }

    private static func postShortcut(_ shortcut: GlobalShortcut) {
        guard let keyDown = CGEvent(keyboardEventSource: nil,
                                    virtualKey: CGKeyCode(shortcut.keyCode), keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil,
                                  virtualKey: CGKeyCode(shortcut.keyCode), keyDown: false)
        else { return }
        // The flags a real press carries, so a shortcut on an arrow or an F
        // key is recognised beyond the app in front as well (issue #401).
        keyDown.flags = shortcut.syntheticEventFlags
        keyUp.flags = shortcut.syntheticEventFlags
        keyDown.post(tap: .cghidEventTap)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            keyUp.post(tap: .cghidEventTap)
        }
    }

    /// Posts the aux-button pair the physical media keys produce, so whatever
    /// player owns the media keys reacts exactly as if F8 was pressed.
    private static func postMediaKey(_ key: RadialMenuMediaKey) {
        guard let auxKeyType = key.auxKeyType else { return }
        postAuxKey(auxKeyType, down: true)
        postAuxKey(auxKeyType, down: false)
    }

    private static func postAuxKey(_ type: Int32, down: Bool) {
        let stateFlags: NSEvent.ModifierFlags = down
            ? NSEvent.ModifierFlags(rawValue: 0xA00)
            : NSEvent.ModifierFlags(rawValue: 0xB00)
        let data1 = (Int(type) << 16) | ((down ? 0xA : 0xB) << 8)
        guard let event = NSEvent.otherEvent(with: .systemDefined,
                                             location: .zero,
                                             modifierFlags: stateFlags,
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: 0,
                                             context: nil,
                                             subtype: 8,
                                             data1: data1,
                                             data2: -1)
        else { return }
        event.cgEvent?.post(tap: .cghidEventTap)
    }

    // MARK: - Panel

    /// Borderless panels refuse key status by default, and the wheel wants it
    /// for Esc, arrows, digits and the hold-release detection.
    private final class KeyableWheelPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let size = RadialMenuLayout.panelSize
        let panel = KeyableWheelPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                                      styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered,
                                      defer: false)
        panel.title = AppInfo.name
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentViewController = NSHostingController(rootView: RadialMenuView())
        self.panel = panel
        return panel
    }
}

/// The wheel's own arrival and departure. Reduce Motion is the only switch
/// over it: this is how the menu opens now, not a preference.
private enum WheelMotion {
    static var isEnabled: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Ordered while still transparent, so the wheel is never seen at full
    /// strength for a frame before the fade starts.
    static func present(_ panel: NSPanel) {
        panel.ignoresMouseEvents = false
        guard isEnabled else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            panel.makeKey()
            return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    /// Fades out, then hands back so the caller can order the panel away:
    /// only the caller knows whether a new session claimed it meanwhile.
    ///
    /// The keyboard is given back on the first frame, not the last. This panel
    /// takes key status without activating the app, and closing it is usually
    /// the prelude to typing into whatever is underneath; a window that is
    /// only fading out must not eat that. Ordering out and straight back in is
    /// what drops key status, and the pair lands in a single commit, so
    /// nothing blinks.
    static func dismiss(_ panel: NSPanel, completion: @escaping () -> Void) {
        guard isEnabled, panel.isVisible else {
            completion()
            return
        }
        if panel.isKeyWindow {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        panel.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { completion() }
    }
}

/// The bookkeeping a fading wheel needs: only one closing at a time, and a
/// closing that a new summon overtook must never order the panel away
/// underneath it.
final class PanelDismissal {
    /// True while the panel is only a picture: its monitors and its keyboard
    /// are already gone, so the wheel counts as closed from here.
    private(set) var isActive = false
    private var token = 0

    /// Fades the panel away and orders it out, then runs `finish` once, unless
    /// a new session claimed the panel first.
    func begin(_ panel: NSPanel, finish: @escaping () -> Void) {
        isActive = true
        token &+= 1
        let started = token
        WheelMotion.dismiss(panel) { [weak self] in
            guard let self, self.isActive, self.token == started else { return }
            self.isActive = false
            panel.orderOut(nil)
            finish()
        }
    }

    /// A new summon takes the panel back, so the closing it interrupted
    /// finishes here and now instead of landing on the new one.
    func cancel(finish: () -> Void) {
        guard isActive else { return }
        isActive = false
        token &+= 1
        finish()
    }
}
