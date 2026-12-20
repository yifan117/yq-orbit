// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Separate selection, focus retries and pending close decisions.

import AppKit
import ApplicationServices

private let switcherAXPressedNotification = "AXPressed"

/// Shared by the pending writes of one window selection. A later click or
/// keystroke belongs to the user even when no other YQUtilities activation ran.
/// The queued work owns this guard; its monitors disappear with the last pass.
final class SwitcherActivationWriteGuard {
    private let lock = NSLock()
    private var active = true
    private var monitors: [Any] = []
    private let startedAt = ProcessInfo.processInfo.systemUptime

    init() {
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.observe(event)
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.observe(event)
            return event
        }
        monitors = [global, local].compactMap { $0 }
    }

    var isActive: Bool { lock.withLock { active } }

    func invalidate() {
        lock.withLock { active = false }
    }

    private func observe(_ event: NSEvent) {
        guard event.timestamp > startedAt,
              let cgEvent = event.cgEvent,
              cgEvent.getIntegerValueField(.eventSourceUnixProcessID)
                != Int64(ProcessInfo.processInfo.processIdentifier) else { return }
        // Ignore the event that selected the window and our own activation or
        // Space-travel events. Neither local nor global monitoring consumes input.
        invalidate()
    }

    deinit {
        let monitors = monitors
        if Thread.isMainThread {
            monitors.forEach(NSEvent.removeMonitor)
        } else {
            DispatchQueue.main.async { monitors.forEach(NSEvent.removeMonitor) }
        }
    }
}

/// A confirmation or a delayed press must still address the same app and
/// renderer. Either process can be replaced under the same PID.
struct SwitcherCloseTarget {
    let item: SwitcherItem
    let app: NSRunningApplication
    private let owner: NSRunningApplication

    static func targets(for items: [SwitcherItem]) -> [String: Self] {
        var processes: [pid_t: NSRunningApplication] = [:]
        func process(_ pid: pid_t) -> NSRunningApplication? {
            if let existing = processes[pid] { return existing }
            let app = NSRunningApplication(processIdentifier: pid)
            processes[pid] = app
            return app
        }
        var targets: [String: Self] = [:]
        for item in items {
            guard let app = process(item.pid), let owner = process(item.windowOwnerPID) else { continue }
            targets[item.id] = Self(item: item, app: app, owner: owner)
        }
        return targets
    }

    func matches(_ other: SwitcherItem) -> Bool {
        item.id == other.id && item.windowID == other.windowID
            && item.pid == other.pid && item.windowOwnerPID == other.windowOwnerPID
    }

    func matches(_ other: SwitcherCloseTarget) -> Bool {
        matches(other.item) && app.isEqual(other.app) && owner.isEqual(other.owner)
    }

    var isCurrent: Bool {
        func running(_ app: NSRunningApplication, at pid: pid_t) -> Bool {
            guard app.processIdentifier == pid, !app.isTerminated,
                  let current = NSRunningApplication(processIdentifier: pid)
            else { return false }
            return current.processIdentifier == pid && !current.isTerminated && app.isEqual(current)
        }
        if let windowID = item.windowID,
           WindowActivator.windowExistsForClose(windowID: windowID, ownerPID: item.windowOwnerPID,
                                                verifyPublished: true) != true { return false }
        return running(app, at: item.pid)
            && (item.pid == item.windowOwnerPID || running(owner, at: item.windowOwnerPID))
    }
}

/// Brings a switcher selection to the front: unminimizes if needed, makes the
/// exact window the app's focused/main Accessibility window and activates the
/// owning app. The initial exact-window path fronts the window synchronously,
/// then performs remote Accessibility focus off the keyboard callback.
enum WindowActivator {
    private static let focusRetryDelay = WindowFocusHistory.switchConfirmationInterval
    private static let fullscreenFocusRetryDelays: [TimeInterval] = [0.18, 0.38, 0.68]
    fileprivate static let activationAXQueue = DispatchQueue(label: "com.yqsoftware.utilities.switcher-activation-ax",
                                                               qos: .userInitiated)
    /// Reads of another process run here. A read can wait for the whole
    /// Accessibility timeout of an app that does not answer, and it never
    /// changes what the user sees. Keeping it off the write lane is what stops
    /// a stalled read of the previous switch from standing in front of the
    /// next switch's first focus.
    ///
    /// The lane is serial on purpose. The observations of one activation have
    /// an order — the initial minimized observation answers before the passes
    /// that compare against it — and a serial lane keeps that order without
    /// a second mechanism. The price is that a stalled read holds up the next
    /// activation's observations, never its first focus.
    fileprivate static let activationObservationQueue = DispatchQueue(
        label: "com.yqsoftware.utilities.switcher-activation-observation",
        qos: .userInitiated)
    private static let activationMainQueue = DispatchQueue.main
    private static var pendingMinimizeRestore: SwitcherWindowMinimizeRestore?
    private static var pendingWindowClose: SwitcherPendingWindowClose?
    fileprivate static var windowCloseGeneration: UInt64 = 0
    private static let activationLock = NSLock()
    private static var activationGeneration: UInt64 = 0
    private static var activationGenerationsByPID: [pid_t: UInt64] = [:]

    /// Runs one observation on the observation lane. The caller keeps the
    /// decision that follows on the main thread and the writes that follow
    /// the decision on the write lane.
    fileprivate static func runObservation(_ work: @escaping () -> Void) {
        activationObservationQueue.async(execute: work)
    }

    static func activate(_ item: SwitcherItem,
                         retry: Bool = true,
                         sourceWasFullscreen: Bool = false,
                         sourcePID: pid_t? = nil,
                         handoffSourcePID: pid_t? = nil,
                         sourceWindowID: CGWindowID? = nil,
                         sourceWindowOwnerPID: pid_t? = nil,
                         windowServerSnapshot: SwitcherWindowServerSnapshot? = nil) {
        let generation = supersedePendingActivations(for: item.pid)
        // The source window is staged behind the target once per activation.
        // The state belongs to this generation: a later activation starts with
        // an unstaged source.
        let stagingState = SwitcherSourceStagingState(generation: generation)

        if item.pid == ProcessInfo.processInfo.processIdentifier {
            activateOwnWindow(item)
            return
        }

        guard let app = NSRunningApplication(processIdentifier: item.pid) else {
            return
        }
        // Only the delayed focus guards may treat a caller's handoff app as
        // the source. The minimize restore, source staging and Space hops stay
        // limited to the App Switcher session source.
        let retrySourcePID = SwitcherSupport.focusRetrySourcePID(
            sessionSourcePID: sourcePID,
            handoffSourcePID: handoffSourcePID,
            targetPID: item.pid
        )
        let windowOwnerPID = item.windowOwnerPID

        // Unhiding an app that is not hidden still brings every one of its
        // windows forward (measured on macOS 27.2), so a window selection
        // raised its siblings before fronting the window (issue #1503).
        let appIsHidden = app.isHidden
        if appIsHidden { app.unhide() }
        let activationPlan = SwitcherSupport.activationPlan(
            targetsSpecificWindow: item.windowID != nil
        )
        guard let windowID = item.windowID else {
            openWindowlessApp(app, pid: item.pid, plan: activationPlan, source: retrySourcePID,
                              retries: retry && sourceWasFullscreen, generation: generation)
            return
        }
        // The list's own answer is a hint, not evidence. The state is read
        // fresh on every switch, including when the list already said the
        // window is minimized: the list was taken when the switch began, and
        // the user can have restored the window since. Only an answer that
        // came back "restored" can count as restored; a state neither source
        // can answer falls back to the list instead of becoming an answer.
        let itemReportedMinimized = item.isMinimized
        // One Accessibility element for the target window, shared by the
        // steps of this activation: the minimized-state read, the
        // minimize/restore observer and the window preparation all need the
        // very same window, and an app answers its window list once per
        // copy. The element is resolved for the exact window id and lives
        // inside this activation only.
        let targetWindow = SwitcherActivationTargetWindow(windowID: windowID) {
            targetWindowElement(windowID: windowID,
                                pid: windowOwnerPID)
        }
        let liveMinimizedRead = activationMinimizedState(target: targetWindow,
                                                         pid: windowOwnerPID)
        let liveMinimizedState = liveMinimizedRead.state
        let targetStartedMinimized = liveMinimizedState ?? itemReportedMinimized
        // A window parked on a Space that is not visible cannot be reached by
        // the Accessibility passes below; the hop travels there first and then
        // runs the same focus pass on arrival (issue #339). A minimized window
        // keeps its Accessibility element and can be deminiaturized directly
        // on the regular path without relying on Space shortcuts being enabled.
        let spaceHopStarted = !targetStartedMinimized
            && SpaceHop.beginIfNeeded(windowID: windowID,
                                      appPID: item.pid,
                                      windowOwnerPID: windowOwnerPID,
                                      sourcePID: sourcePID,
                                      app: app)
        if spaceHopStarted {
            return
        }
        // Keep the baseline before prepare/front. A current all-ID query can
        // validate the earlier complete owner map without copying every
        // window's properties again. Any new ID or missing target falls back.
        let fullscreen = sourceWasFullscreen || item.isFullscreen
        func baseline() -> Set<CGWindowID> {
            guard retry || fullscreen else { return [] }
            if !fullscreen, !targetStartedMinimized, let windowServerSnapshot,
               let live = SpaceWindowBridge.allWindowIDs(),
               let ids = windowServerSnapshot.activationWindowIDs(
                   ownerPID: windowOwnerPID, targetWindowID: windowID, currentWindowIDs: live) {
                return ids
            }
            return windowIDs(ownerPID: windowOwnerPID, options: .optionAll)
        }
        let knownWindowIDs = baseline()
        watchTargetMinimizeIfNeeded(windowID: windowID,
                                    targetPID: item.pid,
                                    targetWindowOwnerPID: windowOwnerPID,
                                    sourcePID: sourcePID,
                                    sourceWindowID: sourceWindowID,
                                    sourceWindowOwnerPID: sourceWindowOwnerPID,
                                    activationPlan: activationPlan,
                                    generation: generation,
                                    targetWindow: targetWindow)
        // Preparing a minimized window here would deminiaturize it while its
        // app is still in the background. The window server shows the
        // restoring window above the old app, then drops it beneath that app
        // again until activation, which reads as a flash. Leave the window
        // alone: the exact-window front below activates its app, and the
        // focus pass restores and focuses the window once the app is front.
        if !targetStartedMinimized {
            prepareWindowForActivation(windowID: windowID, pid: windowOwnerPID,
                                       generation: generation,
                                       target: targetWindow)
        }
        let writeGuard = SwitcherActivationWriteGuard()
        func observeTarget() -> SwitcherWindowFocusRetryState {
            let state = SwitcherWindowFocusRetryState(
                targetWindowID: windowID, targetStartedMinimized: targetStartedMinimized,
                targetWasObservedRestored: liveMinimizedState == false, knownWindowIDs: knownWindowIDs)
            scheduleInitialMinimizedStateObservation(state, windowID: windowID,
                                                     pid: windowOwnerPID, generation: generation)
            return state
        }

        // Fullscreen transitions need an observation before fronting and at
        // least one delayed pass. Ordinary switches stage the source first.
        let earlyObservation = fullscreen ? observeTarget() : nil
        activateApp(app, plan: activationPlan, windowID: windowID, windowOwnerPID: windowOwnerPID,
                    generation: generation, writeGuard: writeGuard)
        if !fullscreen {
            scheduleSourceStaging(
                targetWindowID: windowID, targetPID: item.pid, targetWindowOwnerPID: windowOwnerPID,
                sourcePID: sourcePID, sourceWindowID: sourceWindowID, sourceWindowOwnerPID: sourceWindowOwnerPID,
                activationPlan: activationPlan, generation: generation, writeGuard: writeGuard,
                stagingState: stagingState, observedFrontmostPID: nil)
            guard retry else { return }
        }
        let delays = fullscreen ? (retry ? fullscreenFocusRetryDelays : [fullscreenFocusRetryDelays[0]])
                                : [focusRetryDelay]
        FocusPasses(windowID: windowID, targetPID: item.pid, owner: windowOwnerPID,
                    sourcePID: sourcePID, retrySourcePID: retrySourcePID, sourceWindowID: sourceWindowID,
                    sourceWindowOwnerPID: sourceWindowOwnerPID, state: earlyObservation ?? observeTarget(),
                    stagingState: stagingState, plan: activationPlan, generation: generation,
                    writeGuard: writeGuard, delays: delays, stopOnFocus: !fullscreen).schedule(0)
    }

