// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Centralised queued action results, Finder permissions and disk decisions.

import AppKit

/// Everything the quick toggles tab can do. Raw values are storage ids for
/// the user's order and the per-item visibility keys.
enum QuickToggleAction: String, PanelOrderItem, Identifiable {
    // Case order is the default panel order: the appearance switch leads
    // because it is the tab's headline action (issue request). Quit all sits
    // next to Empty the Trash (issue #855).
    case darkMode, keyboardLight, micMute, emptyTrash, quitAllApps, ejectDisks, hiddenFiles,
         desktopIcons, lockScreen, displayOff, screenSaver

    var id: String { rawValue }

    var feature: AppFeature {
        switch self {
        case .micMute: return .micMute
        case .quitAllApps: return .quitApps
        default: return .quickToggles
        }
    }
}

/// One-click system actions, all on demand: nothing runs, observes or polls
/// while the panel is closed. Each action reports a short-lived state so the
/// row can show progress and the outcome.
final class QuickTogglesService: ObservableObject {
    static let shared = QuickTogglesService()

    enum RunState: Equatable {
        case running, failed
        /// The action needs an Automation consent the user declined; the row
        /// turns into a permission prompt until the grant shows up.
        case needsPermission
    }

    @Published private(set) var states: [QuickToggleAction: RunState] = [:]
    @Published private(set) var shortcutRegistrationFailed = false
    @Published private(set) var othersShortcutRegistrationFailed = false
    @Published private(set) var quitAllExceptions: [String] = []

    private let workQueue = DispatchQueue(label: "com.yqsoftware.utilities.quick-toggles", qos: .userInitiated)
    private let hotkey = QuickToolHotkey(id: 63)
    private let othersHotkey = QuickToolHotkey(id: 62)

    private init() {
        hotkey.onPress = { [weak self] in self?.showQuitApps(scope: .all) }
        othersHotkey.onPress = { [weak self] in self?.showQuitApps(scope: .allExceptFront) }
        reloadQuitAllExceptions()
    }

    func state(for action: QuickToggleAction) -> RunState? {
        states[action]
    }

    func syncWithPreferences() {
        let available = quitAppsAvailable
        func failed(_ key: QuickToolHotkey, enabledBy flag: String, storedIn name: String,
                    fallback: GlobalShortcut) -> Bool {
            let enabled = available && UserDefaults.standard.bool(forKey: flag)
            let shortcut = GlobalShortcut.saved(for: name, fallback: fallback)
            return !key.sync(enabled: enabled, shortcut: shortcut, storageKey: name)
        }
        shortcutRegistrationFailed = failed(hotkey, enabledBy: DefaultsKey.quitAppsShortcutEnabled,
                                            storedIn: DefaultsKey.quitAppsShortcut, fallback: .quitAllDefault)
        othersShortcutRegistrationFailed = failed(othersHotkey, enabledBy: DefaultsKey.quitAppsExceptFrontShortcutEnabled,
                                                  storedIn: DefaultsKey.quitAppsExceptFrontShortcut,
                                                  fallback: .quitAllExceptFrontDefault)
        if !available {
            hotkey.unregister()
            othersHotkey.unregister()
            QuitAppsPanelController.shared.close()
        }
        reloadQuitAllExceptions()
    }

    // MARK: - Current system state (read on demand, never observed)

    var hiddenFilesShown: Bool {
        finderFlag(QuickTogglesSupport.showAllFilesKey, default: false)
    }

    /// Current system appearance, read from the same WindowServer switch the
    /// toggle flips; nil when the symbol is unavailable.
    var systemAppearanceIsDark: Bool? {
        Self.appearanceTheme?.get()
    }

    var desktopIconsShown: Bool {
        finderFlag(QuickTogglesSupport.createDesktopKey, default: true)
    }

    func ejectableVolumeCount() -> Int {
        Self.ejectableVolumeURLs().count
    }

