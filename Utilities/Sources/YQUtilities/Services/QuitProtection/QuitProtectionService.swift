// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Rebuilt shortcut routing and confirmation scheduling.
// YQ Software Solutions, 2026-12-20. Share switcher invalidation of pending confirmations and swallowed releases.

import AppKit
import CoreGraphics
import Combine

/// Guards only Command-Q and Command-W. The tap deliberately passes every
/// unrelated event without consulting the main app or Accessibility APIs.
final class QuitProtectionService: ObservableObject {
    static let shared = QuitProtectionService()

    @Published private(set) var isRunning = false
    @Published private(set) var revision = 0

    private struct Pending {
        let shortcut: QuitProtectionShortcut
        let event: CGEvent
        let mode: QuitProtectionMode
        let targetProcessIdentifier: pid_t?
        let switcherSessionGeneration: UInt64
    }

    private static let syntheticMarker = OwnKeyEvent.quitProtectionMarker
    private let tapCreation: EventTap.Creation
    private var eventTap: EventTap?
    private var activationObserver: NSObjectProtocol?
    // A press can have one deadline. Only a hold needs a run-loop timer
    // whose fire date drives the progress HUD.
    private enum Deadline {
        case hold(Timer)
        case expiry(DispatchWorkItem)

        func cancel() {
            switch self {
            case .hold(let timer): timer.invalidate()
            case .expiry(let work): work.cancel()
            }
        }
    }

    private var deadline: Deadline?
    private var holdTimer: Timer? {
        guard case .hold(let timer) = deadline else { return nil }
        return timer
    }
    private var pending: Pending?
    private var swallowShortcut: QuitProtectionShortcut?
    private var nativeSwitcherSessionActive = false
    private var frontmostBundleIdentifier: String?
    private var frontmostProcessIdentifier: pid_t?
    private let hud = QuitProtectionHUD()

    private init(tapCreation: EventTap.Creation = .live) {
        self.tapCreation = tapCreation
        SessionActivity.shared.onChange { [weak self] _ in
            self?.syncWithPreferences()
        }
    }

    func syncWithPreferences() {
        let enabled = AppFeature.quitWindowProtection.isAvailable
            && isEnabledForAnyShortcut
        guard SessionActivitySupport.tapShouldRun(
            featureWanted: enabled,
            accessibilityGranted: AXIsProcessTrusted(),
            sessionIsActive: SessionActivity.shared.isActive
        ) else {
            stop()
            return
        }
        start()
    }

    var isEnabledForAnyShortcut: Bool {
        configuration(for: .quit).enabled || configuration(for: .close).enabled
    }

    func exceptions(for shortcut: QuitProtectionShortcut) -> [String] {
        (UserDefaults.standard.array(forKey: exceptionsKey(for: shortcut)) as? [String] ?? [])
            .filter { !$0.isEmpty }
            .sorted()
    }

    func addException(_ bundleIdentifier: String, for shortcut: QuitProtectionShortcut) {
        let values = exceptions(for: shortcut)
        guard !bundleIdentifier.isEmpty, !values.contains(bundleIdentifier) else { return }
        saveExceptions((values + [bundleIdentifier]).sorted(), for: shortcut)
    }

    func removeException(_ bundleIdentifier: String, for shortcut: QuitProtectionShortcut) {
        saveExceptions(exceptions(for: shortcut).filter { $0 != bundleIdentifier }, for: shortcut)
    }

    private func saveExceptions(_ values: [String], for shortcut: QuitProtectionShortcut) {
        UserDefaults.standard.set(values, forKey: exceptionsKey(for: shortcut))
        revision += 1
        syncWithPreferences()
    }

    // MARK: Lifecycle