    static func activate(pid: pid_t,
                         windowID: CGWindowID?,
                         appName: String,
                         retry: Bool = true,
                         handoffSourcePID: pid_t? = nil) {
        let item: SwitcherItem
        if let windowID {
            item = .window(id: windowID, title: appName, appName: appName,
                           pid: pid, isOnScreen: true, frame: .zero)
        } else {
            item = .appOnly(appName: appName, pid: pid)
        }
        activate(item, retry: retry, handoffSourcePID: handoffSourcePID)
    }

    /// Why a focused-window read ended the way it did. The Accessibility
    /// error is the one the read already produced, so naming it costs no
    /// extra query.
    private enum FocusedWindowOutcome {
        /// No query was made: the process is not trusted for Accessibility.
        case notReadUntrusted
        /// The query was made and the app answered with an error.
        case readFailed
        /// The query succeeded and the app reported no focused window.
        case noFocusedWindow
        /// The app reported a focused element that names no window.
        case noWindowID
        /// The query succeeded and named a window.
        case focusedWindow
    }

    private struct FocusedWindowReading {
        let windowID: CGWindowID?
        let axError: AXError?
        let outcome: FocusedWindowOutcome
    }

    static func focusedWindowID(for pid: pid_t) -> CGWindowID? {
        focusedWindowReading(for: pid).windowID
    }