    // MARK: - Appearance (issue #205)

    /// Flips the system between light and dark mode through the WindowServer,
    /// the same switch System Settings flips: instant, system wide and with
    /// no Automation consent involved. The symbol is resolved lazily and
    /// guarded; without it the row reports the failure instead of crashing.
    func toggleDarkMode() {
        guard available, beginRun(.darkMode) else { return }
        guard let theme = Self.appearanceTheme else {
            finishRun(.darkMode, state: .failed)
            return
        }
        theme.set(!theme.get())
        finishRun(.darkMode, state: nil)
    }

    // MARK: - Trash

    /// Asks first (emptying is permanent), then tells the Finder to empty
    /// the Trash. Runs on the main thread up to the confirmation; the Apple
    /// Event goes to the work queue.
    func emptyTrash() {
        guard available, states[.emptyTrash] != .running else { return }
        let strings = FeatureStrings.quickToggles(L10n.shared.language)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = strings.emptyTrashConfirmTitle
        alert.informativeText = strings.emptyTrashConfirmMessage
        alert.addButton(withTitle: strings.emptyTrashConfirmButton)
        alert.addButton(withTitle: L10n.shared.s.uninstallerCancel)
        let island = NotchService.shared.presentationWindow
        let fromIsland = island?.isVisible == true
            && (NSApp.currentEvent?.window === island || NSApp.keyWindow === island)
        // The menu panel waits behind this confirmation as it does behind its
        // other ones, so a click in another app meanwhile does not close it
        // under the alert. A hold that was already in place stays as it was.
        let interaction = PanelInteractionState.shared
        let heldBefore = interaction.isPresentingPopoverModal
        interaction.isPresentingPopoverModal = true
        defer { interaction.isPresentingPopoverModal = heldBefore }
        guard NotchIslandAlert.run(alert, above: fromIsland ? island : nil) == .alertFirstButtonReturn else { return }
        emptyTrashConfirmed()
    }

    /// The variant for surfaces that already asked in their own words (the
    /// command bar confirms inline); emptying is still permanent.
    func emptyTrashConfirmed() {
        runAppleScript(.emptyTrash,
                       target: .finder,
                       source: QuickTogglesSupport.emptyTrashSource)
    }

    // MARK: - Quit apps (issue #855)

    /// Opens the Quit apps window. `scope` only decides which batch button
    /// Return presses; the list and both buttons are always there.
    func showQuitApps(scope: QuitAppsScope = .all) {
        guard quitAppsAvailable else { return }
        QuitAppsPanelController.shared.show(scope: scope, frontmostPID: frontmostAppPID())
    }

    /// Soft quit only: `terminate()`, never `forceTerminate()`, so unsaved
    /// document sheets still appear. Finder, Phone, YQUtilities, any app the user
    /// listed as an exception and `keepingPID` are left alone.
    func quitAllApps(keepingPID: pid_t?) {
        guard quitAppsAvailable, beginRun(.quitAllApps) else { return }
        defer { finishRun(.quitAllApps, state: nil) }
        let running = NSWorkspace.shared.runningApplications
        let selected = QuickTogglesSupport.batchQuitTargets(running.map(Self.candidate),
                                                           exceptions: Set(quitAllExceptions),
                                                           keepingPID: keepingPID)
        let requested = Set(selected)
        for app in running {
            if requested.contains(app.processIdentifier) { _ = app.terminate() }
        }
    }

    /// Asks one app to quit, exceptions included: picking its row is explicit.
    func quitApp(pid: pid_t) -> Bool {
        guard quitAppsAvailable,
              let app = NSRunningApplication(processIdentifier: pid),
              let bundleID = app.bundleIdentifier,
              !QuickTogglesSupport.yqutilitiesBundleIdentifiers.contains(bundleID) else { return false }
        return app.terminate()
    }