    private func start() {
        if let current = eventTap {
            // A tap the window server refused has ended its lifetime but stays
            // here until its deferred teardown runs, and the session coming
            // back is exactly what makes the re-arm refused. A resync in that
            // gap has to install instead of treating the feature as running.
            guard !current.isActive else { return }
            stop()
        }
        guard installTap() else { return }
        isRunning = true
        let frontmost = NSWorkspace.shared.frontmostApplication
        frontmostBundleIdentifier = frontmost?.bundleIdentifier
        frontmostProcessIdentifier = frontmost?.processIdentifier
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self?.applicationDidActivate(app)
        }
    }

    private func applicationDidActivate(_ app: NSRunningApplication) {
        if let pending, pending.targetProcessIdentifier != app.processIdentifier {
            cancelPending()
        }
        // The native switcher activates an app only as its session ends, and
        // a click on one of its icons ends it with Command still held.
        nativeSwitcherSessionActive = false
        frontmostBundleIdentifier = app.bundleIdentifier
        frontmostProcessIdentifier = app.processIdentifier
    }

    private func stop() {
        cancelPending()
        swallowShortcut = nil
        nativeSwitcherSessionActive = false

        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil

        eventTap?.stop()
        eventTap = nil
        isRunning = false
    }

    /// Releases the tap, its observer and any press in flight, for callers
    /// outside this type.
    func suspend() { stop() }

    private func installTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            | CGEventMask(1 << CGEventType.keyUp.rawValue)
            | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let tap = EventTap(
            mask: mask,
            creation: tapCreation,
            onRearmRefused: { [weak self] in self?.tapWasRefused($0) },
            handler: { [weak self] type, event in
                guard let self else { return Unmanaged.passUnretained(event) }
                return self.handle(type: type, event: event)
            },
            rearm: { [weak self] in
                // The key up that ends the swallow, or the release of Command
                // that closes the native switcher, may be among the events
                // missed while the tap was off.
                self?.forgetHeldKeysAfterDisable()
                let enabled = AppFeature.quitWindowProtection.isAvailable
                    && (self?.isEnabledForAnyShortcut ?? false)
                return SessionActivitySupport.tapShouldRun(
                    featureWanted: enabled,
                    accessibilityGranted: AXIsProcessTrusted(),
                    sessionIsActive: SessionActivity.shared.isActive
                )
            }
        )
        guard tap.install() else { return false }
        eventTap = tap
        return true
    }

    /// Drops what the tap was watching for a key it will never see released.
    private func forgetHeldKeysAfterDisable() {
        swallowShortcut = nil
        nativeSwitcherSessionActive = false
        cancelPending()
    }

    /// The shared tap refused to re-arm and tore itself down: release it before
    /// asking again. A resync that arrived in the gap may already have replaced
    /// it, and that tap is left alone.
    private func tapWasRefused(_ tap: EventTap) {
        guard eventTap === tap else { return }
        stop()
        syncWithPreferences()
    }

    // MARK: Event routing

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let passthrough = Unmanaged.passUnretained(event)
        guard isRunning, !isSynthetic(event) else { return passthrough }

        // Track the Dock's chord before consulting our own switcher. Ordinary
        // typing never needs either a layout lookup or a switcher query.
        let command = event.flags.contains(.maskCommand)
        if !command {
            nativeSwitcherSessionActive = false
            guard hasPressInFlight else { return passthrough }
        } else if type == .keyDown {
            updateNativeSwitcher(event)
        }
        guard !deferToSwitcherIfNeeded() else { return passthrough }

        switch type {
        case .keyDown:
            if consumeKeyDown(event) { return nil }
        case .keyUp:
            if hasPressInFlight, consumeRelease(Key(event).shortcut) { return nil }
        case .flagsChanged:
            if !command && pending != nil { cancelPending() }
        default:
            break
        }
        return passthrough
    }

    private func updateNativeSwitcher(_ event: CGEvent) {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if opensNativeSwitcher(keyCode: code, flags: event.flags) {
            nativeSwitcherSessionActive = true
        } else if code == 53 {
            nativeSwitcherSessionActive = false
        } else if nativeSwitcherSessionActive {
            nativeSwitcherSessionActive = GlobalShortcut.layoutKeyLabel(for: code, usesCommand: true) != "."
        }
    }

    /// Read only the two app-switcher rows on Command key downs. Both the
    /// combination and its enabled state can change while this tap is running;
    /// ordinary typing, key releases and modifier changes never query the table.
    private func opensNativeSwitcher(keyCode: Int64, flags: CGEventFlags) -> Bool {
        QuitProtectionSupport.opensNativeSwitcher(
            keyCode: keyCode, flags: flags,
            entries: SymbolicHotKeys.entries(for: QuitProtectionSupport.nativeAppSwitcherIDs))
    }

    /// Resolve the layout once per candidate event. A Command label, when
    /// available, takes precedence over the unmodified character.
    private struct Key {
        let code: Int64
        let label: String?
        let character: String?
        let flags: CGEventFlags

        init(_ event: CGEvent) {
            code = event.getIntegerValueField(.keyboardEventKeycode)
            label = GlobalShortcut.layoutKeyLabel(for: code, usesCommand: true)
            character = label == nil ? NSEvent(cgEvent: event)?.charactersIgnoringModifiers : nil
            flags = event.flags
        }

        var shortcut: QuitProtectionShortcut? {
            QuitProtectionShortcut.allCases.first {
                QuitProtectionSupport.matchesKey(keyCharacter: character, keyCode: code,
                                                 commandLabel: label, shortcut: $0)
            }
        }

        func isBare(_ shortcut: QuitProtectionShortcut) -> Bool {
            QuitProtectionSupport.isBaseShortcut(
                keyCharacter: character, keyCode: code, commandLabel: label,
                command: flags.contains(.maskCommand), control: flags.contains(.maskControl),
                option: flags.contains(.maskAlternate), shift: flags.contains(.maskShift),
                shortcut: shortcut)
        }

        func matches(_ shortcut: QuitProtectionShortcut, with modifier: QuitProtectionExtraModifier) -> Bool {
            QuitProtectionSupport.isExtraShortcut(
                keyCharacter: character, keyCode: code, commandLabel: label,
                command: flags.contains(.maskCommand), control: flags.contains(.maskControl),
                option: flags.contains(.maskAlternate), shift: flags.contains(.maskShift),
                shortcut: shortcut, extraModifier: modifier)
        }
    }

    /// A confirmation either belongs to the original press or to a fresh
    /// modified chord. The latter can be used without pressing bare Q/W first.
    private enum Action {
        case pass, wait
        case complete(Pending)
        case modified(QuitProtectionExtraModifier)
    }

    private func action(for shortcut: QuitProtectionShortcut, key: Key, at timestamp: UInt64,
                        configuration: QuitProtectionConfiguration) -> Action {
        if configuration.mode == .extraModifier,
           key.matches(shortcut, with: configuration.extraModifier) {
            return .modified(configuration.extraModifier)
        }
        guard key.isBare(shortcut) else { return .pass }
        guard configuration.mode == .doublePress, let first = pending,
              first.mode == .doublePress, first.shortcut == shortcut,
              QuitProtectionSupport.isWithinDoublePressInterval(
                firstTimestamp: first.event.timestamp, secondTimestamp: timestamp,
                intervalMilliseconds: configuration.doublePressIntervalMilliseconds)
        else { return .wait }
        return .complete(first)
    }

    private func consumeKeyDown(_ event: CGEvent) -> Bool {
        if pending != nil, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
            cancelPending()
            return true
        }

        guard event.flags.contains(.maskCommand) || hasPressInFlight else { return false }
        let key = Key(event)
        let shortcut = key.shortcut
        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if let swallowShortcut, repeating || shortcut == swallowShortcut { return true }
        if let pending, pending.shortcut != shortcut { cancelPending() }
        guard let shortcut,
              let settings = protection(for: shortcut, in: frontmostBundleIdentifier) else { return false }
        if repeating && key.flags.contains(.maskCommand) { return true }

        switch action(for: shortcut, key: key, at: event.timestamp, configuration: settings) {
        case .pass:
            return false
        case .wait:
            beginPending(shortcut: shortcut, configuration: settings, event: event)
        case .complete(let first):
            complete(first, with: event)
        case .modified(let modifier):
            cancelPending()
            swallowShortcut = shortcut
            confirm(shortcut: shortcut, event: event, targetProcessIdentifier: frontmostProcessIdentifier,
                    removing: modifier)
        }
        return true
    }

    private func consumeRelease(_ shortcut: QuitProtectionShortcut?) -> Bool {
        guard let shortcut else { return false }
        if swallowShortcut == shortcut {
            swallowShortcut = nil
            return true
        }
        guard let pending, pending.shortcut == shortcut else { return false }
        // Only a double press spans a release of the letter key.
        if pending.mode != .doublePress { cancelPending() }
        return true
    }

    // MARK: Confirmation state

    /// A session may begin and end without this tap seeing a key: the
    /// switcher can swallow it first. Invalidate old confirmations by the
    /// existing session generation, not by panel visibility or notifications.
    private func deferToSwitcherIfNeeded() -> Bool {
        let ownership = AppSwitcher.shared.keyboardInputOwnership
        if ownership.isOwned { nativeSwitcherSessionActive = false }
        let reserved = ownership.isOwned || nativeSwitcherSessionActive
        if hasPressInFlight, reserved || pending.map({ $0.switcherSessionGeneration != ownership.generation }) == true {
            discardConfirmation()
        }
        return reserved
    }

    private func discardConfirmation() {
        cancelPending()
        swallowShortcut = nil
    }

    private func beginPending(shortcut: QuitProtectionShortcut,
                              configuration: QuitProtectionConfiguration, event: CGEvent) {
        deadline?.cancel()
        pending = Pending(shortcut: shortcut, event: event, mode: configuration.mode,
                          targetProcessIdentifier: frontmostProcessIdentifier,
                          switcherSessionGeneration: AppSwitcher.shared.keyboardInputOwnership.generation)

        // These intervals have already been sanitised when reading preferences.
        if configuration.mode == .hold {
            let timer = Timer.scheduledTimer(withTimeInterval: configuration.holdDurationMilliseconds / 1_000,
                                             repeats: false) { [weak self] _ in self?.completeHold() }
            deadline = .hold(timer)
        } else {
            // The extra 100 ms only delays dismissal. CGEvent timestamps
            // still decide whether the second press arrived in time.
            let mode = configuration.mode
            let delay = mode == .doublePress ? (configuration.doublePressIntervalMilliseconds + 100) / 1_000 : 1.5
            let work = DispatchWorkItem { [weak self] in
                guard self?.pending?.mode == mode else { return }
                self?.cancelPending()
            }
            deadline = .expiry(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        showHUD(for: shortcut, configuration: configuration)
    }

    private func completeHold() {
        guard !deferToSwitcherIfNeeded(), let press = pending, press.mode == .hold else { return }
        complete(press, with: press.event)
    }

    private func complete(_ press: Pending, with event: CGEvent) {
        cancelPending()
        swallowShortcut = press.shortcut
        confirm(shortcut: press.shortcut, event: event,
                targetProcessIdentifier: press.targetProcessIdentifier,
                switcherSessionGeneration: press.switcherSessionGeneration)
    }

    private func cancelPending() {
        deadline?.cancel()
        deadline = nil
        pending = nil
        hud.hide()
    }

    // MARK: Preferences and presentation

    private func protection(for shortcut: QuitProtectionShortcut,
                            in bundleIdentifier: String?) -> QuitProtectionConfiguration? {
        let settings = configuration(for: shortcut)
        guard settings.enabled, QuitProtectionSupport.scopeAllows(
            settings.scope, bundleIdentifier: bundleIdentifier, exceptions: settings.exceptions
        ) else { return nil }
        return settings
    }

    private func configuration(for shortcut: QuitProtectionShortcut) -> QuitProtectionConfiguration {
        let defaults = UserDefaults.standard
        let enabledKey = shortcut == .quit ? DefaultsKey.quitProtectionQuitEnabled : DefaultsKey.quitProtectionCloseEnabled
        let modeKey = shortcut == .quit ? DefaultsKey.quitProtectionQuitMode : DefaultsKey.quitProtectionCloseMode
        let holdKey = shortcut == .quit ? DefaultsKey.quitProtectionQuitHoldDurationMs : DefaultsKey.quitProtectionCloseHoldDurationMs
        let doubleKey = shortcut == .quit ? DefaultsKey.quitProtectionQuitDoubleIntervalMs : DefaultsKey.quitProtectionCloseDoubleIntervalMs
        let modifierKey = shortcut == .quit ? DefaultsKey.quitProtectionQuitExtraModifier : DefaultsKey.quitProtectionCloseExtraModifier
        let scopeKey = shortcut == .quit ? DefaultsKey.quitProtectionQuitScope : DefaultsKey.quitProtectionCloseScope
        let feedbackKey = shortcut == .quit ? DefaultsKey.quitProtectionQuitShowFeedback : DefaultsKey.quitProtectionCloseShowFeedback
        return QuitProtectionConfiguration(
            enabled: defaults.bool(forKey: enabledKey),
            mode: QuitProtectionSupport.modeFor(defaults.string(forKey: modeKey)),
            holdDurationMilliseconds: QuitProtectionSupport.sanitizedHoldDuration(defaults.double(forKey: holdKey)),
            doublePressIntervalMilliseconds: QuitProtectionSupport.sanitizedDoublePressInterval(defaults.double(forKey: doubleKey)),
            extraModifier: QuitProtectionSupport.extraModifierFor(defaults.string(forKey: modifierKey)),
            scope: QuitProtectionSupport.scopeFor(defaults.string(forKey: scopeKey)),
            exceptions: exceptions(for: shortcut),
            showFeedback: defaults.bool(forKey: feedbackKey)
        )
    }

    private func exceptionsKey(for shortcut: QuitProtectionShortcut) -> String {
        shortcut == .quit ? DefaultsKey.quitProtectionQuitExceptions : DefaultsKey.quitProtectionCloseExceptions
    }

    private func showHUD(for shortcut: QuitProtectionShortcut, configuration: QuitProtectionConfiguration) {
        guard configuration.showFeedback else { return }
        let strings = FeatureStrings.quitProtection(L10n.shared.language)
        let title: String
        switch configuration.mode {
        case .extraModifier:
            let chord = modifierSymbol(configuration.extraModifier) + shortcut.symbol
            title = String(format: strings.extraHUDFormat(for: shortcut), chord)
        case .hold:
            title = String(format: strings.holdHUDFormat(for: shortcut), shortcut.symbol)
        case .doublePress:
            title = String(format: strings.doubleHUDFormat(for: shortcut), shortcut.symbol)
        }
        hud.show(title: title, detail: strings.cancelHint, holdDeadline: holdTimer?.fireDate)
    }

    // MARK: Selection confirmation

    /// What the switcher needs to confirm a protected Q or W on its own. It
    /// acts on the item it has selected rather than on the frontmost app, so
    /// the tap above deliberately yields and cannot answer for it.
    struct SelectionConfirmation {
        let intervalMilliseconds: Double
        let showsFeedback: Bool
    }

    /// Nil when this shortcut is unprotected for that app, which leaves the
    /// switcher's immediate behavior exactly as it was.
    func selectionConfirmation(for shortcut: QuitProtectionShortcut,
                               bundleIdentifier: String?) -> SelectionConfirmation? {
        guard AppFeature.quitWindowProtection.isAvailable,
              let settings = protection(for: shortcut, in: bundleIdentifier) else { return nil }
        return SelectionConfirmation(intervalMilliseconds: settings.doublePressIntervalMilliseconds,
                                     showsFeedback: settings.showFeedback)
    }

    /// The same panel the tap uses, so both places ask for the second press
    /// in the same words and the same place.
    func showSelectionHUD(for shortcut: QuitProtectionShortcut, on screen: NSScreen?) {
        let strings = FeatureStrings.quitProtection(L10n.shared.language)
        hud.show(title: String(format: strings.doubleHUDFormat(for: shortcut), shortcut.character.uppercased()),
                 detail: strings.cancelHint,
                 on: screen)
    }

    func hideSelectionHUD() { hud.hide() }

    private func modifierSymbol(_ modifier: QuitProtectionExtraModifier) -> String {
        switch modifier {
        case .shift: return "⇧"
        case .option: return "⌥"
        case .control: return "⌃"
        }
    }

    // MARK: Event helpers

    /// A press this service took over: either waiting for the confirmation
    /// that lets it through, or waiting for the release that closes it. Both
    /// make the keys that follow this service's business.
    private var hasPressInFlight: Bool { pending != nil || swallowShortcut != nil }

    private func isSynthetic(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker
    }

    private func confirm(shortcut: QuitProtectionShortcut,
                         event: CGEvent,
                         targetProcessIdentifier: pid_t?,
                         removing modifier: QuitProtectionExtraModifier? = nil,
                         switcherSessionGeneration: UInt64? = nil) {
        let ownership = AppSwitcher.shared.keyboardInputOwnership
        guard !ownership.isOwned, !nativeSwitcherSessionActive,
              switcherSessionGeneration.map({ $0 == ownership.generation }) ?? true else {
            discardConfirmation()
            return
        }
        let targetApp = targetProcessIdentifier.flatMap(NSRunningApplication.init(processIdentifier:))
        let targetBundleIdentifier = targetApp?.bundleIdentifier ?? frontmostBundleIdentifier
        if QuitProtectionSupport.usesNativeQuitRequest(for: shortcut,
                                                      bundleIdentifier: targetBundleIdentifier,
                                                      confirmedWithExtraModifier: modifier != nil),
           requestQuit(targetProcessIdentifier: targetProcessIdentifier) {
            return
        }
        postSyntheticPress(from: event, removing: modifier)
    }

    @discardableResult
    private func requestQuit(targetProcessIdentifier: pid_t?) -> Bool {
        guard let targetProcessIdentifier,
              let app = NSRunningApplication(processIdentifier: targetProcessIdentifier)
        else { return false }
        return app.terminate()
    }

    private static func flag(for modifier: QuitProtectionExtraModifier) -> CGEventFlags {
        switch modifier {
        case .control: return .maskControl
        case .option: return .maskAlternate
        case .shift: return .maskShift
        }
    }

    private func postSyntheticPress(from event: CGEvent, removing modifier: QuitProtectionExtraModifier?) {
        guard let down = event.copy() else { return }
        let flags = modifier.map { event.flags.subtracting(Self.flag(for: $0)) } ?? event.flags
        func post(_ copy: CGEvent) {
            copy.flags = flags
            copy.setIntegerValueField(.eventSourceUserData, value: Self.syntheticMarker)
            copy.post(tap: .cghidEventTap)
        }
        post(down)
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        if let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) {
            post(up)
        }
    }
}