    /// The single focused-window read every caller shares. It keeps the
    /// Accessibility error and the reason a read came back empty, so a log
    /// can report what was observed without asking the app a second time.
    private static func focusedWindowReading(for pid: pid_t) -> FocusedWindowReading {
        guard AXIsProcessTrusted() else {
            return FocusedWindowReading(windowID: nil, axError: nil, outcome: .notReadUntrusted)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.35)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value)
        guard result == .success else {
            return FocusedWindowReading(windowID: nil, axError: result, outcome: .readFailed)
        }
        guard let value,
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return FocusedWindowReading(windowID: nil, axError: result, outcome: .noFocusedWindow)
        }
        let window = value as! AXUIElement
        guard let windowID = AXWindowResolver.windowID(for: window) else {
            return FocusedWindowReading(windowID: nil, axError: result, outcome: .noWindowID)
        }
        return FocusedWindowReading(windowID: windowID, axError: result, outcome: .focusedWindow)
    }

    /// A window can still be under the pointer and even be reported as
    /// focused after its app has removed it from the window list. Read the
    /// list without the resolver's main-window or remote-element fallbacks.
    static func readFocusWindows(for ownerPID: pid_t,
                                 completion: @escaping (CGWindowID?, Set<CGWindowID>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            func sample() -> (CGWindowID?, Set<CGWindowID>) {
                guard ownerPID > 0, ownerPID != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted()
                else { return (nil, []) }
                let app = AXUIElementCreateApplication(ownerPID)
                var value: CFTypeRef?
                guard AXUIElementSetMessagingTimeout(app, 0.25) == .success,
                      AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
                      let windows = value as? [AXUIElement] else { return (nil, []) }
                let listed = Set(windows.compactMap(AXWindowResolver.windowID(for:)))
                let reading = focusedWindowReading(for: ownerPID)
                // A lost-focus record can leave no key window. An unreadable
                // focus must never authorise a transfer.
                switch reading.outcome {
                case .focusedWindow, .noFocusedWindow: return (reading.windowID, listed)
                default: return (reading.windowID, reading.axError == .noValue ? listed : [])
                }
            }
            let (focus, ids) = sample()
            DispatchQueue.main.async { completion(focus, ids) }
        }
    }

    static func windowIsMinimized(windowID: CGWindowID,
                                  pid: pid_t) -> Bool {
        windowMinimizedState(windowID: windowID, pid: pid) == true
    }

    /// Undo only a verified work-area constraint from the preview's Dock hold.
    static func restoreFrameAfterDockHold(_ item: SwitcherItem, original: CGRect,
                                         heldVisibleFrame: CGRect) {
        guard Permissions.shared.accessibility, let windowID = item.windowID else { return }
        let app = AXUIElementCreateApplication(item.windowOwnerPID)
        AXUIElementSetMessagingTimeout(app, 0.35)
        guard let window = axElement(windowID: windowID, in: app, pid: item.windowOwnerPID),
              !boolAttribute(window, "AXFullScreen", default: true),
              minimizedState(of: window) == false else { return }
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, CFGetTypeID(positionValue) == AXValueGetTypeID(),
              let sizeValue, CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
              DockPreviewFrameSupport.wasConstrained(CGRect(origin: origin, size: size),
                                                     original: original, visibleFrame: heldVisibleFrame)
        else { return }
        origin = original.origin
        size = original.size
        guard let position = AXValueCreate(.cgPoint, &origin),
              let dimensions = AXValueCreate(.cgSize, &size) else { return }
        let suspension = EnhancedUserInterfaceSuspension.suspend(forAppOf: window)
        defer { suspension?.resume() }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
    }

    /// The Accessibility element of one window of an app, resolved for the
    /// exact window id.
    ///
    /// The list read keeps the 350 ms the rest of the activation path uses.
    /// A shorter bound made a slow app give up on the shared resolution and
    /// then pay the same wait again when preparation asked for the list a
    /// second time, so the element is resolved once at this timeout instead.
    private static func targetWindowElement(windowID: CGWindowID,
                                            pid: pid_t) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        // Observation runs before a hop and on every focus retry. Leave the
        // remote scan to an explicit window action instead of repeating it here.
        return axElement(windowID: windowID,
                         in: axApp)
    }

    /// The fresh minimized state of an activation target, and where it came
    /// from.
    ///
    /// The window server answers this without the other app's help, so an
    /// ordinary target never waits on the Accessibility of an app that is busy
    /// answering something else. That read used to hold the main thread for
    /// as long as the app took, which was the longest wait between the
    /// release of the shortcut and the first focus. When the window server has
    /// no answer the app's own Accessibility still reads the state, with its
    /// permission and unresolved semantics unchanged: an answer that cannot
    /// be resolved stays unknown. The state is always read fresh, never taken
    /// from the switcher's own older item.
    static func activationMinimizedState(target: SwitcherActivationTargetWindow,
                                         pid: pid_t)
        -> (state: Bool?, source: SwitcherMinimizedStateSource) {
        if let state = SpaceWindowBridge.minimizedState(of: target.windowID) {
            return (state, .windowServer)
        }
        let reading = windowMinimizedState(target: target, pid: pid)
        return (reading.state, .accessibility)
    }

    /// Three-state minimized check for callers that must distinguish a window
    /// reported as restored from one that could not be resolved or queried.
    static func windowMinimizedState(windowID: CGWindowID,
                                     pid: pid_t) -> Bool? {
        let target = SwitcherActivationTargetWindow(windowID: windowID) {
            targetWindowElement(windowID: windowID,
                                pid: pid)
        }
        return windowMinimizedState(target: target, pid: pid).state
    }

    /// The same check for a target whose element is shared with the other
    /// steps of the same activation. The window lookup and the attribute
    /// read are timed apart, so a slow answer is told apart from a slow list
    /// and a slow id lookup.
    static func windowMinimizedState(target: SwitcherActivationTargetWindow,
                                     pid: pid_t)
        -> (state: Bool?, element: AXUIElement?) {
        guard Permissions.shared.accessibility else { return (nil, nil) }
        guard let axWindow = target.element() else {
            return (nil, nil)
        }
        let state = minimizedState(of: axWindow)
        return (state, axWindow)
    }

    /// Moves a window's top-left corner to a global Accessibility point.
    ///
    /// Our own windows are refused rather than special-cased: reading this
    /// process's own Accessibility tree from the main thread is the one call
    /// that can deadlock, and YQUtilities has no Dock icon to drag a preview
    /// from in the first place.
    @discardableResult
    static func setWindowOrigin(_ origin: CGPoint, windowID: CGWindowID, pid: pid_t) -> Bool {
        guard Permissions.shared.accessibility,
              pid != ProcessInfo.processInfo.processIdentifier else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard let axWindow = axElement(windowID: windowID, in: axApp, pid: pid) else { return false }
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(axWindow, kAXPositionAttribute as CFString, value) == .success
    }

    /// Puts a window where a drag dropped it. Every window takes the same four
    /// steps in the same order whatever state it was in, because a drop that
    /// stops to check on a minimized window feels like a different gesture from
    /// a drop that does not. Un-minimizing a window that is already out returns
    /// immediately, so the step costs one attribute read.
    ///
    /// The position goes on before the window is restored: the restore then
    /// ends at the drop point rather than flying to the window's old place.
    @discardableResult
    static func place(_ item: SwitcherItem, origin: CGPoint, pointer: CGPoint) -> Bool {
        guard Permissions.shared.accessibility,
              let windowID = item.windowID,
              item.windowOwnerPID != ProcessInfo.processInfo.processIdentifier
        else { return false }
        let pid = item.windowOwnerPID

        if item.isAppHidden {
            NSRunningApplication(processIdentifier: item.pid)?.unhide()
        }
        let placed = setWindowOrigin(origin, windowID: windowID, pid: pid)
        SpaceWindowBridge.moveToVisibleSpace(windowID, near: pointer)
        setWindowMinimized(false, windowID: windowID, pid: pid)
        return placed
    }

    /// Hands the keyboard to a window a drag just placed. Dropping a window
    /// somewhere is a request to use it, and the app-level activation that
    /// follows raises the app without saying which of its windows the user was
    /// pointing at.
    static func focusPlacedWindow(_ item: SwitcherItem) {
        guard let windowID = item.windowID,
              item.windowOwnerPID != ProcessInfo.processInfo.processIdentifier
        else { return }
        SpaceWindowBridge.frontWindow(windowID, ownerPID: item.windowOwnerPID)
    }

    @discardableResult
    static func setWindowMinimized(_ minimized: Bool, windowID: CGWindowID, pid: pid_t) -> Bool {
        if pid == ProcessInfo.processInfo.processIdentifier {
            guard let window = NSApp.windows.first(where: { $0.windowNumber == Int(windowID) }) else { return false }
            if minimized {
                window.miniaturize(nil)
            } else {
                window.deminiaturize(nil)
            }
            return true
        }

        guard Permissions.shared.accessibility else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard let axWindow = axElement(windowID: windowID, in: axApp, pid: pid) else { return false }
        if minimizedState(of: axWindow) == minimized { return true }

        let setResult = AXUIElementSetAttributeValue(axWindow,
                                                     kAXMinimizedAttribute as CFString,
                                                     minimized ? kCFBooleanTrue : kCFBooleanFalse)
        if setResult == .success, minimizedState(of: axWindow) == minimized {
            return true
        }

        guard minimized else {
            return setResult == .success
        }
        guard let minimizeButton = elementAttribute(axWindow, kAXMinimizeButtonAttribute as String),
              boolAttribute(minimizeButton, kAXEnabledAttribute as String, default: true)
        else {
            return setResult == .success
        }
        return AXUIElementPerformAction(minimizeButton, kAXPressAction as CFString) == .success
            || setResult == .success
    }

    /// True means the close request was delivered or its response timed out;
    /// the window may remain open for a save dialog. Callers verify removal.
    static func closeWindow(windowID: CGWindowID,
                            appPID: pid_t,
                            windowOwnerPID: pid_t,
                            authorize: () -> Bool) -> Bool {
        if appPID == ProcessInfo.processInfo.processIdentifier {
            guard let window = NSApp.windows.first(where: { $0.windowNumber == Int(windowID) }),
                  authorize() else { return false }
            window.close()
            return true
        }

        guard Permissions.shared.accessibility else { return false }
        let axApp = AXUIElementCreateApplication(windowOwnerPID)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard let axWindow = closableElement(windowID: windowID, in: axApp, pid: windowOwnerPID),
              let closeButton = elementAttribute(axWindow, kAXCloseButtonAttribute as String)
        else { return false }
        // AX timeouts belong to each object, not its children.
        AXUIElementSetMessagingTimeout(closeButton, 0.35)
        guard boolAttribute(closeButton, kAXEnabledAttribute as String, default: true),
              authorize() else { return false }

        AutoQuitService.shared.recordProgrammaticCloseRequest(pid: appPID)
        let result = AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
        // A save dialog may keep an action callback inside a modal loop until
        // it times out. The request can already have arrived; never press again
        // or leave fullscreen merely because its answer was cannotComplete.
        return result == .success || result == .cannotComplete
    }

    /// Reuse the shared resolver for published and hidden-Space windows,
    /// including fullscreen ones, without travelling first (issue #2708).
    private static func closableElement(windowID: CGWindowID, in axApp: AXUIElement, pid: pid_t) -> AXUIElement? {
        guard let window = axElement(windowID: windowID, in: axApp, pid: pid)
        else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.35)
        return window
    }

    /// A fullscreen window keeps its close button disabled (measured on macOS
    /// 26.6). True when it was asked to leave fullscreen, so a close can follow.
    private static func leaveFullscreenToClose(windowID: CGWindowID, pid: pid_t, authorize: () -> Bool) -> Bool {
        guard Permissions.shared.accessibility else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard let axWindow = closableElement(windowID: windowID, in: axApp, pid: pid),
              boolAttribute(axWindow, "AXFullScreen", default: false), authorize()
        else { return false }
        return AXUIElementSetAttributeValue(axWindow, "AXFullScreen" as CFString, kCFBooleanFalse) == .success
    }

    /// Keeps the regular close path immediate. A fullscreen window first leaves
    /// fullscreen, a hidden app is temporarily revealed, and a hidden-Space
    /// target the lookup missed reuses the verified Space hop; each path polls
    /// until Accessibility can close that exact window.
    static func closeWindowIncludingHiddenState(_ item: SwitcherItem,
                                                isCurrent: (() -> Bool)? = nil,
                                                claim: () -> Bool = { true },
                                                completion: @escaping (Bool) -> Void) {
        guard let windowID = item.windowID else { completion(false); return }
        var requestGeneration = windowCloseGeneration
        enum ClaimState { case unclaimed, claimed, denied }
        var ownership = ClaimState.unclaimed
        func current() -> Bool {
            ownership != .denied && isCurrent?() != false && requestGeneration == windowCloseGeneration
        }
        func authorize() -> Bool {
            guard current() else { ownership = .denied; return false }
            if ownership == .claimed { return true }
            guard claim() else { ownership = .denied; return false }
            ownership = .claimed
            windowCloseGeneration &+= 1
            requestGeneration = windowCloseGeneration
            // Cancelling the older request may synchronously start another.
            guard let old = pendingWindowClose else { return true }
            old.cancel()
            return current() && pendingWindowClose == nil
        }
        // Non-switcher callers already own their event.
        if isCurrent == nil, !authorize() { completion(false); return }
        let app = NSRunningApplication(processIdentifier: item.pid)
        let appNeedsReveal = item.isAppHidden || app?.isHidden == true
        let windowNeedsSpaceHop = SpaceWindowBridge.isParkedOnHiddenSpace(windowID)
        let observesCloseResult = appNeedsReveal || windowNeedsSpaceHop
        let generation = currentActivationGeneration()
        let foregroundPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let foregroundWindowID = observesCloseResult ? foregroundPID.flatMap { focusedWindowID(for: $0) } : nil
        let requested = closeWindow(windowID: windowID, appPID: item.pid, windowOwnerPID: item.windowOwnerPID,
                                    authorize: authorize)
        if requested && !observesCloseResult { completion(true); return }
        guard current() else { completion(requested); return }

        enum NextStep { case observe, exitFullscreen, reveal }
        let next: NextStep
        if requested {
            next = .observe
        } else if leaveFullscreenToClose(windowID: windowID, pid: item.windowOwnerPID, authorize: authorize) {
            next = .exitFullscreen
        } else if observesCloseResult {
            next = .reveal
        } else {
            completion(false)
            return
        }
        guard authorize() else { completion(requested); return }
        let pending = SwitcherPendingWindowClose(item: item,
                                                 restoresHiddenApp: next == .reveal && appNeedsReveal,
                                                 usesSpaceHop: next == .reveal && windowNeedsSpaceHop,
                                                 leavesFullscreen: next == .exitFullscreen,
                                                 observesCloseResult: observesCloseResult,
                                                 closeWasRequested: requested,
                                                 generation: generation,
                                                 foregroundPID: foregroundPID,
                                                 foregroundWindowID: foregroundWindowID,
                                                 isCurrent: isCurrent,
                                                 completion: completion)
        pendingWindowClose = pending
        pending.start()
    }

    @discardableResult
    fileprivate static func finishPendingWindowClose(_ pending: SwitcherPendingWindowClose,
                                                     success: Bool) -> Bool {
        guard pendingWindowClose === pending else { return false }
        let requestGeneration = windowCloseGeneration
        pendingWindowClose = nil
        if pending.ownsSpaceHop {
            SpaceHop.cancelPending()
        }
        pending.finish(success: success)
        // Completion can start another close synchronously.
        return pendingWindowClose == nil && windowCloseGeneration == requestGeneration
    }

    fileprivate static func windowExistsForClose(windowID: CGWindowID, ownerPID: pid_t,
                                                verifyPublished: Bool = false) -> Bool? {
        let raw = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]]
        if let raw, !raw.isEmpty {
            var found = false
            for record in raw where (record[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID {
                guard (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ownerPID else {
                    return false
                }
                found = true
            }
            return found
        }
        // The enumerator also lists AX-only windows. Only a published, exact
        // window can authorize a request without a WindowServer record.
        guard verifyPublished else { return raw == nil ? nil : false }
        guard Permissions.shared.accessibility, ownerPID > 0, ownerPID != ProcessInfo.processInfo.processIdentifier,
              let window = AXWindowResolver.publishedElement(
                for: windowID, in: AXUIElementCreateApplication(ownerPID),
                deadline: ProcessInfo.processInfo.systemUptime + 0.1) else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(window, &pid) == .success && pid == ownerPID
    }

    private static func activateOwnWindow(_ item: SwitcherItem) {
        guard let windowID = item.windowID,
              let window = NSApp.windows.first(where: { $0.windowNumber == Int(windowID) }) else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// Prefer the selected window, but retain cooperative activation when the
    /// private request or the Accessibility raise cannot be delivered. For
    /// generation-guarded commits, remote focus runs off the key callback.
    private static func activateApp(_ app: NSRunningApplication,
                                    plan: SwitcherActivationPlan,
                                    windowID: CGWindowID? = nil,
                                    windowOwnerPID: pid_t? = nil,
                                    generation: UInt64? = nil,
                                    writeGuard: SwitcherActivationWriteGuard? = nil) {
        func isCurrent() -> Bool {
            (generation.map { isCurrentActivation($0) } ?? true)
                && (writeGuard?.isActive ?? true)
        }
        func scheduleFocusWindow(windowID: CGWindowID,
                                 ownerPID: pid_t,
                                 fallsBackToCooperativeActivation: Bool) {
            activationAXQueue.async {
                guard isCurrent() else { return }
                let focused = focusWindow(windowID: windowID,
                                          pid: ownerPID,
                                          makeAppFrontmost: false,
                                          generation: generation,
                                          writeGuard: writeGuard)
                guard !focused, fallsBackToCooperativeActivation, isCurrent() else { return }
                activationMainQueue.async {
                    guard isCurrent(),
                          isActivationTargetFrontmost(app, windowOwnerPID: ownerPID) else { return }
                    activateAppCooperatively(app,
                                              allWindows: false)
                }
            }
        }

        guard case let .exactWindow(id) = SwitcherSupport.appActivationRoute(plan: plan, windowID: windowID)
        else {
            activateAppCooperatively(app, allWindows: plan.activateAllWindows)
            if let windowID {
                scheduleFocusWindow(windowID: windowID, ownerPID: windowOwnerPID ?? app.processIdentifier,
                                    fallsBackToCooperativeActivation: false)
            }
            return
        }

        guard isCurrent() else { return }
        let owner = windowOwnerPID ?? app.processIdentifier
        if owner != app.processIdentifier {
            activateAppCooperatively(app, allWindows: false)
            guard isCurrent() else { return }
        }
        let delivered = SpaceWindowBridge.frontWindow(id, ownerPID: owner)
        if generation != nil {
            guard isCurrent() else { return }
            if !delivered { activateAppCooperatively(app, allWindows: false) }
            scheduleFocusWindow(windowID: id, ownerPID: owner, fallsBackToCooperativeActivation: delivered)
        } else if !delivered || !focusWindow(windowID: id, pid: owner, makeAppFrontmost: false) {
            // Unguarded callers require synchronous fallback before returning.
            activateAppCooperatively(app, allWindows: false)
            if let windowID {
                focusWindow(windowID: windowID, pid: windowOwnerPID ?? app.processIdentifier, makeAppFrontmost: false)
            }
        }
    }

    static func activateAppCooperatively(_ app: NSRunningApplication, allWindows: Bool) {
        let options: NSApplication.ActivationOptions = allWindows ? [.activateAllWindows] : []
        ActivationHandoff.yield(to: app)
        // The first answer is kept as it is: the fallback only runs when the
        // first request was refused.
        let activated = app.activate(from: NSRunningApplication.current, options: options)
        if !activated {
            app.activate(options: options)
        }
    }

    private static func isActivationTargetFrontmost(_ app: NSRunningApplication,
                                                    windowOwnerPID: pid_t) -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
        if frontmost.processIdentifier == app.processIdentifier
            || frontmost.processIdentifier == windowOwnerPID {
            return true
        }
        guard let bundleIdentifier = app.bundleIdentifier else { return false }
        return frontmost.bundleIdentifier == bundleIdentifier
    }

    static func supersedePendingActivations(for pid: pid_t) -> UInt64 {
        let generation = beginActivation(for: pid)
        cancelPendingMinimizeRestore()
        SpaceHop.cancelPending()
        return generation
    }

    private static func beginActivation(for pid: pid_t) -> UInt64 {
        activationLock.withLock {
            activationGeneration &+= 1
            activationGenerationsByPID[pid] = activationGeneration
            return activationGeneration
        }
    }

    fileprivate static func activationGeneration(for pid: pid_t) -> UInt64 {
        activationLock.withLock { activationGenerationsByPID[pid] ?? 0 }
    }

    fileprivate static func currentActivationGeneration() -> UInt64 {
        activationLock.withLock { activationGeneration }
    }

    static func isCurrentActivation(_ generation: UInt64) -> Bool {
        activationLock.withLock {
            SwitcherSupport.isCurrentActivationGeneration(
                generation,
                current: activationGeneration
            )
        }
    }

    private static func scheduleInitialMinimizedStateObservation(
        _ state: SwitcherWindowFocusRetryState,
        windowID: CGWindowID,
        pid: pid_t,
        generation: UInt64) {
        runObservation {
            guard isCurrentActivation(generation) else { return }
            state.observeInitialMinimizedState {
                windowMinimizedState(windowID: windowID, pid: pid)
            }
        }
    }

    private static func scheduleSourceStaging(targetWindowID: CGWindowID,
                                              targetPID: pid_t,
                                              targetWindowOwnerPID: pid_t,
                                              sourcePID: pid_t?,
                                              sourceWindowID: CGWindowID?,
                                              sourceWindowOwnerPID: pid_t?,
                                              activationPlan: SwitcherActivationPlan,
                                              generation: UInt64,
                                              writeGuard: SwitcherActivationWriteGuard,
                                              stagingState: SwitcherSourceStagingState,
                                              observedFrontmostPID: pid_t?) {
        // A confirmed staging already left the source window behind the
        // target. Staging it again asks both apps for their window list a
        // second time, and only a source that came back to the front is no
        // longer behind the target.
        guard !SwitcherSupport.shouldSkipSourceStaging(outcome: stagingState.lastOutcome,
                                                       frontmostPID: observedFrontmostPID,
                                                       sourcePID: sourcePID) else {
            return
        }
        activationAXQueue.async {
            guard isCurrentActivation(generation), writeGuard.isActive else { return }
            let outcome = stageSourceBehindTargetIfNeeded(
                targetWindowID: targetWindowID,
                targetPID: targetPID,
                targetWindowOwnerPID: targetWindowOwnerPID,
                sourcePID: sourcePID,
                sourceWindowID: sourceWindowID,
                sourceWindowOwnerPID: sourceWindowOwnerPID,
                activationPlan: activationPlan,
                generation: generation,
                writeGuard: writeGuard)
            stagingState.record(outcome, generation: generation)
        }
    }

    private struct FocusRetryReadings {
        let minimizedState: Bool?
        let targetWindowIDs: Set<CGWindowID>
        let focusedWindowID: CGWindowID?
    }

    private static func readFocusRetryReadings(windowID: CGWindowID,
                                               targetWindowOwnerPID: pid_t) -> FocusRetryReadings {
        let minimizedState = windowMinimizedState(windowID: windowID,
                                                  pid: targetWindowOwnerPID)
        let targetWindowIDs = windowIDs(ownerPID: targetWindowOwnerPID,
                                        options: .optionAll)
        return FocusRetryReadings(minimizedState: minimizedState,
                                  targetWindowIDs: targetWindowIDs,
                                  focusedWindowID: nil)
    }

    private static func readFocusRetryFocusedWindowID(ownerPID: pid_t,
                                                      targetWindowID: CGWindowID?,
                                                      generation: UInt64?) -> CGWindowID? {
        let reading = focusedWindowReading(for: ownerPID)
        return reading.windowID
    }

    private static func needsFocusedWindowRead(targetPID: pid_t,
                                               sourcePID: pid_t?,
                                               targetWindowOwnerPID: pid_t,
                                               frontmostPID: pid_t?,
                                               readings: FocusRetryReadings,
                                               state: SwitcherWindowFocusRetryState,
                                               ignoresForeground: Bool = false,
                                               stopsWhenTargetFocused: Bool = false) -> Bool {
        let effectiveFrontmostPID = frontmostPID == targetWindowOwnerPID
            ? targetPID
            : frontmostPID
        // A minimized target only skips the focused-window read while its
        // restoration is still unconfirmed. Once this pass reads the window as
        // restored, it is treated like any other target: read the focused
        // window so the delayed pass can stand down instead of raising an
        // already focused window a second time.
        let minimizedStillRestoring = state.targetStartedMinimized
            && readings.minimizedState != false
        if stopsWhenTargetFocused,
           !ignoresForeground,
           !minimizedStillRestoring,
           effectiveFrontmostPID == targetPID {
            return true
        }
        var focusedWindowWasConsumed = false
        func noteFocusedWindowConsumption() -> CGWindowID? {
            focusedWindowWasConsumed = true
            return nil
        }
        _ = SwitcherSupport.shouldContinueFocusRetry(
            targetPID: targetPID,
            sourcePID: sourcePID,
            frontmostPID: effectiveFrontmostPID,
            targetIsMinimized: readings.minimizedState == true,
            targetStartedMinimized: state.targetStartedMinimized,
            targetWasObservedRestored: state.targetWasObservedRestored,
            knownWindowIDs: state.knownWindowIDs,
            targetAppWindowIDs: readings.targetWindowIDs,
            targetAppFocusedWindowID: noteFocusedWindowConsumption(),
            ignoresForeground: ignoresForeground
        )
        return focusedWindowWasConsumed
    }

    /// One immutable itinerary per selection. Only main decides to advance
    /// to the next deadline. AX reads and writes each use their own serial queue.
    private struct FocusPasses {
        let windowID: CGWindowID
        let targetPID: pid_t
        let owner: pid_t
        let sourcePID: pid_t?
        let retrySourcePID: pid_t?
        let sourceWindowID: CGWindowID?
        let sourceWindowOwnerPID: pid_t?
        let state: SwitcherWindowFocusRetryState
        let stagingState: SwitcherSourceStagingState
        let plan: SwitcherActivationPlan
        let generation: UInt64
        let writeGuard: SwitcherActivationWriteGuard
        let delays: [TimeInterval]
        let stopOnFocus: Bool
        private let origin = DispatchTime.now()

        private var current: Bool { isCurrentActivation(generation) && writeGuard.isActive }
        private var foreground: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

        func schedule(_ index: Int) {
            guard delays.indices.contains(index) else { return }
            DispatchQueue.main.asyncAfter(deadline: origin + delays[index]) {
                guard current, state.isActive else { return }
                runObservation {
                    guard current else { return }
                    let snapshot = readFocusRetryReadings(windowID: windowID, targetWindowOwnerPID: owner)
                    DispatchQueue.main.async { inspect(snapshot, index: index) }
                }
            }
        }

        private func inspect(_ snapshot: FocusRetryReadings, index: Int) {
            guard current, state.isActive else { return }
            let before = foreground
            guard needsFocusedWindowRead(targetPID: targetPID, sourcePID: retrySourcePID,
                                         targetWindowOwnerPID: owner, frontmostPID: before,
                                         readings: snapshot, state: state, stopsWhenTargetFocused: stopOnFocus)
            else {
                prepare(snapshot, index: index, before: before, after: nil)
                return
            }
            runObservation {
                guard current else { return }
                let focused = focusedWindowReading(for: owner).windowID
                var ids = snapshot.targetWindowIDs
                if let focused { ids.insert(focused) }
                let answer = FocusRetryReadings(minimizedState: snapshot.minimizedState,
                                                targetWindowIDs: ids, focusedWindowID: focused)
                DispatchQueue.main.async {
                    guard current, state.isActive else { return }
                    // A missing foreground after the read is still an observation.
                    let after = foreground
                    prepare(answer, index: index, before: before, after: { after })
                }
            }
        }

        private func liveTarget(_ snapshot: FocusRetryReadings, front: pid_t?,
                                after: (() -> pid_t?)? = nil) -> NSRunningApplication? {
            guard shouldContinueFocusRetry(
                windowID: windowID, targetPID: targetPID, targetWindowOwnerPID: owner,
                sourcePID: retrySourcePID, state: state, readings: snapshot, frontmostPID: front,
                frontmostAfterFocusQueryPID: after, stopsWhenTargetFocused: stopOnFocus)
            else {
                writeGuard.invalidate()
                return nil
            }
            guard writeGuard.isActive, let app = NSRunningApplication(processIdentifier: targetPID),
                  !app.isTerminated else { return nil }
            return app
        }

        private func prepare(_ snapshot: FocusRetryReadings, index: Int, before: pid_t?, after: (() -> pid_t?)?) {
            guard liveTarget(snapshot, front: before, after: after) != nil else { return }
            activationAXQueue.async {
                guard current else { return }
                prepareWindowForActivation(windowID: windowID, pid: owner,
                                           generation: generation, writeGuard: writeGuard)
                guard current else { return }
                DispatchQueue.main.async { commit(snapshot, index: index) }
            }
        }

        private func commit(_ snapshot: FocusRetryReadings, index: Int) {
            guard current else { return }
            // Check who is in front again after the AX writes and use the
            // very same sample when deciding whether to restage the source.
            let front = foreground
            guard let app = liveTarget(snapshot, front: front) else { return }
            activateApp(app, plan: plan, windowID: windowID, windowOwnerPID: owner,
                        generation: generation, writeGuard: writeGuard)
            scheduleSourceStaging(
                targetWindowID: windowID, targetPID: targetPID, targetWindowOwnerPID: owner,
                sourcePID: sourcePID, sourceWindowID: sourceWindowID, sourceWindowOwnerPID: sourceWindowOwnerPID,
                activationPlan: plan, generation: generation, writeGuard: writeGuard,
                stagingState: stagingState, observedFrontmostPID: front)
            schedule(index + 1)
        }
    }

    private static func scheduleAppActivationRetries(targetPID: pid_t,
                                                     sourcePID: pid_t?,
                                                     plan: SwitcherActivationPlan,
                                                     state: SwitcherAppActivationRetryState,
                                                     generation: UInt64,
                                                     delays: [TimeInterval]) {
        func attempt() -> Bool {
            guard state.isActive, isCurrentActivation(generation) else { return false }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            state.observe(frontmostPID: front)
            guard SwitcherSupport.shouldContinueAppActivationRetry(
                targetPID: targetPID, sourcePID: sourcePID, frontmostPID: front,
                targetWasObservedFrontmost: state.targetWasObservedFrontmost),
                let app = NSRunningApplication(processIdentifier: targetPID), !app.isTerminated
            else { return false }
            activateApp(app, plan: plan)
            return true
        }
        guard let last = delays.indices.last else { state.invalidate(); return }
        for index in delays.indices {
            DispatchQueue.main.asyncAfter(deadline: .now() + delays[index]) {
                if !attempt() || index == last { state.invalidate() }
            }
        }
    }

    private static func openWindowlessApp(_ app: NSRunningApplication, pid: pid_t, plan: SwitcherActivationPlan,
                                          source: pid_t?, retries: Bool, generation: UInt64) {
        // Observe before activation so even a synchronous change is recorded.
        let observer = retries ? SwitcherAppActivationRetryState(targetPID: pid) : nil
        activateApp(app, plan: plan)
        if let url = app.bundleURL {
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.addsToRecentItems = false
            options.promptsUserIfNeeded = false
            NSWorkspace.shared.openApplication(at: url, configuration: options)
        }
        if let observer {
            scheduleAppActivationRetries(targetPID: pid, sourcePID: source, plan: plan,
                                         state: observer, generation: generation, delays: fullscreenFocusRetryDelays)
        }
    }

    private static func windowIDs(ownerPID: pid_t,
                                  options: CGWindowListOption) -> Set<CGWindowID> {
        let windowInfo = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
        let raw = windowInfo as? [[String: Any]] ?? []
        let windowIDs = SwitcherSupport.focusRetryWindowIDs(in: raw, ownerPID: ownerPID)
        return windowIDs
    }

    private static func shouldContinueFocusRetry(windowID: CGWindowID,
                                                 targetPID: pid_t,
                                                 targetWindowOwnerPID: pid_t,
                                                 sourcePID: pid_t?,
                                                 state: SwitcherWindowFocusRetryState,
                                                 ignoresForeground: Bool = false,
                                                 stopsWhenTargetFocused: Bool = false,
                                                 generation: UInt64? = nil) -> Bool {
        guard state.isActive else { return false }
        let reportedFrontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var readings = readFocusRetryReadings(
            windowID: windowID,
            targetWindowOwnerPID: targetWindowOwnerPID)
        if needsFocusedWindowRead(
            targetPID: targetPID,
            sourcePID: sourcePID,
            targetWindowOwnerPID: targetWindowOwnerPID,
            frontmostPID: reportedFrontmostPID,
            readings: readings,
            state: state,
            ignoresForeground: ignoresForeground,
            stopsWhenTargetFocused: stopsWhenTargetFocused
        ) {
            readings = FocusRetryReadings(
                minimizedState: readings.minimizedState,
                targetWindowIDs: readings.targetWindowIDs,
                focusedWindowID: readFocusRetryFocusedWindowID(
                    ownerPID: targetWindowOwnerPID,
                    targetWindowID: windowID,
                    generation: generation
                )
            )
        }
        return shouldContinueFocusRetry(
            windowID: windowID,
            targetPID: targetPID,
            targetWindowOwnerPID: targetWindowOwnerPID,
            sourcePID: sourcePID,
            state: state,
            readings: readings,
            frontmostPID: reportedFrontmostPID,
            ignoresForeground: ignoresForeground,
            stopsWhenTargetFocused: stopsWhenTargetFocused)
    }

    private static func shouldContinueFocusRetry(windowID: CGWindowID,
                                                 targetPID: pid_t,
                                                 targetWindowOwnerPID: pid_t,
                                                 sourcePID: pid_t?,
                                                 state: SwitcherWindowFocusRetryState,
                                                 readings: FocusRetryReadings,
                                                 frontmostPID: pid_t?,
                                                 frontmostAfterFocusQueryPID: (() -> pid_t?)? = nil,
                                                 ignoresForeground: Bool = false,
                                                 stopsWhenTargetFocused: Bool = false) -> Bool {
        guard state.isActive else { return false }
        let effectiveFrontmostPID = frontmostPID == targetWindowOwnerPID
            ? targetPID
            : frontmostPID
        let shouldContinue = state.shouldContinue(
            targetPID: targetPID,
            sourcePID: sourcePID,
            frontmostPID: effectiveFrontmostPID,
            frontmostAfterFocusQueryPID: frontmostAfterFocusQueryPID.map { read in
                {
                    let postQueryPID = read()
                    return postQueryPID == targetWindowOwnerPID ? targetPID : postQueryPID
                }
            },
            targetMinimizedState: readings.minimizedState,
            targetAppWindowIDs: readings.targetWindowIDs,
            // Use the same all-windows scope as the snapshot. The on-screen
            // list can lag a new window that Accessibility already reports
            // as focused.
            targetAppFocusedWindowID: readings.focusedWindowID,
            targetWindowIsFocused: readings.focusedWindowID == windowID,
            stopsWhenTargetFocused: stopsWhenTargetFocused,
            ignoresForeground: ignoresForeground
        )
        return shouldContinue
    }

    private static func watchTargetMinimizeIfNeeded(windowID: CGWindowID,
                                                    targetPID: pid_t,
                                                    targetWindowOwnerPID: pid_t,
                                                    sourcePID: pid_t?,
                                                    sourceWindowID: CGWindowID?,
                                                    sourceWindowOwnerPID: pid_t?,
                                                    activationPlan: SwitcherActivationPlan,
                                                    generation: UInt64,
                                                    targetWindow: SwitcherActivationTargetWindow) {
        guard activationPlan.restoreSourceWhenTargetMinimizes,
              let sourcePID,
              SwitcherSupport.shouldRestoreSourceAfterTargetMinimize(targetPID: targetPID,
                                                                     sourcePID: sourcePID,
                                                                     frontmostPID: targetPID,
                                                                     targetIsMinimized: true)
        else {
            return
        }

        // The element is resolved here, after the guard, so a switch that
        // never installs the observer does not ask the app for its window
        // list at all.
        pendingMinimizeRestore = SwitcherWindowMinimizeRestore(windowID: windowID,
                                                               targetPID: targetPID,
                                                               targetWindowOwnerPID: targetWindowOwnerPID,
                                                               sourcePID: sourcePID,
                                                               sourceWindowID: sourceWindowID,
                                                               sourceWindowOwnerPID: sourceWindowOwnerPID,
                                                               generation: generation,
                                                               axWindow: targetWindow.element())
    }

    fileprivate static func cancelPendingMinimizeRestore() {
        pendingMinimizeRestore?.invalidate()
        pendingMinimizeRestore = nil
    }

    fileprivate static func cancelPendingMinimizeRestore(_ restore: SwitcherWindowMinimizeRestore) {
        guard pendingMinimizeRestore === restore else { return }
        cancelPendingMinimizeRestore()
    }

    fileprivate static func restoreSourceAfterTargetMinimizeIntent(_ restore: SwitcherWindowMinimizeRestore,
                                                                   keepPending: Bool = false,
                                                                   allowSystemPromotion: Bool = false) {
        guard pendingMinimizeRestore === restore,
              isCurrentActivation(restore.generation) else { return }
        let reportedFrontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let frontmostPID = reportedFrontmostPID == restore.targetWindowOwnerPID
            ? restore.targetPID
            : reportedFrontmostPID
        guard SwitcherSupport.shouldRestoreSourceAfterTargetMinimizeIntent(
                targetPID: restore.targetPID,
                sourcePID: restore.sourcePID,
                frontmostPID: frontmostPID,
                focusedWindowID: { () -> CGWindowID? in
                    let reading = focusedWindowReading(for: restore.targetWindowOwnerPID)
                    return reading.windowID
                }(),
                targetWindowID: restore.windowID,
                targetIsMinimized: windowIsMinimized(windowID: restore.windowID,
                                                     pid: restore.targetWindowOwnerPID),
                frontmostMatchesTargetBundle: restore.matchesTargetBundle(frontmostPID),
                frontmostCanBeSystemPromotion: allowSystemPromotion) else { return }
        guard activateSource(pid: restore.sourcePID,
                             windowID: restore.sourceWindowID,
                             windowOwnerPID: restore.sourceWindowOwnerPID,
                             generation: restore.generation) else {
            cancelPendingMinimizeRestore()
            return
        }

        if !keepPending {
            cancelPendingMinimizeRestore()
        }
    }

    @discardableResult
    private static func activateSource(pid: pid_t,
                                       windowID: CGWindowID?,
                                       windowOwnerPID: pid_t?,
                                       generation: UInt64? = nil) -> Bool {
        guard generation.map({ isCurrentActivation($0) }) ?? true,
              let sourceApp = NSRunningApplication(processIdentifier: pid),
              !sourceApp.isTerminated else { return false }

        if sourceApp.isHidden { sourceApp.unhide() }
        if let windowID {
            prepareWindowForActivation(windowID: windowID,
                                       pid: windowOwnerPID ?? pid,
                                       generation: generation)
        }
        guard generation.map({ isCurrentActivation($0) }) ?? true else { return false }
        // A missing source window (including a fullscreen source) is still a
        // return gesture, not a request to raise every window of that app.
        activateApp(sourceApp,
                    plan: SwitcherSupport.activationPlan(targetsSpecificWindow: true),
                    windowID: windowID,
                    windowOwnerPID: windowOwnerPID ?? pid,
                    generation: generation)
        return true
    }

    @discardableResult
    private static func prepareWindowForActivation(windowID: CGWindowID,
                                                   pid: pid_t,
                                                   generation: UInt64? = nil,
                                                   writeGuard: SwitcherActivationWriteGuard? = nil,
                                                   target: SwitcherActivationTargetWindow? = nil) -> Bool {
        func isCurrent() -> Bool {
            (generation.map { isCurrentActivation($0) } ?? true)
                && (writeGuard?.isActive ?? true)
        }
        guard isCurrent(), Permissions.shared.accessibility else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        // The element this activation already resolved for the same window
        // is used as it is; a step that runs on its own resolves its own.
        // Asking the target object here keeps the resolution behind the
        // guards: a preparation that returns early never asks the app.
        func resolve() -> AXUIElement? {
            if let cached = target?.element() { return cached }
            guard isCurrent() else { return nil }
            return axElement(windowID: windowID, in: axApp, pid: pid)
        }
        guard let window = resolve(), isCurrent() else { return false }
        var minimized: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
        var writes: [(AXUIElement, CFString, CFTypeRef)] = []
        if status == .success, minimized as? Bool == true {
            writes.append((window, kAXMinimizedAttribute as CFString, kCFBooleanFalse))
        }
        for key in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            writes.append((axApp, key as CFString, window))
        }
        for key in [kAXMainAttribute, kAXFocusedAttribute] {
            writes.append((window, key as CFString, kCFBooleanTrue))
        }
        for (element, key, value) in writes {
            guard isCurrent() else { return false }
            AXUIElementSetAttributeValue(element, key, value)
        }
        guard isCurrent() else { return false }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        return true
    }

    private static func stageSourceBehindTargetIfNeeded(targetWindowID: CGWindowID,
                                                        targetPID: pid_t,
                                                        targetWindowOwnerPID: pid_t,
                                                        sourcePID: pid_t?,
                                                        sourceWindowID: CGWindowID?,
                                                        sourceWindowOwnerPID: pid_t?,
                                                        activationPlan: SwitcherActivationPlan,
                                                        generation: UInt64,
                                                        writeGuard: SwitcherActivationWriteGuard? = nil) -> SwitcherSourceStagingOutcome {
        func isCurrent() -> Bool {
            isCurrentActivation(generation) && (writeGuard?.isActive ?? true)
        }
        guard isCurrent(),
              activationPlan.restoreSourceWhenTargetMinimizes,
              SwitcherSupport.shouldStageSourceBehindTarget(targetPID: targetPID,
                                                            sourcePID: sourcePID,
                                                            sourceWindowID: sourceWindowID),
              let sourcePID,
              let sourceWindowID,
              !SpaceWindowBridge.isParkedOnHiddenSpace(sourceWindowID),
              !SpaceWindowBridge.isParkedOnHiddenSpace(targetWindowID),
              Permissions.shared.accessibility else {
            return .notApplicable
        }

        let sourceApp = AXUIElementCreateApplication(sourceWindowOwnerPID ?? sourcePID)
        let targetApp = AXUIElementCreateApplication(targetWindowOwnerPID)
        AXUIElementSetMessagingTimeout(sourceApp, 0.35)
        AXUIElementSetMessagingTimeout(targetApp, 0.35)
        guard isCurrent(), let sourceWindow = axElement(windowID: sourceWindowID, in: sourceApp),
              isCurrent(), let targetWindow = axElement(windowID: targetWindowID, in: targetApp),
              isCurrent() else { return .unresolved }

        var sourceMinimized: CFTypeRef?
        let minimizedResult = AXUIElementCopyAttributeValue(
            sourceWindow, kAXMinimizedAttribute as CFString, &sourceMinimized)
        guard isCurrent() else {
            return .unresolved
        }
        // A minimized source window cannot sit behind the target yet. An
        // unreadable minimized state is not a minimized window, so the staging
        // still runs, but it cannot be confirmed either.
        if minimizedResult == .success, (sourceMinimized as? Bool) == true {
            return .sourceMinimized
        }

        // Do not pull the source back over an already-active target. Keep the
        // target raise below: foreground/focus alone does not prove it is onscreen.
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let targetIsFrontmost = frontmostPID == targetPID || frontmostPID == targetWindowOwnerPID
        if targetIsFrontmost,
           windowIsVisiblyFocused(windowID: targetWindowID,
                                  pid: targetWindowOwnerPID,
                                  window: targetWindow),
           isCurrent() {
            return minimizedResult == .success ? .staged : .unresolved
        }
        var confirmed = minimizedResult == .success
        if !targetIsFrontmost, AXUIElementPerformAction(sourceWindow, kAXRaiseAction as CFString) != .success {
            confirmed = false
        }
        guard isCurrent() else { return .unresolved }
        if AXUIElementPerformAction(targetWindow, kAXRaiseAction as CFString) != .success { confirmed = false }
        // Refused writes leave staging unconfirmed but do not prevent the
        // remaining writes. Cancellation, in contrast, stops immediately.
        let writes: [(AXUIElement, CFString, CFTypeRef)] = [
            (targetApp, kAXMainWindowAttribute as CFString, targetWindow),
            (targetApp, kAXFocusedWindowAttribute as CFString, targetWindow),
            (targetWindow, kAXMainAttribute as CFString, kCFBooleanTrue),
            (targetWindow, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        ]
        for (element, attribute, value) in writes {
            guard isCurrent() else { return .unresolved }
            if AXUIElementSetAttributeValue(element, attribute, value) != .success { confirmed = false }
        }
        return isCurrent() && confirmed ? .staged : .unresolved
    }

    private static func windowIsVisiblyFocused(windowID: CGWindowID,
                                               pid: pid_t,
                                               window: AXUIElement) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              minimizedState(of: window) == false,
              focusedWindowID(for: pid) == windowID,
              let onscreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]],
              let frontWindow = onscreen.first(where: {
                  ($0[kCGWindowLayer as String] as? Int) == 0
              }) else { return false }
        return (frontWindow[kCGWindowNumber as String] as? CGWindowID) == windowID
    }

    // AXMinimized changes at the start of the Dock animation. Its completion
    // notification is the boundary for focus writes, not that early state read.
    // Generated switcher passes wait on the AX lane, never the keyboard callback.
    // Unsupported/missing notifications retain the normal focus fallback.
    private static func restoreWindowBeforeFocus(_ window: AXUIElement,
                                                 pid: pid_t,
                                                 generation: UInt64?,
                                                 writeGuard: SwitcherActivationWriteGuard? = nil,
                                                 isCurrent externalIsCurrent: () -> Bool = { true }) -> Bool {
        func isCurrent() -> Bool {
            externalIsCurrent()
                && (generation.map { isCurrentActivation($0) } ?? true)
                && (writeGuard?.isActive ?? true)
        }
        guard isCurrent() else { return false }
        func restore() -> Bool {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        }
        guard generation != nil else { _ = restore(); return false }

        var result: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, context in
            context?.assumingMemoryBound(to: Bool.self).pointee = true
        }, &result)
        var completed = false
        return withUnsafeMutablePointer(to: &completed) { completion in
            let notification = kAXWindowDeminiaturizedNotification as CFString
            guard status == .success, let observer = result,
                  AXObserverAddNotification(observer, window, notification, completion) == .success else {
                if isCurrent() { _ = restore() }
                return false
            }
            let runLoop = CFRunLoopGetCurrent()
            let source = AXObserverGetRunLoopSource(observer)
            CFRunLoopAddSource(runLoop, source, .defaultMode)
            defer {
                CFRunLoopRemoveSource(runLoop, source, .defaultMode)
                AXObserverRemoveNotification(observer, window, notification)
            }
            guard isCurrent(), restore() else { return false }
            let deadline = DispatchTime.now() + 0.5
            while !completion.pointee,
                  isCurrent(),
                  DispatchTime.now().uptimeNanoseconds < deadline.uptimeNanoseconds {
                CFRunLoopRunInMode(.defaultMode, 0.01, true)
            }
            return completion.pointee
        }
    }

    @discardableResult
    static func focusWindow(windowID: CGWindowID,
                            pid: pid_t,
                            makeAppFrontmost: Bool = true,
                            generation: UInt64? = nil,
                            writeGuard: SwitcherActivationWriteGuard? = nil,
                            isCurrent externalIsCurrent: () -> Bool = { true }) -> Bool {
        func isCurrent() -> Bool {
            externalIsCurrent()
                && (generation.map { isCurrentActivation($0) } ?? true)
                && (writeGuard?.isActive ?? true)
        }
        guard isCurrent(), AXIsProcessTrusted() else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard isCurrent(),
              let axWindow = axElement(windowID: windowID,
                                      in: axApp,
                                      pid: pid),
              isCurrent() else {
            return false
        }

        var minimized: CFTypeRef?
        let minimizedResult = AXUIElementCopyAttributeValue(
            axWindow, kAXMinimizedAttribute as CFString, &minimized)
        guard isCurrent() else { return false }
        if minimizedResult == .success, (minimized as? Bool) == true {
            let completed = restoreWindowBeforeFocus(axWindow, pid: pid, generation: generation,
                                                    writeGuard: writeGuard, isCurrent: isCurrent)
            guard isCurrent() else { return false }
            if completed,
               windowIsVisiblyFocused(windowID: windowID, pid: pid, window: axWindow),
               isCurrent() {
                return true
            }
        }

        guard isCurrent() else { return false }
        if makeAppFrontmost {
            AXUIElementSetAttributeValue(axApp,
                                         kAXFrontmostAttribute as CFString,
                                         kCFBooleanTrue)
            guard isCurrent() else { return false }
        }
        for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            AXUIElementSetAttributeValue(axApp, attribute as CFString, axWindow)
            guard isCurrent() else { return false }
        }
        let raised = AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
        for attribute in [kAXMainAttribute, kAXFocusedAttribute] {
            guard isCurrent() else { return false }
            AXUIElementSetAttributeValue(axWindow, attribute as CFString, kCFBooleanTrue)
        }
        return isCurrent() && raised == .success
    }

    /// Ask the exact hidden-Space window to travel before application activation
    /// or synthetic input can select a sibling. Success acknowledges the raise;
    /// SpaceHop still verifies arrival and falls back if no travel takes place.
    static func raiseWindowOnHiddenSpace(windowID: CGWindowID, pid: pid_t) -> Bool {
        guard Permissions.shared.accessibility,
              pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return false }
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        guard let axWindow = axElement(windowID: windowID, in: axApp, pid: pid) else { return false }
        AXUIElementSetMessagingTimeout(axWindow, 0.35)
        AXUIElementSetAttributeValue(axApp, kAXMainWindowAttribute as CFString, axWindow)
        AXUIElementSetAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, axWindow)
        AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(axWindow, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString) == .success
    }

    /// Every window the owner has right now, in the scope the retry guard
    /// compares against. Taken by a hop at the moment it begins.
    static func focusSnapshot(ownerPID: pid_t) -> Set<CGWindowID> {
        windowIDs(ownerPID: ownerPID,
                  options: .optionAll)
    }

    /// Focus pass run by SpaceHop once the target window's Space became
    /// visible and Accessibility can finally describe the window.
    ///
    /// Its pulses run up to a second after the switch, long enough for the
    /// user to open a window in the app they just reached — Command-N right
    /// after switching away from a fullscreen app lands here. They consult the
    /// same guard as every other delayed pass, so a window the app did not
    /// have when the hop began ends them instead of being covered.
    static func focusAfterSpaceHop(windowID: CGWindowID,
                                   appPID: pid_t,
                                   windowOwnerPID: pid_t,
                                   sourcePID: pid_t?,
                                   state: SwitcherWindowFocusRetryState,
                                   writeGuard: SwitcherActivationWriteGuard) {
        // The generation here is looked up by app, not handed over by the
        // hop: it is a fallback, and it is never the session's own number.
        let generation = activationGeneration(for: appPID)
        guard isCurrentActivation(generation), writeGuard.isActive,
              let app = NSRunningApplication(processIdentifier: appPID),
              !app.isTerminated else {
            return
        }
        // Travelling fronts whatever tops each desktop on the way, so this
        // pass judges the app's own focus rather than who is in front.
        guard shouldContinueFocusRetry(windowID: windowID,
                                       targetPID: appPID,
                                       targetWindowOwnerPID: windowOwnerPID,
                                       sourcePID: sourcePID,
                                       state: state,
                                       ignoresForeground: true,
                                       generation: generation) else {
            writeGuard.invalidate()
            return
        }
        prepareWindowForActivation(windowID: windowID,
                                   pid: windowOwnerPID,
                                   generation: generation,
                                   writeGuard: writeGuard)
        guard isCurrentActivation(generation), writeGuard.isActive else { return }
        activateApp(app,
                    plan: SwitcherSupport.activationPlan(targetsSpecificWindow: true),
                    windowID: windowID,
                    windowOwnerPID: windowOwnerPID,
                    generation: generation,
                    writeGuard: writeGuard)
    }

    /// Finds the Accessibility element of one window of an app.
    ///
    /// The shared resolver answers the published window list first and, when a
    /// pid is supplied, falls back to a bounded remote lookup for a window the
    /// app does not describe there. A caller that only observes never supplies
    /// the pid, so an observation does not pay for the remote scan.
    private static func axElement(windowID: CGWindowID, in axApp: AXUIElement, pid: pid_t? = nil) -> AXUIElement? {
        AXWindowResolver.element(for: windowID, in: axApp, pid: pid)
    }

    fileprivate static func axElementForMinimizeRestore(windowID: CGWindowID,
                                                        in axApp: AXUIElement) -> AXUIElement? {
        axElement(windowID: windowID,
                  in: axApp)
    }

    fileprivate static func elementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    fileprivate static func boolAttribute(_ element: AXUIElement, _ attribute: String, default defaultValue: Bool) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value
        else { return defaultValue }
        return (value as? Bool) ?? defaultValue
    }

    private static func minimizedState(of axWindow: AXUIElement) -> Bool? {
        SwitcherActivationTargetWindow.minimizedState(of: axWindow)
    }
}