    private static func candidate(_ app: NSRunningApplication) -> QuitAppsCandidate {
        QuitAppsCandidate(pid: app.processIdentifier,
                          bundleIdentifier: app.bundleIdentifier,
                          activationPolicyRawValue: app.activationPolicy.rawValue,
                          isTerminated: app.isTerminated)
    }

    /// Preserve the app in front, or the source remembered before our panel
    /// took focus. An unrelated visible window is not a safe substitute.
    func frontmostAppPID() -> pid_t? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID {
            return front.processIdentifier
        }
        return (NSApp.delegate as? AppDelegate)?.panelActivationSourcePID
    }

    func addQuitAllException(_ bundleID: String) {
        let bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty, !quitAllExceptions.contains(bundleID) else { return }
        var list = QuickTogglesSupport.sanitizedQuitAllExceptions(quitAllExceptions)
        list.append(bundleID)
        UserDefaults.standard.set(list, forKey: DefaultsKey.quitAppsKeptApps)
        reloadQuitAllExceptions()
    }

    func removeQuitAllException(_ bundleID: String) {
        guard !isMandatoryQuitAllException(bundleID) else { return }
        let list = QuickTogglesSupport.sanitizedQuitAllExceptions(
            quitAllExceptions.filter { $0 != bundleID })
        UserDefaults.standard.set(list, forKey: DefaultsKey.quitAppsKeptApps)
        reloadQuitAllExceptions()
    }

    func isMandatoryQuitAllException(_ bundleID: String) -> Bool {
        Defaults.mandatoryAutoQuitExceptionBundleIDs.contains(bundleID)
    }

    private func reloadQuitAllExceptions() {
        let raw = UserDefaults.standard.stringArray(forKey: DefaultsKey.quitAppsKeptApps) ?? []
        let sanitized = QuickTogglesSupport.sanitizedQuitAllExceptions(raw)
        if raw != sanitized {
            UserDefaults.standard.set(sanitized, forKey: DefaultsKey.quitAppsKeptApps)
        }
        quitAllExceptions = sanitized
    }

    // MARK: - Finder flags

    /// Writes the Finder preference and restarts the Finder to apply it;
    /// launchd brings it right back with the new value in effect.
    func toggleHiddenFiles() {
        toggleFinderFlag(.hiddenFiles,
                         key: QuickTogglesSupport.showAllFilesKey,
                         to: !hiddenFilesShown)
    }

    func toggleDesktopIcons() {
        toggleFinderFlag(.desktopIcons,
                         key: QuickTogglesSupport.createDesktopKey,
                         to: !desktopIconsShown)
    }

    // MARK: - Disks

    /// Safely ejects every external volume, the on-demand cousin of the disk
    /// monitor's "Eject all". Enumerated fresh on each click, so the action
    /// never keeps a disk list alive.
    func ejectAllDisks() {
        enqueue(.ejectDisks) {
            var result: RunState?
            // Keep trying after a failure. A sibling on the same disk may
            // already be gone by the time its turn arrives.
            for volume in Self.ejectableVolumeURLs() {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: volume) }
                catch {
                    if Self.isMounted(volume) { result = .failed }
                }
            }
            return result
        }
    }

    // MARK: - Screen

    /// The same immediate lock as the system's own shortcut. The symbol is
    /// resolved lazily and guarded; when it is unavailable the screen saver
    /// path stands in (with a password required, it locks too).
    func lockScreen() {
        guard available else { return }
        if let lock = Self.lockScreenFunction {
            _ = lock()
        } else {
            startScreenSaver()
        }
    }

    func turnDisplayOff() {
        enqueue(.displayOff) {
            Shell.run("/usr/bin/pmset", ["displaysleepnow"]).status == 0 ? nil : .failed
        }
    }

    func startScreenSaver() {
        guard available else { return }
        let url = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
        NSWorkspace.shared.openApplication(at: url,
                                           configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - Permission refresh

    /// Clears a stale "needs permission" mark once the grant shows up in
    /// System Settings, so the row goes back to being clickable. Called when
    /// the list appears; checked off the main thread (the AE check blocks).
    func refreshPermissionStates() {
        // A grant is shared by all actions using the same Automation target.
        let waiting = states.compactMap { $0.value == .needsPermission ? $0.key : nil }
        guard !waiting.isEmpty else { return }
        workQueue.async {
            for action in waiting {
                guard let target = Self.automationTarget(for: action),
                      Permissions.automationStatus(for: target) == .granted else { continue }
                DispatchQueue.main.async {
                    guard self.states[action] == .needsPermission else { return }
                    self.states[action] = nil
                }
            }
        }
    }

    // MARK: - Internals

    private var available: Bool {
        AppFeature.quickToggles.isAvailable
    }

    private var quitAppsAvailable: Bool {
        AppFeature.quitApps.isAvailable
    }

    private static func automationTarget(for action: QuickToggleAction) -> Permissions.AutomationTarget? {
        switch action {
        case .emptyTrash: return .finder
        default: return nil
        }
    }

    private func enqueue(_ action: QuickToggleAction, work: @escaping () -> RunState?) {
        guard available, beginRun(action) else { return }
        workQueue.async {
            let result = work()
            self.finishRun(action, state: result, resets: result != .needsPermission)
        }
    }

    private func runAppleScript(_ action: QuickToggleAction,
                                target: Permissions.AutomationTarget,
                                source: String) {
        enqueue(action) {
            // An undetermined grant must reach the system prompt.
            guard Permissions.automationStatus(for: target) != .denied else { return .needsPermission }
            let response = AppleScriptRunner.runDetailed(source)
            if response.ok { return nil }
            return QuickTogglesSupport.isPermissionError(response.errorNumber) ? .needsPermission : .failed
        }
    }

    private func toggleFinderFlag(_ action: QuickToggleAction, key: String, to value: Bool) {
        enqueue(action) {
            let domain = QuickTogglesSupport.finderDomain as CFString
            CFPreferencesSetAppValue(key as CFString, value as CFBoolean, domain)
            CFPreferencesAppSynchronize(domain)
            return self.restartFinder() ? nil : .failed
        }
    }

    /// The Finder only reads these preferences at launch, so it has to
    /// restart. When the Finder Automation grant is already in (the Trash
    /// and cut and paste share it), the restart is polite: a regular quit
    /// followed by our own relaunch, which keeps launchd out of it and
    /// avoids its "running in background" churn. Without the grant, or when
    /// the Finder will not quit (an operation in progress), the classic
    /// killall does it; never prompts either way. Work-queue only: the exit
    /// poll blocks.
    private func restartFinder() -> Bool {
        guard Permissions.automationStatus(for: .finder) == .granted,
              AppleScriptRunner.runDetailed(QuickTogglesSupport.quitFinderSource).ok,
              waitForFinderExit() else {
            return Shell.run("/usr/bin/killall", ["Finder"]).status == 0
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        NSWorkspace.shared.openApplication(at: finder, configuration: configuration)
        return true
    }

    private func waitForFinderExit() -> Bool {
        var remaining = 30
        while remaining > 0 {
            guard Shell.run("/usr/bin/pgrep", ["-x", "Finder"]).status == 0 else { return true }
            usleep(100_000)
            remaining -= 1
        }
        return false
    }

    /// Marks the action as running; a second click while it runs is ignored.
    private func beginRun(_ action: QuickToggleAction) -> Bool {
        guard states[action] != .running else { return false }
        setState(action, .running)
        return true
    }

    /// Success clears the state right away (the row itself is the feedback,
    /// no caption flash); a failure shows briefly, a permission mark stays.
    private func finishRun(_ action: QuickToggleAction, state: RunState?, resets: Bool = true) {
        setState(action, state)
        guard state != nil, resets else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            guard let self, self.states[action] == state else { return }
            self.states[action] = nil
        }
    }

    /// Applies synchronously on the main thread so beginRun's double-click
    /// guard reads the value it just wrote.
    private func setState(_ action: QuickToggleAction, _ state: RunState?) {
        if Thread.isMainThread {
            states[action] = state
        } else {
            DispatchQueue.main.async {
                self.states[action] = state
            }
        }
    }

    private func finderFlag(_ key: String, default defaultValue: Bool) -> Bool {
        let value = CFPreferencesCopyAppValue(key as CFString,
                                              QuickTogglesSupport.finderDomain as CFString)
        return QuickTogglesSupport.finderFlag(value, default: defaultValue)
    }

    private static func ejectableVolumeURLs() -> [URL] {
        let keys: Set<URLResourceKey> = [
            .volumeIsInternalKey, .volumeIsRemovableKey,
            .volumeIsEjectableKey, .volumeIsLocalKey,
            .volumeIsRootFileSystemKey,
            .volumeNameKey,
            .volumeLocalizedNameKey,
            .volumeUUIDStringKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]) else { return [] }
        let saved = UserDefaults.standard.stringArray(forKey: DefaultsKey.diskEjectExcludedVolumes) ?? []
        let exclusions = Set(saved.map { $0.lowercased() })
        return urls.filter { url in
            guard let flags = try? url.resourceValues(forKeys: keys) else { return false }
            return offersEjection(at: url, flags: flags, excluding: exclusions)
        }
    }

    private static func offersEjection(at url: URL, flags: URLResourceValues, excluding: Set<String>) -> Bool {
        // A missing bus flag is normal for disk images. Locality needs
        // positive confirmation and a missing root flag falls back to path.
        let root = flags.volumeIsRootFileSystem ?? (url.path == "/")
        let label = flags.volumeLocalizedName ?? flags.volumeName ?? url.lastPathComponent
        return QuickTogglesSupport.shouldOfferEject(
            isInternal: flags.volumeIsInternal == true,
            isRemovable: flags.volumeIsRemovable == true,
            isEjectable: flags.volumeIsEjectable == true,
            isLocal: flags.volumeIsLocal == true,
            isRootFileSystem: root,
            volumeName: label, volumeUUID: flags.volumeUUIDString,
            mountPath: url.path, excludedVolumes: excluding)
    }

    /// Whether a volume is still on the mount table, asked only after an eject
    /// reported a problem. A list we cannot read answers yes, so a real failure
    /// is never swallowed.
    private static func isMounted(_ url: URL) -> Bool {
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                                               options: []) else { return true }
        return urls.contains { $0.path == url.path }
    }

    /// SACLockScreenImmediate from the login framework, resolved once and
    /// guarded: a missing symbol just means the screen saver fallback.
    private static let lockScreenFunction: (@convention(c) () -> Int32)? = {
        let path = "/System/Library/PrivateFrameworks/login.framework/login"
        guard let handle = dlopen(path, RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
    }()

    private typealias AppearanceGet = @convention(c) () -> Bool
    private typealias AppearanceSet = @convention(c) (Bool) -> Void

    /// The WindowServer's appearance switch (SkyLight), resolved once and
    /// guarded like the lock above. Stable across many macOS releases; if it
    /// ever leaves, toggleDarkMode degrades to a visible failure.
    private static let appearanceTheme: (get: AppearanceGet, set: AppearanceSet)? = {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let handle = dlopen(path, RTLD_LAZY),
              let getSymbol = dlsym(handle, "SLSGetAppearanceThemeLegacy"),
              let setSymbol = dlsym(handle, "SLSSetAppearanceThemeLegacy") else { return nil }
        return (unsafeBitCast(getSymbol, to: AppearanceGet.self),
                unsafeBitCast(setSymbol, to: AppearanceSet.self))
    }()
}