/// Waits for an explicit close to become possible, then observes its result.
/// A delivered request is never repeated. A remaining off-Space or hidden
/// window is revealed so the user can answer its save dialog.
fileprivate final class SwitcherPendingWindowClose {
    private static let pollInterval: TimeInterval = 0.1
    private static let timeout: TimeInterval = 4.0
    private static let closeResultGrace: TimeInterval = 0.7

    private let item: SwitcherItem
    private let restoresHiddenApp: Bool
    private let usesSpaceHop: Bool
    fileprivate var ownsSpaceHop: Bool {
        usesSpaceHop && revealGeneration != nil && WindowActivator.isCurrentActivation(generation)
    }
    private let leavesFullscreen: Bool
    private let observesCloseResult: Bool
    private let isCurrent: (() -> Bool)?
    private let completion: (Bool) -> Void
    private let deadline: DispatchTime
    private var closeWasRequested: Bool
    private var closeResultDeadline: DispatchTime?
    private var windowWasClosed = false
    private var generation: UInt64
    private let foregroundPID: pid_t?
    private let foregroundWindowID: CGWindowID?
    private var focusWasSuperseded = false
    private var completed = false
    private var revealGeneration: UInt64?
    private var revealedApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    private var observedExpectedActivation: Bool
    private var appWasReactivated = false

    init(item: SwitcherItem,
         restoresHiddenApp: Bool,
         usesSpaceHop: Bool,
         leavesFullscreen: Bool = false,
         observesCloseResult: Bool,
         closeWasRequested: Bool = false,
         generation: UInt64,
         foregroundPID: pid_t?,
         foregroundWindowID: CGWindowID?,
         isCurrent: (() -> Bool)?,
         completion: @escaping (Bool) -> Void) {
        self.isCurrent = isCurrent
        self.item = item
        self.restoresHiddenApp = restoresHiddenApp
        self.usesSpaceHop = usesSpaceHop
        self.leavesFullscreen = leavesFullscreen
        self.observesCloseResult = observesCloseResult
        self.closeWasRequested = closeWasRequested
        self.closeResultDeadline = closeWasRequested ? .now() + Self.closeResultGrace : nil
        self.generation = generation
        self.foregroundPID = foregroundPID
        self.foregroundWindowID = foregroundWindowID
        self.completion = completion
        self.deadline = .now() + Self.timeout
        self.observedExpectedActivation = !usesSpaceHop
    }

    private func activated(_ pid: pid_t) {
        if pid == item.pid {
            if observedExpectedActivation { appWasReactivated = true }
            observedExpectedActivation = true
        } else if pid != foregroundPID && pid != ProcessInfo.processInfo.processIdentifier {
            focusWasSuperseded = true
        }
    }

    func start() {
        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let app { self?.activated(app.processIdentifier) }
        }
        // A nested close may have finished this request before registration returned.
        guard !completed else {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            return
        }
        activationObserver = observer
        if restoresHiddenApp {
            revealedApp = NSRunningApplication(processIdentifier: item.pid)
        }
        guard closeWasRequested || canClose() else { cancel(); return }
        if usesSpaceHop {
            WindowActivator.activate(item, retry: false)
            generation = WindowActivator.currentActivationGeneration()
        } else if restoresHiddenApp {
            revealedApp?.unhide()
        }
        revealGeneration = WindowActivator.activationGeneration(for: item.pid)
        poll()
    }

    func cancel() {
        WindowActivator.finishPendingWindowClose(self, success: false)
    }

    func finish(success: Bool) {
        guard !completed else { return }
        completed = true
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        if restoresHiddenApp, !closeWasRequested || windowWasClosed,
           let revealGeneration,
           SwitcherSupport.shouldRestoreHiddenApp(
               revealGeneration: revealGeneration,
               currentGeneration: WindowActivator.activationGeneration(for: item.pid),
               appWasReactivated: appWasReactivated
           ),
           let app = revealedApp, app.processIdentifier == item.pid, !app.isTerminated,
           app.isEqual(NSRunningApplication(processIdentifier: item.pid)),
           usesSpaceHop || !app.isActive {
            app.hide()
        }
        completion(success)
    }

    private func canClose() -> Bool {
        guard !completed, DispatchTime.now() < deadline else { return false }
        if let isCurrent {
            guard isCurrent(), WindowActivator.isCurrentActivation(generation),
                  !focusWasSuperseded else { return false }
        }
        return !completed && DispatchTime.now() < deadline
    }

    private func poll() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pollInterval) { [weak self] in
            self?.advance()
        }
    }

    private func advance() {
        guard !completed, let id = item.windowID else { return }
        if closeWasRequested {
            inspectResult(id)
            return
        }
        guard canClose() else { cancel(); return }
        // A fullscreen exit may land on another Space. All other requests
        // wait for the exact window to reach a visible desktop.
        guard leavesFullscreen || !SpaceWindowBridge.isParkedOnHiddenSpace(id),
              WindowActivator.closeWindow(windowID: id, appPID: item.pid,
                                          windowOwnerPID: item.windowOwnerPID, authorize: canClose)
        else { poll(); return }
        closeWasRequested = true
        guard observesCloseResult else {
            WindowActivator.finishPendingWindowClose(self, success: true)
            return
        }
        closeResultDeadline = .now() + Self.closeResultGrace
        poll()
    }

    private func inspectResult(_ id: CGWindowID) {
        if WindowActivator.windowExistsForClose(windowID: id, ownerPID: item.windowOwnerPID) == false {
            windowWasClosed = true
            WindowActivator.finishPendingWindowClose(self, success: true)
            return
        }
        if let until = closeResultDeadline, DispatchTime.now() < until { poll(); return }

        // Completing may synchronously replace the selection. Recheck
        // before revealing a remaining window (for instance a save sheet).
        let reveal = canRevealRemainingWindow()
        let finished = WindowActivator.finishPendingWindowClose(self, success: true)
        if reveal && finished && canRevealRemainingWindow() { WindowActivator.activate(item, retry: false) }
    }

    private func canRevealRemainingWindow() -> Bool {
        guard !focusWasSuperseded, !appWasReactivated, WindowActivator.isCurrentActivation(generation),
              let foregroundPID, let foregroundWindowID,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == foregroundPID else { return false }
        // Native selection of another window in the same app does not change
        // our activation generation or send an app activation notification.
        let request = WindowActivator.windowCloseGeneration
        return WindowActivator.focusedWindowID(for: foregroundPID) == foregroundWindowID
            && isCurrent?() != false && !focusWasSuperseded && !appWasReactivated
            && WindowActivator.isCurrentActivation(generation) && request == WindowActivator.windowCloseGeneration
    }
}

private final class SwitcherAppActivationRetryState {
    private let targetPID: pid_t
    private var workspaceObserver: Any?
    private(set) var targetWasObservedFrontmost: Bool
    private(set) var isActive = true

    init(targetPID: pid_t) {
        self.targetPID = targetPID
        targetWasObservedFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication else { return }
            self?.observe(frontmostPID: app.processIdentifier)
        }
    }

    func observe(frontmostPID: pid_t?) {
        if frontmostPID == targetPID {
            targetWasObservedFrontmost = true
        }
    }

    func invalidate() {
        guard isActive else { return }
        isActive = false
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        workspaceObserver = nil
    }

    deinit {
        invalidate()
    }
}

fileprivate final class SwitcherWindowMinimizeRestore {
    let windowID: CGWindowID
    let targetPID: pid_t
    let targetWindowOwnerPID: pid_t
    let sourcePID: pid_t
    let sourceWindowID: CGWindowID?
    let sourceWindowOwnerPID: pid_t?

    private var observer: AXObserver?
    private var workspaceObserver: Any?
    private let lifecycleLock = NSLock()
    private var active = true
    fileprivate var minimizeIntentObserved = false
    private var minimizeCompletionRestoreScheduled = false
    private let targetBundleIdentifier: String?
    fileprivate let generation: UInt64
    private let sourceBundleIdentifier: String?

    init?(windowID: CGWindowID,
          targetPID: pid_t,
          targetWindowOwnerPID: pid_t,
          sourcePID: pid_t,
          sourceWindowID: CGWindowID?,
          sourceWindowOwnerPID: pid_t?,
          generation: UInt64,
          axWindow: AXUIElement? = nil) {
        guard Permissions.shared.accessibility else {
            return nil
        }

        let axApp = AXUIElementCreateApplication(targetWindowOwnerPID)
        AXUIElementSetMessagingTimeout(axApp, 0.35)
        // The element of this activation's target window is used when the
        // activation already resolved it; the lookup below stays the
        // fallback for the steps that run on their own.
        var observerRef: AXObserver?
        guard let windowElement = axWindow ?? WindowActivator.axElementForMinimizeRestore(windowID: windowID, in: axApp),
              AXObserverCreate(targetWindowOwnerPID, switcherWindowMinimizeRestoreCallback, &observerRef) == .success,
              let observer = observerRef else { return nil }

        self.windowID = windowID
        self.targetPID = targetPID
        self.targetWindowOwnerPID = targetWindowOwnerPID
        self.sourcePID = sourcePID
        self.sourceWindowID = sourceWindowID
        self.sourceWindowOwnerPID = sourceWindowOwnerPID
        self.generation = generation
        self.observer = observer
        self.targetBundleIdentifier = NSRunningApplication(processIdentifier: targetPID)?.bundleIdentifier
        self.sourceBundleIdentifier = NSRunningApplication(processIdentifier: sourcePID)?.bundleIdentifier

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverAddNotification(observer, windowElement, kAXWindowMiniaturizedNotification as CFString,
                                        refcon) == .success else {
            self.observer = nil
            return nil
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        // The window notification is required. These extra intent signals
        // are optional and an app can refuse each independently.
        for name in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification] {
            AXObserverAddNotification(observer, axApp, name as CFString, refcon)
        }
        if let button = WindowActivator.elementAttribute(windowElement, kAXMinimizeButtonAttribute as String) {
            AXObserverAddNotification(observer, button, switcherAXPressedNotification as CFString, refcon)
        }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleAppActivation(notification)
        }
    }

    func invalidate() {
        let shouldScheduleTeardown = lifecycleLock.withLock {
            guard active else { return false }
            active = false
            return true
        }
        guard shouldScheduleTeardown else { return }

        // AX callbacks belong to the main runloop. Detach the source on that
        // runloop first, then release the observer in the same turn while this
        // block still owns self. The callback refcon is unretained. Full
        // destruction does not send AXObserverRemoveNotification: the target
        // process drops the client when the observer port dies. A later path
        // that keeps the observer and drops only some notifications must still
        // remove those notifications; this activation has no such path.
        DispatchQueue.main.async { [self] in
            if let workspaceObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            }
            workspaceObserver = nil

            guard let source = self.observer.map(AXObserverGetRunLoopSource) else {
                return
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            withExtendedLifetime(self) {
                self.observer = nil
            }
        }
    }

    private var isActive: Bool {
        lifecycleLock.withLock { active }
    }

    func handle(notification: String) {
        guard isActive else { return }
        switch notification {
        case kAXWindowMiniaturizedNotification:
            minimizeIntentObserved = true
            scheduleMinimizeCompletionRestore()
        case switcherAXPressedNotification:
            minimizeIntentObserved = true
            scheduleMinimizeIntentRestore()
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            if minimizeIntentObserved { WindowActivator.restoreSourceAfterTargetMinimizeIntent(self) }
        default:
            break
        }
    }

    private func scheduleMinimizeIntentRestore() {
        scheduleRestorePulses(delays: [0.0, 0.01, 0.03, 0.06, 0.1, 0.16]
                              + denseRestoreDelays(from: 0.24, through: 1.0, step: 0.04),
                              completionDelay: 1.12)
    }

    private func scheduleMinimizeCompletionRestore() {
        guard !minimizeCompletionRestoreScheduled else { return }
        minimizeCompletionRestoreScheduled = true
        scheduleRestorePulses(delays: denseRestoreDelays(from: 0.0, through: 0.45, step: 0.003),
                              completionDelay: 0.5)
    }

    private func scheduleRestorePulses(delays: [TimeInterval], completionDelay: TimeInterval) {
        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.minimizeIntentObserved else { return }
                WindowActivator.restoreSourceAfterTargetMinimizeIntent(self,
                                                                       keepPending: true,
                                                                       allowSystemPromotion: true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + completionDelay) { [weak self] in
            guard let self, self.minimizeIntentObserved else { return }
            WindowActivator.restoreSourceAfterTargetMinimizeIntent(self,
                                                                   allowSystemPromotion: true)
            WindowActivator.cancelPendingMinimizeRestore(self)
        }
    }

    private func denseRestoreDelays(from start: TimeInterval,
                                    through end: TimeInterval,
                                    step: TimeInterval) -> [TimeInterval] {
        guard step > 0, end >= start else { return [] }
        var delays: [TimeInterval] = []
        var delay = start
        while delay <= end + 0.0001 {
            delays.append(delay)
            delay += step
        }
        return delays
    }

    fileprivate func matchesTargetBundle(_ pid: pid_t?) -> Bool {
        guard let pid,
              pid != targetPID,
              pid != sourcePID,
              let targetBundleIdentifier,
              targetBundleIdentifier != sourceBundleIdentifier else { return false }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == targetBundleIdentifier
    }

    fileprivate func matchesTargetBundle(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != targetPID,
              app.processIdentifier != sourcePID,
              let targetBundleIdentifier,
              targetBundleIdentifier != sourceBundleIdentifier else { return false }
        return app.bundleIdentifier == targetBundleIdentifier
    }

    fileprivate func restoreAfterTargetBundleActivation() {
        guard minimizeIntentObserved else { return }
        WindowActivator.restoreSourceAfterTargetMinimizeIntent(self,
                                                               keepPending: true,
                                                               allowSystemPromotion: true)
    }

    private func handleAppActivation(_ notification: Notification) {
        guard isActive,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        if minimizeIntentObserved {
            WindowActivator.restoreSourceAfterTargetMinimizeIntent(self,
                                                                   keepPending: true,
                                                                   allowSystemPromotion: true)
            return
        }
        let activatedMatchesTargetBundle = app.processIdentifier == targetWindowOwnerPID
            || matchesTargetBundle(app)
        guard !SwitcherSupport.shouldKeepMinimizeRestoreObserver(targetPID: targetPID,
                                                                 sourcePID: sourcePID,
                                                                 activatedPID: app.processIdentifier,
                                                                 activatedMatchesTargetBundle: activatedMatchesTargetBundle) else {
            if activatedMatchesTargetBundle {
                restoreAfterTargetBundleActivation()
            }
            return
        }
        WindowActivator.cancelPendingMinimizeRestore()
    }

}

private func switcherWindowMinimizeRestoreCallback(_ observer: AXObserver,
                                                   _ element: AXUIElement,
                                                   _ notification: CFString,
                                                   _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let restore = Unmanaged<SwitcherWindowMinimizeRestore>.fromOpaque(refcon).takeUnretainedValue()
    restore.handle(notification: notification as String)
}
