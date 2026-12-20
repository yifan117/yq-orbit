// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Reworked placement transactions, AX settling, input routing and gesture handling.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import CoreGraphics
import QuartzCore

enum WindowLayoutError: Equatable {
    case missingAccessibility
    case noWindow
    case noRestore
    case failed
}

enum WindowLayoutResult: Equatable {
    case success(restored: Bool)
    case failure(WindowLayoutError)
}

/// Window placement through explicit panel actions, global shortcuts and an
/// optional pointer gesture. The active taps only perform Accessibility work
/// after a deliberate gesture. Edge snapping changes an event only after the
/// same window has visibly followed the pointer to the top of a screen.
final class WindowLayoutService: ObservableObject {
    static let shared = WindowLayoutService()

    @Published private(set) var lastResult: WindowLayoutResult?
    /// Bumped on every published result, so a late settle failure can tell
    /// whether it still owns the feedback slot.
    private var resultGeneration = 0
    @Published private(set) var failedShortcutActions: Set<WindowLayoutAction> = []
    @Published private(set) var directionalShortcutRegistrationFailed = false
    @Published private(set) var isGestureRunning = false

    private var frameHistory = WindowLayoutHistory()
    private var lastActions: [WindowLayoutWindowKey: WindowLayoutAction] = [:]
    // What a window measured before the first placement of a run of snaps put
    // it where it is now. Dragging it out of the snapped place hands this size
    // back, so half then maximize still returns to the size before the half.
    private var restoreFrames: [WindowLayoutWindowKey: WindowLayoutFrame] = [:]
    // Where each window's last placement left it, as requested and as read
    // back, minimum sizes included. Both the side cycle and drag restoration
    // must distinguish a settled placement from a later change by hand.
    private var settledFrames: [WindowLayoutWindowKey: WindowLayoutSettledFrame] = [:]
    private var hotKeyRefs: [WindowLayoutAction: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    private var registeredShortcuts: [WindowLayoutAction: GlobalShortcut] = [:]
    private var directionalHotKeyRef: EventHotKeyRef?
    private var registeredDirectionalTrigger: WindowDirectionalTrigger?
    private var directionalModifierHold: WindowDirectionalModifierHold?
    private var directionalModifierButtons = WindowDirectionalModifierButtons()
    private var directionalSession: WindowDirectionalSession?
    private var directionalTimer: Timer?
    private var directionalIndicatorPanel: NSPanel?
    private var directionalModifierTap: CFMachPort?
    private var directionalModifierTapSource: CFRunLoopSource?
    // A key-triggered layout takes priority over other session taps until release.
    private var directionalTap: CFMachPort?
    private var directionalTapSource: CFRunLoopSource?
    private var pointerTap: CFMachPort?
    private var pointerTapSource: CFRunLoopSource?
    private var registeredPointerDemand: WindowLayoutPointerDemand = []
    private var pointerTapDemand: WindowLayoutPointerDemand = []
    private var activeGesture: WindowPointerGesture?
    private var pendingGesture: PendingWindowGesture?
    private var edgeSnapPressOrigin: CGPoint?
    private var edgeSnapPressCandidate: WindowServerWindowCandidate?
    private var edgeSnapSequenceSuppressed = false
    private var edgeSnapSystemDrag = WindowEdgeSnapSystemDrag.idle
    private var edgeSnapOptionClaims: UInt64 = 0
    private var edgeSnapResolveAttempts = 0
    private var edgeSnapLastResolveAt: TimeInterval = 0
    private var edgeSnapDrag: WindowEdgeSnapDrag?
    private var edgeSnapSequenceGeneration = 0
    private var edgeSnapResolving = false
    private var edgeSnapLastPointer: CGPoint?
    private var edgeSnapTrail = WindowEdgeSnapPointerTrail()
    /// The move gesture supplies the window identity and subsequent drag steps.
    private var edgeSnapFollowsMoveGesture = false
    /// The pending look once the pointer stops, since a stop sends no event.
    /// Only one waits at a time, and a reset moves the generation on, which
    /// drops it.
    private var edgeSnapStillCheckGeneration = 0
    private var edgeSnapStillCheckPending = false
    private let edgeSnapResolveQueue = DispatchQueue(label: "com.yqsoftware.utilities.edge-snap-resolve",
                                                     qos: .userInitiated)
    private var edgeSnapPreviewPanel: NSPanel?
    private var edgeSnapPreviewGeneration = 0
    private var assistiveModeSuspensions: [CGWindowID: EnhancedUserInterfaceSuspension] = [:]
    private var settleTimers: [CGWindowID: Timer] = [:]
    private var gestureAssistiveMode: EnhancedUserInterfaceSuspension?
    private var ignoredAppsActivationObserver: NSObjectProtocol?
    /// Stamped on the press this service gives back to the system so none of
    /// our own taps mistake it for a fresh one.
    private static let syntheticEventMarker: Int64 = 0x564F5253
    /// Read on every pointer event, so it is resolved once instead of per
    /// click.
    private static let ownProcessID = Int64(getpid())
    private let frameTolerance = WindowLayoutGeometry.frameTolerance
    private let anchorTolerance: CGFloat = 36
    private let moveGestureUpdateInterval: TimeInterval = 1.0 / 120.0
    // AX frame mutations are not atomic. Complex windows can visibly render
    // the intermediate size and position when they receive resize writes at
    // pointer-reporting speed, so resize is deliberately coalesced to 60 Hz.
    private let resizeGestureUpdateInterval: TimeInterval = 1.0 / 60.0
    private let edgeSnapSampleInterval: TimeInterval = 1.0 / 30.0
    private let edgeSnapResolveAttemptLimit = 4

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    func syncWithPreferences() {
        let ignored = WindowLayoutIgnoredApps.shared
        ignored.reload()
        let available = AppFeature.windowLayout.isAvailable
        let trusted = SessionActivitySupport.tapShouldRun(featureWanted: available,
            accessibilityGranted: AXIsProcessTrusted(), sessionIsActive: SessionActivity.shared.isActive)
        func enabled(_ key: String) -> Bool {
            available && UserDefaults.standard.bool(forKey: key)
        }
        let keys = enabled(DefaultsKey.windowLayoutShortcutsEnabled) && trusted
        let direction = enabled(DefaultsKey.windowDirectionalEnabled) && trusted
        var requested: WindowLayoutPointerDemand = []
        if enabled(DefaultsKey.windowGestureEnabled) && trusted { requested.insert(.gesture) }
        if edgeSnapCanTrack && trusted { requested.insert(.edgeSnap) }
        let warp = enabled(DefaultsKey.pointerDisplayEnabled)
        syncIgnoredAppsActivationObserver(inputsEnabled: keys || direction || warp || !requested.isEmpty)

        let front = NSWorkspace.shared.frontmostApplication
        let paused = ignored.contains(bundleID: front?.bundleIdentifier, executablePath: front?.executableURL?.path)
        if keys && !paused && !ShortcutCapture.isCapturing { registerHotkeys() }
        else { unregisterHotkeys() }

        if paused { requested = [] }
        let removed = pointerTapDemand.subtracting(requested)
        if removed.contains(.gesture) { stopGestureTracking() }
        if removed.contains(.edgeSnap) { stopEdgeSnapTracking() }
        let previous = pointerTap
        syncPointerTap(for: requested)
        isGestureRunning = pointerTapDemand.contains(.gesture)

        // A newly installed pointer tap changes event ordering. Restore
        // precedence for the directional listener before registering keys.
        if direction && !paused && !ShortcutCapture.isCapturing {
            if pointerTap != nil && pointerTap !== previous { reorderDirectionalInput() }
            registerDirectionalHotkey()
        } else {
            unregisterDirectionalHotkey()
        }
        PointerDisplayService.shared.syncWithPreferences()
    }

    private func reorderDirectionalInput() {
        if directionalModifierTap != nil {
            unregisterDirectionalHotkey()
            return
        }
        guard directionalTap != nil else { return }
        stopDirectionalTap()
        guard !startDirectionalTap() else { return }
        cancelDirectionalGesture()
        directionalShortcutRegistrationFailed = true
    }

    private func syncIgnoredAppsActivationObserver(inputsEnabled: Bool) {
        let shouldObserve = inputsEnabled && !WindowLayoutIgnoredApps.shared.apps.isEmpty
        if shouldObserve {
            guard ignoredAppsActivationObserver == nil else { return }
            ignoredAppsActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.syncWithPreferences()
            }
        } else if let ignoredAppsActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(ignoredAppsActivationObserver)
            self.ignoredAppsActivationObserver = nil
        }
    }

    /// Stops every Window Layout input hook before Accessibility is revoked or
    /// the process terminates. Idempotent so permission and feature changes can
    /// call it freely.
    func suspend() {
        unregisterHotkeys()
        unregisterDirectionalHotkey()
        stopGestureTracking()
        stopEdgeSnapTracking()
        stopPointerTap()
        isGestureRunning = false
        if let ignoredAppsActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(ignoredAppsActivationObserver)
            self.ignoredAppsActivationObserver = nil
        }
        for timer in settleTimers.values { timer.invalidate() }
        settleTimers.removeAll()
        let suspensions = assistiveModeSuspensions.values
        assistiveModeSuspensions.removeAll()
        // With the grant already revoked there is no safe way to touch the
        // apps again; the flag comes back when the assistive client sets it.
        guard AXIsProcessTrusted() else { return }
        for suspension in suspensions { suspension.resume() }
    }

    func shortcutConflictTitle(_ shortcut: GlobalShortcut) -> String? {
        shortcutConflictTitle(shortcut, excluding: nil)
    }

    func shortcutConflictTitle(_ shortcut: GlobalShortcut, excluding excluded: WindowLayoutAction?,
                               includingDirectional: Bool = true) -> String? {
        guard AppFeature.windowLayout.isAvailable else { return nil }
        let actionsEnabled = UserDefaults.standard.bool(forKey: DefaultsKey.windowLayoutShortcutsEnabled)
        let directional = includingDirectional
            && UserDefaults.standard.bool(forKey: DefaultsKey.windowDirectionalEnabled)
            ? UserDefaults.standard.string(forKey: DefaultsKey.windowDirectionalShortcut)
                .flatMap(GlobalShortcut.init(storageValue:)) : nil
        guard actionsEnabled || directional != nil else { return nil }
        switch WindowLayoutShortcutConflict.find(shortcut, directional: directional,
                                                 excluding: excluded,
                                                 actionShortcut: { actionsEnabled ? $0.savedShortcut : nil }) {
        case .directional:
            return WindowDirectionalStrings.localized(L10n.shared.language).title
        case .action(let action):
            return action.title(FeatureStrings.windowLayout(L10n.shared.language))
        case nil:
            return nil
        }
    }

    func directionalShortcutConflictTitle(_ shortcut: GlobalShortcut) -> String? {
        if let role = GlobalShortcutRole.conflict(for: shortcut, excluding: nil) {
            return role.title(L10n.shared.s)
        }
        return shortcutConflictTitle(shortcut, excluding: nil, includingDirectional: false)
    }

    @discardableResult
    func apply(_ action: WindowLayoutAction) -> WindowLayoutResult {
        guard AXIsProcessTrusted() else { return finish(.failure(.missingAccessibility)) }
        guard let target = focusedTarget(for: action) else { return finish(.failure(.noWindow)) }
        pruneWindowState(keeping: target.key)

        switch action {
        case .restore: return finish(restorePrevious(target))
        case .fullScreen: return finish(toggleFullScreen(target))
        default: break
        }

        let screens = NSScreen.screens
        guard let source = bestScreen(for: target.frame, screens: screens) else {
            return finish(.failure(.failed))
        }
        if action == .nextDisplay || action == .previousDisplay {
            guard let next = adjacentScreen(to: source, screens: screens, movingForward: action == .nextDisplay)
            else { return finish(.failure(.failed)) }
            let rect = WindowLayoutGeometry.rectForDisplay(current: appKitFrame(fromAX: target.frame),
                sourceVisibleFrame: source.windowLayoutVisibleFrame,
                destinationVisibleFrame: next.windowLayoutVisibleFrame)
            return moveWithHistory(target, from: target.frame, action: action) {
                self.setFrame(self.axFrame(fromAppKit: rect), targetRect: rect,
                              screenVisibleFrame: next.windowLayoutVisibleFrame,
                              action: action, on: target.window, windowKey: target.key)
            }
        }

        let thirds = WindowLayoutSideRepeat.cyclesThirds
        if let crossing = WindowLayoutGeometry.displayCrossing(for: action,
                previousAction: lastActions[target.key], sideRepeatCyclesThirds: thirds) {
            let expected = placement(for: action, current: target.frame, visibleFrame: source.windowLayoutVisibleFrame)
            if accepted(actual: target.frame, targetRect: expected.rect, action: action),
               let next = neighbourScreen(to: source, screens: screens, direction: crossing.direction) {
                return applyPlacement(crossing.action, to: target, visibleFrame: next.windowLayoutVisibleFrame,
                                      cyclesRepeatedAction: false)
            }
        }
        return applyPlacement(action, to: target, visibleFrame: source.windowLayoutVisibleFrame,
                              sideRepeatCyclesThirds: thirds)
    }

    private func restorePrevious(_ target: WindowLayoutTarget) -> WindowLayoutResult {
        let key = target.key
        guard let frame = frameHistory.popPrevious(for: key, current: target.frame) else {
            return .failure(.noRestore)
        }
        guard setFrame(frame, on: target.window, windowKey: key) else {
            frameHistory.record(frame, for: key)
            return .failure(.failed)
        }
        lastActions[key] = nil
        restoreFrames[key] = nil
        return .success(restored: true)
    }

    private func toggleFullScreen(_ target: WindowLayoutTarget) -> WindowLayoutResult {
        // Retire outstanding writes before handing frame ownership to macOS.
        cancelSettle(for: target.windowID)
        assistiveModeSuspensions.removeValue(forKey: target.windowID)?.resume()
        let attribute = "AXFullScreen" as CFString
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(target.window, attribute, &value)
        let leaving = (value as? NSNumber)?.boolValue == true
        let requested = (leaving ? kCFBooleanFalse : kCFBooleanTrue) as CFTypeRef
        guard AXUIElementSetAttributeValue(target.window, attribute, requested) == .success else {
            return .failure(.failed)
        }
        lastActions[target.key] = leaving ? nil : .fullScreen
        return .success(restored: false)
    }

    // Both display transfers and ordinary placements reserve their undo
    // entry before AX can run a nested event loop.
    private func moveWithHistory(_ target: WindowLayoutTarget, from prior: WindowLayoutFrame,
                                 action: WindowLayoutAction, perform: () -> Bool) -> WindowLayoutResult {
        frameHistory.record(prior, for: target.key)
        guard perform() else {
            frameHistory.discardLatest(for: target.key)
            return finish(.failure(.failed))
        }
        lastActions[target.key] = action
        return finish(.success(restored: false))
    }

    /// Publish one result per action, including a failure before any AX write.
    @discardableResult
    private func finish(_ result: WindowLayoutResult) -> WindowLayoutResult {
        resultGeneration += 1
        lastResult = result
        return result
    }

    private func applyPlacement(_ action: WindowLayoutAction,
                                to target: WindowLayoutTarget,
                                visibleFrame: NSRect,
                                historyFrame: WindowLayoutFrame? = nil,
                                cyclesRepeatedAction: Bool = true,
                                sideRepeatCyclesThirds: Bool = false) -> WindowLayoutResult {
        let previous = cyclesRepeatedAction ? lastActions[target.key] : nil
        let press = WindowLayoutGeometry.sideCyclePress(for: action, cyclesThirds: sideRepeatCyclesThirds)
        let settled = settledFrames[target.key]
        let resume = press != nil && previous != nil
            && WindowLayoutGeometry.sideCycleResumes(pressing: action, settled: settled)
            && WindowLayoutGeometry.sideCycleContinues(current: target.frame, settled: settled, tolerance: frameTolerance)
        let resolved = WindowLayoutGeometry.effectiveAction(for: action, current: appKitFrame(fromAX: target.frame),
            visibleFrame: visibleFrame, previousAction: previous, sideRepeatCyclesThirds: resume)
        let goal = placement(for: resolved, current: target.frame, visibleFrame: visibleFrame)
        if goal.frame == target.frame {
            lastActions[target.key] = resolved
            let remember = press != nil || UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapRestoreOnDrag)
            settledFrames[target.key] = remember
                ? WindowLayoutSettledFrame(requested: goal.frame, actual: target.frame, pressedAction: press) : nil
            return finish(.success(restored: false))
        }

        let prior = historyFrame ?? target.frame
        return moveWithHistory(target, from: prior, action: resolved) {
            let saved = self.restoreFrames[target.key]
            let before = WindowLayoutTarget(window: target.window, key: target.key, frame: prior)
            let start = saved == nil || !self.isSnapped(before)
            guard self.setFrame(goal.frame, targetRect: goal.rect, screenVisibleFrame: visibleFrame,
                                action: resolved, on: target.window, windowKey: target.key, cyclePress: press)
            else {
                self.restoreFrames[target.key] = saved
                return false
            }
            if start { self.restoreFrames[target.key] = prior }
            return true
        }
    }

    /// Whether the window still sits where its last placement put it. A window
    /// moved or resized by hand since then is no longer snapped.
    private func isSnapped(_ target: WindowLayoutTarget) -> Bool {
        guard let action = lastActions[target.key],
              action != .fullScreen,
              let settled = settledFrames[target.key] else { return false }
        return target.frame.isClose(to: settled.actual, tolerance: frameTolerance)
            || target.frame.isClose(to: settled.requested, tolerance: frameTolerance)
    }

    private func focusedTarget(for action: WindowLayoutAction) -> WindowLayoutTarget? {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        let key = NSApp.keyWindow
        let local = NSApp.isActive && key?.styleMask.contains(.resizable) == true && !(key is NSPanel)
        let front = local ? ownPID : NSWorkspace.shared.frontmostApplication?.processIdentifier
        let order = [front].compactMap { $0 } + WindowUseTracker.shared.apps
        guard let visible = onScreenWindowIDs() else { return nil }
        var checked = Set<pid_t>()
        for pid in order where checked.insert(pid).inserted {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { continue }
            if !(local && pid == ownPID) {
                guard app.activationPolicy == .regular, !app.isHidden, app.bundleIdentifier != ownBundle else { continue }
            }
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 0.35)
            func candidate(_ window: AXUIElement) -> WindowLayoutTarget? {
                target(from: window, app: app, onScreenWindowIDs: visible, capability: action.targetCapability)
            }
            if let match = windowAttribute(root, kAXFocusedWindowAttribute as String).flatMap(candidate)
                ?? windowAttribute(root, kAXMainWindowAttribute as String).flatMap(candidate) {
                return match
            }
            for window in windowsAttribute(root) ?? [] {
                if let match = candidate(window) { return match }
            }
        }
        return nil
    }

    private func target(from window: AXUIElement,
                        app: NSRunningApplication,
                        onScreenWindowIDs: Set<CGWindowID>,
                        capability: WindowLayoutTargetCapability) -> WindowLayoutTarget? {
        // The app named this element as its focused, main or listed window.
        guard SwitcherSupport.describesWindow(role: role(of: window), bundleIdentifier: app.bundleIdentifier),
              !boolAttribute(window, kAXMinimizedAttribute as String),
              stringAttribute(window, kAXSubroleAttribute as String) != "AXFloatingWindow",
              let windowID = AXWindowResolver.windowID(for: window),
              onScreenWindowIDs.contains(windowID),
              let frame = frame(of: window),
              frame.size.width > 80,
              frame.size.height > 80
        else { return nil }
        let fullScreen = boolAttribute(window, "AXFullScreen")
        switch capability {
        case .fullScreen: guard canSetFullScreen(on: window) else { return nil }
        case .position: guard !fullScreen, canSetPosition(on: window) else { return nil }
        case .frame: guard !fullScreen, canSetFrame(on: window) else { return nil }
        }
        let key = WindowLayoutWindowKey(
            processID: app.processIdentifier,
            processLaunchTime: WindowLayoutProcessStartTime(of: app.processIdentifier),
            windowID: windowID,
            application: app,
            element: window
        )
        return WindowLayoutTarget(window: window, key: key, frame: frame)
    }

    private func onScreenWindowIDs() -> Set<CGWindowID>? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return Set(windows.compactMap {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        })
    }

    /// Removes histories whose process or window no longer exists. This runs
    /// only for an explicit layout action, never from a timer or input tap.
    private func pruneWindowState(keeping current: WindowLayoutWindowKey) {
        // A fresh session has nothing to prune, and the window-server and
        // launch-time lookups below cost more than the placement itself.
        guard !frameHistory.isEmpty || !lastActions.isEmpty
                || !settledFrames.isEmpty || !restoreFrames.isEmpty else { return }
        guard var activeWindows = activeWindows() else { return }
        activeWindows.insert(current)
        frameHistory.removeStaleWindows(keeping: activeWindows)
        lastActions = lastActions.filter { activeWindows.contains($0.key) }
        settledFrames = settledFrames.filter { activeWindows.contains($0.key) }
        restoreFrames = restoreFrames.filter { activeWindows.contains($0.key) }
    }

    private func activeWindows() -> WindowLayoutActiveWindows? {
        guard let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var sampled = Set<pid_t>()
        var active = WindowLayoutActiveWindows()
        for row in windows where (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 {
            guard let pid = row[kCGWindowOwnerPID as String] as? NSNumber,
                  let id = row[kCGWindowNumber as String] as? NSNumber else { continue }
            // The active index stores the launch observation for the entire PID.
            let owner = pid.int32Value
            let first = sampled.insert(owner).inserted
            active.insert(processID: owner, windowID: id.uint32Value,
                          processLaunchTime: first ? WindowLayoutProcessStartTime(of: owner) : nil)
        }
        return active.isEmpty ? nil : active
    }

    private func placement(for action: WindowLayoutAction,
                           current: WindowLayoutFrame,
                           visibleFrame: NSRect) -> WindowLayoutPlacement {
        let rect = WindowLayoutGeometry.rect(for: action,
                                             current: appKitFrame(fromAX: current),
                                             visibleFrame: visibleFrame,
                                             windowGap: WindowLayoutGaps.windowGap,
                                             screenGap: WindowLayoutGaps.screenGap,
                                             marginPercent: WindowLayoutMargin.percent)
        let integral = rect.integral
        return WindowLayoutPlacement(frame: axFrame(fromAppKit: integral), rect: integral)
    }

    private func setFrame(_ frame: WindowLayoutFrame,
                          on window: AXUIElement,
                          windowKey: WindowLayoutWindowKey) -> Bool {
        setFrame(frame,
                 targetRect: appKitFrame(fromAX: frame),
                 screenVisibleFrame: bestScreen(for: frame)?.visibleFrame ?? appKitFrame(fromAX: frame),
                 action: .restore,
                 on: window,
                 windowKey: windowKey)
    }

    private func setFrame(_ frame: WindowLayoutFrame,
                          targetRect: NSRect,
                          screenVisibleFrame: NSRect,
                          action: WindowLayoutAction,
                          on window: AXUIElement,
                          windowKey: WindowLayoutWindowKey,
                          cyclePress: WindowLayoutAction? = nil) -> Bool {
        let id = windowKey.windowID
        cancelSettle(for: id)
        assistiveModeSuspensions.removeValue(forKey: id)?.resume()
        assistiveModeSuspensions[id] = EnhancedUserInterfaceSuspension.suspend(forAppOf: window)
        let before = self.frame(of: window)
        settledFrames.removeValue(forKey: windowKey)

        let complete = attempt(frame, targetRect: targetRect, visibleFrame: screenVisibleFrame,
                               action: action, on: window)
        if complete { assistiveModeSuspensions.removeValue(forKey: id)?.resume() }
        // Drag restore needs a provisional frame during a delayed commit.
        // Side cycling alone should remember only an accepted placement.
        let remember = complete
            ? (cyclePress != nil || UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapRestoreOnDrag))
            : UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapRestoreOnDrag)
        if remember {
            let observed = (complete ? self.frame(of: window) : before) ?? frame
            settledFrames[windowKey] = WindowLayoutSettledFrame(requested: frame, actual: observed,
                                                               pressedAction: cyclePress)
            if complete && !observed.isClose(to: frame, tolerance: frameTolerance) {
                scheduleSettledFrameRefresh(for: window, windowKey: windowKey, targetRect: targetRect, action: action)
            }
        }
        if !complete {
            // Delay failure until the application has had time to commit
            // its resize. Reserve the feedback generation published next.
            scheduleSettle(SettleContext(window: window, windowID: id, frame: frame, targetRect: targetRect,
                screenVisibleFrame: screenVisibleFrame, action: action, original: before,
                previousAction: lastActions[windowKey], previousRestoreFrame: restoreFrames[windowKey],
                cyclePress: cyclePress, windowKey: windowKey, resultGeneration: resultGeneration + 1), attempt: 0)
        }
        return true
    }

    /// Observation only: re-reads the frame once the app has had time to
    /// commit a late resize and records it as the settled frame. Nothing is
    /// re-applied or restored, unlike the settle path, and the next placement
    /// cancels it through cancelSettle like any settle timer.
    private func scheduleSettledFrameRefresh(for window: AXUIElement,
                                             windowKey: WindowLayoutWindowKey,
                                             targetRect: NSRect,
                                             action: WindowLayoutAction) {
        let windowID = windowKey.windowID
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.settleTimers[windowID] = nil
            // The user may have resized or dragged the window by hand in
            // the meantime; the lenient acceptance alone would record that
            // as settled and let the next side action cycle from it. Only a
            // frame that moved toward the request counts as the late commit.
            guard let settled = self.settledFrames[windowKey],
                  let actual = self.frame(of: window),
                  WindowLayoutGeometry.settledFrameRefreshAccepts(actual: actual,
                                                                  settled: settled,
                                                                  tolerance: self.frameTolerance),
                  actual.isClose(to: settled.requested, tolerance: self.frameTolerance)
                    || self.accepted(actual: actual, targetRect: targetRect, action: action)
            else { return }
            self.settledFrames[windowKey] = WindowLayoutSettledFrame(requested: settled.requested,
                                                                     actual: actual,
                                                                     pressedAction: settled.pressedAction)
        }
        settleTimers[windowID] = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func scheduleSettle(_ context: SettleContext, attempt: Int) {
        let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.settleTimers[context.windowID] = nil
            self.continueSettle(context, attempt: attempt)
        }
        settleTimers[context.windowID] = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func continueSettle(_ context: SettleContext, attempt: Int) {
        func retry() -> Bool {
            self.attempt(context.frame, targetRect: context.targetRect,
                         visibleFrame: context.screenVisibleFrame, action: context.action, on: context.window)
        }
        if verified(context) || retry() {
            concludeSettle(context, success: true)
        } else if attempt == 0 {
            scheduleSettle(context, attempt: 1)
        } else if let start = context.original, shouldUseMaximizeFallback(for: context.action) {
            let full = WindowLayoutGeometry.rect(for: .maximize, current: appKitFrame(fromAX: start),
                                                 visibleFrame: context.screenVisibleFrame)
            applyFrame(axFrame(fromAppKit: full), on: context.window)
            concludeSettle(context, success: retry())
        } else {
            concludeSettle(context, success: false)
        }
    }

    private func verified(_ context: SettleContext) -> Bool {
        guard let actual = frame(of: context.window) else { return false }
        return actual.isClose(to: context.frame, tolerance: frameTolerance)
            || accepted(actual: actual, targetRect: context.targetRect, action: context.action)
    }

    // The action already reported success while the window was settling, so a
    // refusal this late restores the window, undoes the bookkeeping and
    // republishes the result the panel feedback listens to.
    private func concludeSettle(_ context: SettleContext, success: Bool) {
        let key = context.windowKey
        assistiveModeSuspensions.removeValue(forKey: context.windowID)?.resume()
        if success {
            let remember = context.cyclePress != nil || UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapRestoreOnDrag)
            if remember {
                let measured = frame(of: context.window) ?? context.frame
                settledFrames[context.windowKey] = WindowLayoutSettledFrame(requested: context.frame,
                    actual: measured, pressedAction: context.cyclePress)
            }
            return
        }

        settledFrames.removeValue(forKey: context.windowKey)
        restoreFrames[key] = context.previousRestoreFrame
        if let prior = context.original { applyFrame(prior, on: context.window) }
        switch context.action {
        case .restore: frameHistory.record(context.frame, for: key)
        default: frameHistory.discardLatest(for: key)
        }
        lastActions[key] = context.previousAction
        if resultGeneration == context.resultGeneration { lastResult = .failure(.failed) }
    }

    private func cancelSettle(for windowID: CGWindowID) {
        settleTimers.removeValue(forKey: windowID)?.invalidate()
    }

    private func attempt(_ frame: WindowLayoutFrame,
                         targetRect: NSRect,
                         visibleFrame: NSRect,
                         action: WindowLayoutAction,
                         on window: AXUIElement) -> Bool {
        for _ in 0..<3 {
            applyFrame(frame,
                       targetRect: targetRect,
                       visibleFrame: visibleFrame,
                       action: action,
                       on: window)
            guard let actual = self.frame(of: window) else { continue }
            if actual.isClose(to: frame, tolerance: frameTolerance)
                || accepted(actual: actual, targetRect: targetRect, action: action) {
                return true
            }
        }
        return false
    }

    private func shouldUseMaximizeFallback(for action: WindowLayoutAction) -> Bool {
        switch action {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf, .centerHalf,
                .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds, .centerTwoThirds,
                .topThird, .middleThird, .bottomThird, .topTwoThirds, .bottomTwoThirds,
                .topQuarter, .upperMiddleQuarter, .lowerMiddleQuarter, .bottomQuarter,
                .leftQuarter, .leftMiddleQuarter, .rightMiddleQuarter, .rightQuarter,
                .topLeftSixth, .topCenterSixth, .topRightSixth,
                .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
                .topLeft, .topRight, .bottomLeft, .bottomRight, .marginMaximize:
            return true
        default:
            return false
        }
    }

    private func applyFrame(_ frame: WindowLayoutFrame, on window: AXUIElement) {
        for _ in 0..<2 {
            _ = setSize(frame.size, on: window)
            _ = setPosition(frame.origin, on: window)
        }
    }

    private func applyFrame(_ frame: WindowLayoutFrame,
                            targetRect: NSRect,
                            visibleFrame: NSRect,
                            action: WindowLayoutAction,
                            on window: AXUIElement) {
        func align(_ size: CGSize) {
            let rect = WindowLayoutGeometry.anchoredRect(for: action, targetRect: targetRect,
                                                         actualSize: size, visibleFrame: visibleFrame)
            _ = setPosition(axFrame(fromAppKit: rect).origin, on: window)
        }
        // Each resize may impose a new minimum. Keep the most recent
        // measurement across a failed read, then align once more at the end.
        var size = frame.size
        align(size)
        for _ in 0..<2 {
            _ = setSize(frame.size, on: window)
            size = self.frame(of: window)?.size ?? size
            align(size)
        }
    }

    private func accepted(actual: WindowLayoutFrame,
                          targetRect: NSRect,
                          action: WindowLayoutAction) -> Bool {
        let actualRect = appKitFrame(fromAX: actual)
        return WindowLayoutGeometry.accepts(actualRect: actualRect,
                                            targetRect: targetRect,
                                            action: action,
                                            anchorTolerance: anchorTolerance)
    }

    // MARK: - Shortcuts

    private func registerHotkeys() {
        let bindings = WindowLayoutAction.shortcutActions.compactMap { action in
            action.savedShortcut.map { (action, $0) }
        }
        let wanted = Dictionary(uniqueKeysWithValues: bindings)
        guard hotKeyRefs.isEmpty || registeredShortcuts != wanted else { return }
        unregisterHotkeys()
        ensureHotKeyEventHandler()
        var rejected = Set<WindowLayoutAction>()
        for (action, shortcut) in bindings {
            guard let ref = register(shortcut, signature: 0x5655_574C, number: action.shortcutID) else {
                rejected.insert(action)
                continue
            }
            hotKeyRefs[action] = ref
            SystemShortcutTakeover.claim(action.shortcutKey, shortcut: shortcut)
        }
        registeredShortcuts = wanted
        failedShortcutActions = rejected
    }

    private func register(_ shortcut: GlobalShortcut, signature: OSType, number: UInt32) -> EventHotKeyRef? {
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: number)
        let result = RegisterEventHotKey(shortcut.carbonKeyCode, shortcut.carbonModifiers, id,
                                         GetEventDispatcherTarget(), 0, &reference)
        return result == noErr ? reference : nil
    }

    private func ensureHotKeyEventHandler() {
        guard eventHandler == nil else { return }
        var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, data in
            guard let event, let data else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            let host = Unmanaged<WindowLayoutService>.fromOpaque(data).takeUnretainedValue()
            return host.routeHotkey(key, pressed: GetEventKind(event) == UInt32(kEventHotKeyPressed))
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    private func routeHotkey(_ key: EventHotKeyID, pressed: Bool) -> OSStatus {
        switch key.signature {
        case 0x5655_5744:
            DispatchQueue.main.async {
                guard self.directionalHotKeyRef != nil, !ShortcutCapture.isCapturing else { return }
                if pressed { self.beginDirectionalGesture() } else { self.finishDirectionalGesture() }
            }
        case 0x5655_574C where pressed:
            guard let action = WindowLayoutAction(shortcutID: key.id) else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { self.apply(action) }
        default:
            return OSStatus(eventNotHandledErr)
        }
        return noErr
    }

    /// Lets go of the layout keys while a shortcut field is listening, so the
    /// user can record a combination the layout actions already use. The
    /// gesture tap is left alone: it watches the mouse, not the keyboard. The
    /// next `syncWithPreferences` takes the keys back.
    func suspendShortcuts() {
        unregisterHotkeys()
        unregisterDirectionalHotkey()
    }

    private func unregisterHotkeys() {
        for (action, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
            SystemShortcutTakeover.release(action.shortcutKey)
        }
        hotKeyRefs.removeAll()
        registeredShortcuts.removeAll()
        failedShortcutActions.removeAll()
    }

    private func registerDirectionalHotkey() {
        let key = DefaultsKey.windowDirectionalShortcut
        guard let saved = UserDefaults.standard.string(forKey: key),
              let desired = WindowDirectionalTrigger(storageValue: saved) else {
            unregisterDirectionalHotkey()
            directionalShortcutRegistrationFailed = true
            return
        }
        if desired == registeredDirectionalTrigger {
            switch desired {
            case .key: if directionalHotKeyRef != nil { return }
            case .modifiers: if directionalModifierTap != nil { return }
            }
        }
        unregisterDirectionalHotkey()
        registeredDirectionalTrigger = desired
        switch desired {
        case .key(let shortcut):
            ensureHotKeyEventHandler()
            directionalHotKeyRef = register(shortcut, signature: 0x5655_5744, number: 56)
            directionalShortcutRegistrationFailed = directionalHotKeyRef == nil
            if directionalHotKeyRef != nil { SystemShortcutTakeover.claim(key, shortcut: shortcut) }
        case .modifiers(let expected):
            directionalModifierButtons = .current()
            let held = GlobalShortcutModifiers(cgFlags: CGEventSource.flagsState(.combinedSessionState))
            directionalModifierHold = WindowDirectionalModifierHold(expected: expected, initiallyHeld: held)
            directionalShortcutRegistrationFailed = !startDirectionalModifierTap()
        }
    }

    private func unregisterDirectionalHotkey() {
        if let directionalHotKeyRef {
            UnregisterEventHotKey(directionalHotKeyRef)
            SystemShortcutTakeover.release(DefaultsKey.windowDirectionalShortcut)
        }
        directionalHotKeyRef = nil
        registeredDirectionalTrigger = nil
        directionalShortcutRegistrationFailed = false
        stopDirectionalModifierTap()
        cancelDirectionalGesture()
        directionalModifierHold = nil
    }

    private func beginDirectionalGesture(
        pointerSnapshot: WindowDirectionalModifierPointerSnapshot? = nil,
        modifierOwnership: WindowDirectionalModifierOwnership? = nil
    ) {
        guard directionalSession == nil, registeredDirectionalTrigger != nil,
              !ShortcutCapture.isCapturing, SessionActivity.shared.isActive, AXIsProcessTrusted()
        else { return }
        func resolve() -> (WindowLayoutTarget, NSScreen)? {
            guard let target = focusedTarget(for: .leftHalf), let display = bestScreen(for: target.frame)
            else { return nil }
            return (target, display)
        }
        let pair: (WindowLayoutTarget, NSScreen)
        if directionalModifierHold == nil {
            guard let resolved = resolve() else { return }
            guard startDirectionalTap() else {
                directionalShortcutRegistrationFailed = true
                return
            }
            pair = resolved
        } else {
            guard let owner = modifierOwnership, directionalModifierHold?.ownership == owner else { return }
            let outcome = WindowDirectionalModifierStartupGuard.resolve(
                armedAt: pointerSnapshot, currentSnapshot: WindowDirectionalModifierPointerSnapshot.current,
                mouseButtonPressed: { self.isAnyMouseButtonPressed() },
                startObserving: { self.directionalModifierTap != nil },
                isCurrent: { self.directionalModifierHold?.ownership == owner }, lookupTarget: resolve)
            // A nested AX loop may have retired this registration.
            guard directionalModifierHold?.ownership == owner else { return }
            switch outcome {
            case .ready(let value): pair = value
            case .targetUnavailable:
                cancelDirectionalGesture(modifierCancellation: .preserveHold)
                return
            case .cancelled, .observationFailed:
                if case .observationFailed = outcome { directionalShortcutRegistrationFailed = true }
                cancelDirectionalGesture()
                return
            }
        }
        let (target, screen) = pair
        directionalShortcutRegistrationFailed = false
        if let modifierOwnership,
           directionalModifierHold?.ownership != modifierOwnership { return }
        directionalSession = WindowDirectionalSession(
            target: target,
            visibleFrame: screen.windowLayoutVisibleFrame,
            pointerOrigin: NSEvent.mouseLocation,
            action: nil,
            manualOverride: nil,
            modifierOwnership: modifierOwnership)
        showDirectionalIndicator(at: NSEvent.mouseLocation, action: nil)
        directionalTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) {
            [weak self] _ in self?.updateDirectionalGesture()
        }
    }

    // MARK: - Shared pointer tap

    private func syncPointerTap(for demand: WindowLayoutPointerDemand) {
        guard !demand.isEmpty else {
            stopPointerTap()
            return
        }
        guard registeredPointerDemand != demand else {
            pointerTapDemand = demand
            return
        }
        let created = MainHandledTap.create(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: demand.eventMask,
            callback: { proxy, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<WindowLayoutService>.fromOpaque(userInfo).takeUnretainedValue()
                return service.handlePointerTapEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        guard let tap = created,
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            // A tap nothing can serve is switched off and handed back.
            if let created {
                CGEvent.tapEnable(tap: created, enable: false)
                MainHandledTap.retire(created, source: nil)
            }
            // Keep an existing gesture alive when its replacement cannot be installed.
            // A disabled feature stops receiving events even if its old mask is broader.
            pointerTapDemand = registeredPointerDemand.intersection(demand)
            if pointerTapDemand.isEmpty { stopPointerTap() }
            return
        }

        stopPointerTap()
        registeredPointerDemand = demand
        pointerTapDemand = demand
        pointerTap = tap
        pointerTapSource = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stopPointerTap() {
        if let pointerTap {
            CGEvent.tapEnable(tap: pointerTap, enable: false)
        }
        MainHandledTap.retire(pointerTap, source: pointerTapSource)
        pointerTapSource = nil
        pointerTap = nil
        registeredPointerDemand = []
        pointerTapDemand = []
    }

    private func handlePointerTapEvent(proxy: CGEventTapProxy?,
                                       type: CGEventType,
                                       event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let pointerTap {
                CGEvent.tapEnable(tap: pointerTap, enable: true)
            } else {
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
        }

        // Edge snapping observes the press and release even when the gesture takes
        // custody. They cancel the previous drag and delimit macOS Option tiling.
        if pointerTapDemand.contains(.edgeSnap), WindowLayoutPointerDemand.edgeSnap.observes(type) {
            observeEdgeSnapEvent(type: type, event: event)
        }
        if pointerTapDemand.contains(.gesture), WindowLayoutPointerDemand.gesture.observes(type) {
            return handleGestureEvent(proxy: proxy, type: type, event: event)
        }
        return Unmanaged.passUnretained(event)
    }

    /// The idle observer can never delay input. It passively watches chords
    /// and their cancelling input, cannot alter them, and defers all UI and
    /// Accessibility work until after its callback has returned.
    @discardableResult
    private func startDirectionalModifierTap() -> Bool {
        guard directionalModifierTap == nil else { return true }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: WindowDirectionalModifierTapSupport.options,
            eventsOfInterest: WindowDirectionalModifierTapSupport.eventMask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<WindowLayoutService>.fromOpaque(userInfo).takeUnretainedValue()
                return service.observeDirectionalModifierEvent(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        directionalModifierTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        directionalModifierTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopDirectionalModifierTap() {
        if let directionalModifierTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), directionalModifierTapSource, .commonModes)
        }
        directionalModifierTapSource = nil
        if let directionalModifierTap {
            CGEvent.tapEnable(tap: directionalModifierTap, enable: false)
            CFMachPortInvalidate(directionalModifierTap)
        }
        directionalModifierTap = nil
    }

    private func observeDirectionalModifierEvent(type: CGEventType,
                                                  event: CGEvent) -> Unmanaged<CGEvent>? {
        let forwarded = Unmanaged.passUnretained(event)
        guard var hold = directionalModifierHold else { return forwarded }
        let prior = hold.ownership
        let disabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
        if disabled {
            let interrupted = directionalSession?.modifierOwnership
            hold.cancel()
            let flags = CGEventSource.flagsState(.combinedSessionState)
            _ = hold.update(GlobalShortcutModifiers(cgFlags: flags))
            directionalModifierHold = hold
            WindowDirectionalModifierTapSupport.afterCallback { [weak self] in
                guard let self, self.directionalModifierHold?.ownership.registrationID == prior.registrationID
                else { return }
                if let interrupted, self.directionalSession?.modifierOwnership == interrupted {
                    self.cancelDirectionalGesture(modifierCancellation: .preserveHold)
                }
                guard SessionActivity.shared.isActive, AXIsProcessTrusted(), !ShortcutCapture.isCapturing,
                      let tap = self.directionalModifierTap else {
                    self.unregisterDirectionalHotkey()
                    return
                }
                self.directionalModifierButtons = .current()
                let current = CGEventSource.flagsState(.combinedSessionState)
                _ = self.directionalModifierHold?.update(GlobalShortcutModifiers(cgFlags: current))
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return forwarded
        }

        directionalModifierButtons.observe(type, buttonNumber: event.getIntegerValueField(.mouseEventButtonNumber))
        if WindowDirectionalModifierInputPolicy.cancelsAndPassesThrough(type) {
            if hold.cancelForInput() {
                directionalModifierHold = hold
                WindowDirectionalModifierTapSupport.afterCallback { [weak self] in
                    if self?.directionalSession?.modifierOwnership == prior {
                        self?.cancelDirectionalGesture(modifierCancellation: .preserveHold)
                    }
                }
            }
            return forwarded
        }
        guard type == .flagsChanged else { return forwarded }
        var transition = hold.update(GlobalShortcutModifiers(cgFlags: event.flags))
        if transition == .begin && directionalModifierButtons.isPressed {
            hold.cancel()
            transition = .cancel
        }
        let next = hold.ownership
        let snapshot: WindowDirectionalModifierPointerSnapshot? = transition == .begin ? .current() : nil
        let point = event.location
        directionalModifierHold = hold
        guard transition != .none else { return forwarded }

        // A queued release can retire its own session, even if a newer
        // press owns the registration by the time this callback runs.
        WindowDirectionalModifierTapSupport.afterCallback { [weak self, transition] in
            guard let self, self.directionalModifierHold?.ownership.registrationID == next.registrationID
            else { return }
            guard !ShortcutCapture.isCapturing, SessionActivity.shared.isActive, AXIsProcessTrusted() else {
                self.unregisterDirectionalHotkey()
                return
            }
            let stillHeld = self.directionalModifierHold?.ownership == next
            if transition == .begin {
                if stillHeld { self.beginDirectionalGesture(pointerSnapshot: snapshot, modifierOwnership: next) }
                return
            }
            guard self.directionalSession?.modifierOwnership == prior else { return }
            if transition == .finish && stillHeld {
                let release = WindowDirectionalGestureSupport.appKitPoint(fromQuartz: point,
                                                                         menuBarScreenTopY: self.menuBarScreenTopY)
                self.updateDirectionalGesture(at: release)
                self.finishDirectionalGesture()
            } else {
                self.cancelDirectionalGesture(modifierCancellation: .preserveHold)
            }
        }
        return forwarded
    }

    @discardableResult
    private func startDirectionalTap() -> Bool {
        guard directionalTap == nil else { return true }
        let mask = CGEventMask(1 << CGEventType.scrollWheel.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.rightMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = MainHandledTap.create(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<WindowLayoutService>.fromOpaque(userInfo).takeUnretainedValue()
                return service.observeDirectionalEvent(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        directionalTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        directionalTapSource = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func observeDirectionalEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let cancellation: WindowDirectionalModifierCancellation = directionalModifierHold == nil
                ? .cancelHold : .preserveHold
            cancelDirectionalGesture(modifierCancellation: cancellation)
            if !SessionActivity.shared.isActive || !AXIsProcessTrusted() || ShortcutCapture.isCapturing {
                unregisterDirectionalHotkey()
            }
            return Unmanaged.passUnretained(event)
        }
        guard !ShortcutCapture.isCapturing, SessionActivity.shared.isActive, AXIsProcessTrusted() else {
            unregisterDirectionalHotkey()
            return Unmanaged.passUnretained(event)
        }

        if directionalModifierHold != nil,
           WindowDirectionalModifierInputPolicy.cancelsAndPassesThrough(type) {
            // Modifier-only triggers prefix native clicks, scrolls and keys.
            // Let the input reach its app and abandon this layout.
            cancelDirectionalGesture()
            return Unmanaged.passUnretained(event)
        }
        guard var session = directionalSession else { return Unmanaged.passUnretained(event) }

        let choice: WindowDirectionalAction
        switch type {
        case .scrollWheel:
            let wheel = ScrollInverter.directionApplied(to: event)
            let deltaY = wheel.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            let fixedDeltaY = wheel.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            let distance = deltaY == 0 ? Double(fixedDeltaY) : deltaY
            guard abs(distance) > 0.5 else { return nil }
            choice = distance > 0 ? .maximize : .minimize
        case .leftMouseDown: choice = .maximize
        case .rightMouseDown: choice = .minimize
        case .keyDown:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            switch key {
            case 49, 36, 126: choice = .maximize
            case 46, 125: choice = .minimize
            case 53:
                cancelDirectionalGesture()
                return nil
            default: return Unmanaged.passUnretained(event)
            }
            guard WindowDirectionalGestureSupport.shouldApplyKeyboardManualOverride(isAutorepeat: repeated)
            else { return nil }
        default: return Unmanaged.passUnretained(event)
        }

        session.manualOverride = choice
        directionalSession = session
        updateDirectionalIndicator(action: choice)
        if choice == .maximize {
            let preview = placement(for: .maximize, current: session.target.frame, visibleFrame: session.visibleFrame)
            showEdgeSnapPreview(frame: preview.rect)
        } else {
            hideEdgeSnapPreview(immediately: true)
        }
        return nil
    }
    private func isAnyMouseButtonPressed() -> Bool {
        (0..<32).contains { index in
            guard let button = CGMouseButton(rawValue: UInt32(index)) else { return false }
            return CGEventSource.buttonState(.combinedSessionState, button: button)
        }
    }

    private func updateDirectionalGesture(at pointer: CGPoint? = nil) {
        guard var state = directionalSession else { return }
        let point = pointer ?? NSEvent.mouseLocation
        let start = state.pointerOrigin
        let radius = hypot(point.x - start.x, point.y - start.y)
        if radius >= WindowDirectionalGestureSupport.activationDistance { state.manualOverride = nil }
        let next = state.manualOverride ?? WindowDirectionalGestureSupport.action(from: start, to: point)
        guard next != state.action else { return }
        state.action = next
        directionalSession = state
        updateDirectionalIndicator(action: next)
        switch next?.layoutAction {
        case let layout?:
            let tile = placement(for: layout, current: state.target.frame, visibleFrame: state.visibleFrame)
            showEdgeSnapPreview(frame: tile.rect)
        case nil: hideEdgeSnapPreview(immediately: next != nil)
        }
    }

    private func finishDirectionalGesture() {
        stopDirectionalTap()
        guard let session = directionalSession else { return }
        directionalTimer?.invalidate()
        directionalTimer = nil
        directionalSession = nil
        hideEdgeSnapPreview(immediately: true)
        hideDirectionalIndicator()

        guard let action = session.action else { return }
        if let layoutAction = action.layoutAction {
            _ = applyPlacement(layoutAction, to: session.target, visibleFrame: session.visibleFrame,
                               cyclesRepeatedAction: false)
        } else if action == .minimize {
            _ = minimize(target: session.target)
        }
    }

    private func cancelDirectionalGesture(
        modifierCancellation: WindowDirectionalModifierCancellation = .cancelHold
    ) {
        if let hold = directionalModifierHold {
            directionalModifierHold = modifierCancellation.applied(to: hold)
        }
        stopDirectionalTap()
        directionalTimer?.invalidate()
        directionalTimer = nil
        directionalSession = nil
        hideEdgeSnapPreview(immediately: true)
        hideDirectionalIndicator()
    }

    private func stopDirectionalTap() {
        if let directionalTap {
            CGEvent.tapEnable(tap: directionalTap, enable: false)
        }
        MainHandledTap.retire(directionalTap, source: directionalTapSource)
        directionalTapSource = nil
        directionalTap = nil
    }

    @discardableResult
    private func minimize(target: WindowLayoutTarget) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let status = AXUIElementSetAttributeValue(target.window,
                                                  kAXMinimizedAttribute as CFString,
                                                  kCFBooleanTrue)
        return status == .success
    }

    private func showDirectionalIndicator(at pointer: CGPoint, action: WindowDirectionalAction?) {
        let size = CGSize(width: 180, height: 180)
        let screenFrame = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? .zero
        var origin = CGPoint(x: pointer.x - size.width / 2, y: pointer.y - size.height / 2)
        origin.x = min(max(origin.x, screenFrame.minX + 8), screenFrame.maxX - size.width - 8)
        origin.y = min(max(origin.y, screenFrame.minY + 8), screenFrame.maxY - size.height - 8)
        let panel: NSPanel
        if let directionalIndicatorPanel {
            panel = directionalIndicatorPanel
        } else {
            panel = OverlayPanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                        .transient, .ignoresCycle]
            panel.animationBehavior = .none
            panel.contentView = WindowDirectionalIndicatorView(frame: CGRect(origin: .zero, size: size))
            directionalIndicatorPanel = panel
        }
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        updateDirectionalIndicator(action: action)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    private func updateDirectionalIndicator(action: WindowDirectionalAction?) {
        guard let view = directionalIndicatorPanel?.contentView as? WindowDirectionalIndicatorView else { return }
        view.action = action
    }

    private func hideDirectionalIndicator() {
        directionalIndicatorPanel?.orderOut(nil)
    }

    // MARK: - Drag to screen edge

    private func stopEdgeSnapTracking() {
        pointerTapDemand.remove(.edgeSnap)
        edgeSnapSequenceGeneration += 1
        // A resolve still in flight answers against the old generation and is
        // dropped, so the flag it holds has to be released here or the next
        // drag would never start one.
        edgeSnapResolving = false
        edgeSnapPressOrigin = nil
        edgeSnapPressCandidate = nil
        edgeSnapLastPointer = nil
        resetEdgeSnapTrail()
        edgeSnapSequenceSuppressed = false
        edgeSnapSystemDrag = .idle
        edgeSnapResolveAttempts = 0
        edgeSnapDrag = nil
        edgeSnapFollowsMoveGesture = false
        hideEdgeSnapPreview(immediately: true)
        edgeSnapPreviewPanel = nil
    }

    private func observeEdgeSnapEvent(type: CGEventType, event: CGEvent) {
        func cancelLater() {
            DispatchQueue.main.async { [weak self] in self?.cancelEdgeSnapTracking() }
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            cancelLater()
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticEventMarker,
              event.getIntegerValueField(.eventSourceUnixProcessID) != Self.ownProcessID else { return }
        if type == .leftMouseDown {
            edgeSnapSequenceSuppressed = WindowEdgeSnapSupport.isSystemTilingEnabled
            let watch = !edgeSnapSequenceSuppressed && WindowEdgeSnapSupport.systemTilingEnabledForDrag(optionHeld: true)
            edgeSnapSystemDrag = watch ? .watchingOption : .idle
        }
        if edgeSnapSystemDrag == .watchingOption && event.flags.contains(.maskAlternate) {
            edgeSnapOptionClaims &+= 1
            edgeSnapSystemDrag = .claimed
            cancelLater()
        }
        let skip = edgeSnapSystemDrag == .claimed || edgeSnapSequenceSuppressed
        if type == .leftMouseUp {
            edgeSnapSystemDrag = .idle
            edgeSnapSequenceSuppressed = false
        }
        guard !skip else { return }
        let sample: WindowEdgeSnapPointerInput
        switch type {
        case .leftMouseUp: sample = .up(location: event.location, time: Self.seconds(of: event))
        case .leftMouseDown: sample = .down(location: event.location, flags: event.flags)
        case .leftMouseDragged:
            // Keep the physical sample even when the forwarded drag needs
            // to avoid the system's top-edge gesture.
            let point = event.location
            sample = .dragged(location: point, time: Self.seconds(of: event))
            if let drag = edgeSnapDrag, drag.isMoving && drag.protectsSystemTopEdge {
                event.location = WindowEdgeSnapSupport.locationAvoidingSystemTopDrag(point,
                    screenFrames: drag.quartzScreenFrames, enabledZones: drag.enabledZones)
            }
        default: return
        }
        DispatchQueue.main.async { [weak self] in self?.handleEdgeSnapInput(sample) }
    }

    /// Seconds of uptime, on the clock event timestamps use, so speed is read
    /// from when the pointer moved rather than when the main thread got to it.
    private static func seconds(of event: CGEvent) -> TimeInterval {
        // Some software posts events with no timestamp. Read as zero, every
        // event of a drag would land on one instant: the trail would never
        // age and every reading would be fast, so the clock stands in.
        guard event.timestamp != 0 else { return uptimeSeconds }
        return TimeInterval(EventTimestamp.nanoseconds(of: event)) / 1_000_000_000
    }

    private static var uptimeSeconds: TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }

    private func handleEdgeSnapInput(_ input: WindowEdgeSnapPointerInput) {
        func start(_ point: CGPoint, _ candidate: WindowServerWindowCandidate) {
            edgeSnapPressOrigin = point
            edgeSnapPressCandidate = candidate
            edgeSnapResolveAttempts = 0
            edgeSnapLastResolveAt = 0
        }

        switch input {
        case .moveGestureDropped:
            if edgeSnapFollowsMoveGesture { cancelEdgeSnapTracking() }
        case .moveGestureBegan(let point, let frame, let id, let pid):
            cancelEdgeSnapTracking()
            guard edgeSnapCanTrack, let app = NSRunningApplication(processIdentifier: pid),
                  !WindowLayoutIgnoredApps.shared.contains(bundleID: app.bundleIdentifier,
                                                          executablePath: app.executableURL?.path) else { return }
            start(point, WindowServerWindowCandidate(pid: pid, windowID: id, frame: frame))
            edgeSnapFollowsMoveGesture = true
        case .down(let point, let flags):
            cancelEdgeSnapTracking()
            edgeSnapSequenceSuppressed = false
            func accepts(_ pid: pid_t) -> Bool {
                guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
                return !app.isTerminated && app.activationPolicy == .regular
            }
            guard edgeSnapCanTrack, !edgeSnapConflictsWithWindowGesture(flags: flags),
                  let candidate = WindowServerWindowHitTest.candidate(at: point, pidIsEligible: accepts),
                  !WindowEdgeSnapSupport.startsAtResizeHandle(point, frame: candidate.frame) else {
                edgeSnapSequenceSuppressed = true
                return
            }
            start(point, candidate)
        case .dragged(let point, let time):
            guard let origin = edgeSnapPressOrigin, let candidate = edgeSnapPressCandidate,
                  edgeSnapFollowsMoveGesture || (pendingGesture == nil && activeGesture == nil) else {
                cancelEdgeSnapTracking()
                return
            }
            edgeSnapLastPointer = point
            edgeSnapTrail.append(point, at: time)
            if edgeSnapDrag == nil && !edgeSnapResolving && edgeSnapResolveAttempts < edgeSnapResolveAttemptLimit
                && WindowGestureSupport.exceedsDragSlop(from: origin, to: point) {
                let now = ProcessInfo.processInfo.systemUptime
                if now - edgeSnapLastResolveAt >= 0.08 {
                    edgeSnapLastResolveAt = now
                    edgeSnapResolveAttempts += 1
                    beginEdgeSnapResolve(pointerStart: origin, pressCandidate: candidate)
                }
            }
            updateEdgeSnapDrag(at: point, forceSample: false, now: time)
            scheduleEdgeSnapStillCheck()
        case .up(let point, let time):
            let origin = edgeSnapPressOrigin
            let candidate = edgeSnapPressCandidate
            let assisted = edgeSnapFollowsMoveGesture
            let speed = edgeSnapTrail.velocity(at: time)
            let travelled = origin.map { WindowGestureSupport.exceedsDragSlop(from: $0, to: point) } == true
            let overZone = travelled && edgeSnapTarget(atQuartzPoint: point, velocity: speed) != nil
            let restore = travelled && !assisted
                && UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapRestoreOnDrag)
                && candidate.map { item in
                    restoreFrames.keys.contains { $0.processID == item.pid && $0.windowID == item.windowID }
                } == true

            // A native drag needs independent evidence of movement. Delay
            // only a missing observation, never a failed synchronous lookup.
            var retryCandidate = !assisted && (overZone || restore)
            if edgeSnapDrag == nil, overZone || restore, let origin, let candidate {
                let ready = assisted
                    ? (edgeSnapResolveAttempts < edgeSnapResolveAttemptLimit || edgeSnapResolving)
                    : edgeSnapWindowFollowed(candidate, from: origin, to: point)
                if ready {
                    retryCandidate = false
                    edgeSnapDrag = makeEdgeSnapDrag(pointerStart: origin, pressCandidate: candidate)
                }
            }
            updateEdgeSnapDrag(at: point, forceSample: true, now: time)
            let result = edgeSnapDrag
            edgeSnapPressOrigin = nil
            edgeSnapPressCandidate = nil
            edgeSnapLastPointer = nil
            resetEdgeSnapTrail()
            edgeSnapResolveAttempts = 0
            edgeSnapDrag = nil
            edgeSnapFollowsMoveGesture = false
            hideEdgeSnapPreview(immediately: false)

            if let result, result.isMoving {
                finishEdgeSnapRelease(result, target: result.target, pointer: point)
                return
            }
            guard travelled, let origin, result != nil || (retryCandidate && candidate != nil) else { return }
            let token = edgeSnapSequenceGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                guard let self, self.edgeSnapSequenceGeneration == token else { return }
                let drag: WindowEdgeSnapDrag
                if let result {
                    drag = result
                } else {
                    guard let candidate, self.edgeSnapWindowFollowed(candidate, from: origin, to: point),
                          let resolved = self.makeEdgeSnapDrag(pointerStart: origin, pressCandidate: candidate)
                    else { return }
                    drag = resolved
                }
                self.applyDelayedEdgeSnapIfMoved(drag, releaseLocation: point, velocity: speed)
            }
        }
    }

    /// The check 40 ms after a release that left the drag undecided, which
    /// covers nearly every drag inside an app. The frame comes from the window
    /// server like every sample before it, and only a window that moved goes on
    /// to a placement or an opt-in size restoration that asks its app.
    private func applyDelayedEdgeSnapIfMoved(_ drag: WindowEdgeSnapDrag,
                                             releaseLocation: CGPoint,
                                             velocity: CGVector) {
        guard let current = WindowServerSupport.frame(ofWindowID: drag.key.windowID),
              WindowEdgeSnapSupport.classify(
                initialFrame: drag.initialFrame,
                currentFrame: current,
                pointerStart: drag.pointerStart,
                pointerNow: releaseLocation
              ) == .moving
        else { return }
        var completed = drag
        restoreSnappedWindowIfNeeded(&completed, pointer: releaseLocation)
        finishEdgeSnapRelease(completed,
                              target: edgeSnapTarget(atQuartzPoint: releaseLocation, velocity: velocity),
                              pointer: releaseLocation)
    }

    /// A released drag may still be waiting for the app to commit its resize.
    /// Observe once more, without repeating the resize or touching a newer drag.
    private func finishEdgeSnapRelease(_ drag: WindowEdgeSnapDrag,
                                       target: WindowEdgeSnapTarget?,
                                       pointer: CGPoint) {
        guard target != nil || drag.restorePending else { return }
        let commit = { [weak self, token = edgeSnapSequenceGeneration] in
            guard let self, token == self.edgeSnapSequenceGeneration else { return }
            var final = drag
            if final.restorePending {
                guard self.edgeSnapCanTrack, self.edgeSnapWindowIsEligible(final) else { return }
            }
            self.finishSnappedWindowRestore(&final, pointer: pointer)
            // A refused restore keeps the saved size. The measured frame
            // remains the reference for this drop and the next retry.
            if final.restorePending, let observed = self.frame(of: final.window) {
                final.initialFrame = CGRect(origin: observed.origin, size: observed.size)
                if self.restoreFrames[final.key] != nil {
                    let settled = WindowLayoutSettledFrame(requested: observed, actual: observed)
                    self.settledFrames[final.key] = settled
                }
            }
            guard let target else { return }
            self.applyEdgeSnap(final, target: target)
        }
        if drag.restorePending { DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: commit) }
        else { DispatchQueue.main.async(execute: commit) }
    }

    /// Whether the pressed window followed the pointer, as the window server
    /// sees it right now. It decides whether the release may ask the window's
    /// app at all.
    private func edgeSnapWindowFollowed(_ candidate: WindowServerWindowCandidate,
                                        from pointerStart: CGPoint,
                                        to pointer: CGPoint) -> Bool {
        guard let current = WindowServerSupport.frame(ofWindowID: candidate.windowID) else { return false }
        return WindowEdgeSnapSupport.classify(initialFrame: candidate.frame,
                                              currentFrame: current,
                                              pointerStart: pointerStart,
                                              pointerNow: pointer) == .moving
    }

    private func edgeSnapConflictsWithWindowGesture(flags: CGEventFlags) -> Bool {
        pointerTapDemand.contains(.gesture) && gestureChord(type: .leftMouseDown, flags: flags) != nil
    }

    /// Resolves the dragged window without the drag ever waiting for it.
    ///
    /// Finding the Accessibility element means asking the application for its
    /// window list and then asking each window for its identifier, and both are
    /// cross-process calls answered by that application's main thread. Measured
    /// on a real drag, that search was most of what the main thread still spent
    /// blocked, which showed up as a stall at every press.
    ///
    /// Tracking uses the window server rectangle and pure target geometry.
    /// The AX element is needed for opt-in size restoration once movement is
    /// confirmed, or for placement on release, so it is resolved in the
    /// background and adopted when it arrives. A drag ending before the answer
    /// still snaps, because the release path looks the window up itself. That lookup
    /// runs on the run loop the taps share, so it is kept for a window the
    /// window server saw follow the pointer.
    private func beginEdgeSnapResolve(pointerStart: CGPoint,
                                      pressCandidate: WindowServerWindowCandidate) {
        edgeSnapResolving = true
        let generation = edgeSnapSequenceGeneration
        // Capture screen and preference data on main before the AX query.
        let screens = edgeSnapQuartzScreenFrames()
        let zones = enabledEdgeSnapZones
        let protect = WindowEdgeSnapSupport.isSystemTopWindowOverviewDragEnabled
        let visible = onScreenWindowIDs()
        edgeSnapResolveQueue.async { [weak self] in
            let match = self?.resolveEdgeSnapWindow(pressCandidate: pressCandidate, onScreenWindowIDs: visible)
            DispatchQueue.main.async {
                guard let self, generation == self.edgeSnapSequenceGeneration else { return }
                self.edgeSnapResolving = false
                guard let match, self.edgeSnapDrag == nil, self.edgeSnapPressCandidate != nil else { return }
                self.edgeSnapDrag = .begin(match, frame: pressCandidate.frame, origin: pointerStart,
                    protectsTop: protect, screens: screens, zones: zones, assisted: self.edgeSnapFollowsMoveGesture)
                // Refresh a stationary pointer without waiting for a new event.
                guard let point = self.edgeSnapLastPointer else { return }
                self.updateEdgeSnapDrag(at: point, forceSample: true, now: Self.uptimeSeconds)
            }
        }
    }

    /// The Accessibility half, off the main thread. Touches no service state.
    private func resolveEdgeSnapWindow(pressCandidate: WindowServerWindowCandidate,
                                       onScreenWindowIDs: Set<CGWindowID>?)
        -> (window: AXUIElement, key: WindowLayoutWindowKey)? {
        let pid = pressCandidate.pid
        guard let owner = NSRunningApplication(processIdentifier: pid),
              !owner.isTerminated, owner.activationPolicy == .regular else { return nil }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.25)
        for element in windowsAttribute(root) ?? [] {
            guard AXWindowResolver.windowID(for: element) == pressCandidate.windowID else { continue }
            AXUIElementSetMessagingTimeout(element, 0.25)
            guard let visible = onScreenWindowIDs else { return nil }
            return target(from: element, app: owner, onScreenWindowIDs: visible, capability: .frame)
                .map { ($0.window, $0.key) }
        }
        return nil
    }

    /// The same lookup as the background path, run inline. Only the release
    /// path uses it, for a window the window server saw follow the pointer,
    /// since the taps wait on this run loop while it asks the window's app.
    private func makeEdgeSnapDrag(pointerStart: CGPoint,
                                  pressCandidate: WindowServerWindowCandidate) -> WindowEdgeSnapDrag? {
        guard let match = resolveEdgeSnapWindow(pressCandidate: pressCandidate, onScreenWindowIDs: onScreenWindowIDs())
        else { return nil }
        return .begin(match, frame: pressCandidate.frame, origin: pointerStart,
                      protectsTop: WindowEdgeSnapSupport.isSystemTopWindowOverviewDragEnabled,
                      screens: edgeSnapQuartzScreenFrames(), zones: enabledEdgeSnapZones,
                      assisted: edgeSnapFollowsMoveGesture)
    }

    /// `now` is the moment the reading is for: the event's own time, or the
    /// clock when no event brought it.
    private func updateEdgeSnapDrag(at location: CGPoint, forceSample: Bool, now: TimeInterval) {
        guard var drag = edgeSnapDrag else { return }
        if drag.isMoving {
            if forceSample { finishSnappedWindowRestore(&drag, pointer: location) }
        } else {
            let stamp = ProcessInfo.processInfo.systemUptime
            guard forceSample || stamp - drag.lastSampleAt >= edgeSnapSampleInterval else { return }
            drag.lastSampleAt = stamp
            // Only WindowServer is consulted while the drag is undecided.
            let motion = WindowServerSupport.frame(ofWindowID: drag.key.windowID).map {
                WindowEdgeSnapSupport.classify(initialFrame: drag.initialFrame, currentFrame: $0,
                                               pointerStart: drag.pointerStart, pointerNow: location)
            }
            switch motion {
            case .moving?:
                drag.isMoving = true
                drag.mismatchCount = 0
                restoreSnappedWindowIfNeeded(&drag, pointer: location)
            case .waiting?, .unrelated?:
                if motion == .unrelated { drag.mismatchCount += 1 }
                if motion == .unrelated && drag.mismatchCount >= 3 { cancelEdgeSnapTracking() }
                else { edgeSnapDrag = drag }
                return
            case .resizing?, nil:
                cancelEdgeSnapTracking()
                return
            }
        }
        let old = drag.target
        drag.target = edgeSnapTarget(atQuartzPoint: location, velocity: edgeSnapTrail.velocity(at: now))
        if old != drag.target {
            switch drag.target {
            case let next?: showEdgeSnapPreview(frame: next.frame)
            case nil: hideEdgeSnapPreview(immediately: false)
            }
        }
        edgeSnapDrag = drag
    }

    /// The moment a drag is confirmed to carry the window: when it was sitting
    /// in a snapped place, it takes the size it had before back, with the
    /// pointer kept at the same relative spot on its title bar. Only a drag
    /// by the title bar is handled; a modifier move places the window itself.
    private func restoreSnappedWindowIfNeeded(_ drag: inout WindowEdgeSnapDrag, pointer: CGPoint) {
        guard !edgeSnapFollowsMoveGesture,
              UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapRestoreOnDrag),
              let size = restoreFrames[drag.key]?.size, !drag.restorePending,
              WindowEdgeSnapSupport.needsSizeRestore(from: drag.pressFrame.size, to: size) else { return }
        let pressed = WindowLayoutTarget(window: drag.window, key: drag.key, frame: drag.pressFrame)
        guard isSnapped(pressed), canRestoreSnappedWindow(drag), canSetFrame(on: drag.window) else { return }
        let id = drag.key.windowID
        cancelSettle(for: id)
        let hold = assistiveModeSuspensions.removeValue(forKey: id)
            ?? EnhancedUserInterfaceSuspension.suspend(forAppOf: drag.window)
        defer { hold?.resume() }
        // Keep the press frame until a read confirms the size changed.
        drag.restorePending = true
        _ = setSize(size, on: drag.window)
        finishSnappedWindowRestore(&drag, pointer: pointer)
    }

    private func canRestoreSnappedWindow(_ drag: WindowEdgeSnapDrag) -> Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapRestoreOnDrag)
            && edgeSnapCanTrack
            && restoreFrames[drag.key] != nil
            && lastActions[drag.key] != .fullScreen
            && edgeSnapWindowIsEligible(drag)
    }

    private func edgeSnapWindowIsEligible(_ drag: WindowEdgeSnapDrag) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: drag.key.processID),
              !app.isTerminated,
              drag.key.application.isEqual(app),
              !WindowLayoutIgnoredApps.shared.contains(bundleID: app.bundleIdentifier,
                                                       executablePath: app.executableURL?.path)
        else { return false }
        if let saved = drag.key.processLaunchTime,
           let observed = WindowLayoutProcessStartTime(of: drag.key.processID),
           saved != observed { return false }
        return AXWindowResolver.windowID(for: drag.window) == drag.key.windowID
    }

    private func finishSnappedWindowRestore(_ drag: inout WindowEdgeSnapDrag, pointer: CGPoint) {
        guard drag.restorePending && canRestoreSnappedWindow(drag),
              let size = frame(of: drag.window)?.size,
              WindowEdgeSnapSupport.needsSizeRestore(from: drag.initialFrame.size, to: size) else { return }
        let screen = drag.quartzScreenFrames.first { $0.contains(pointer) }
        let requested = WindowEdgeSnapSupport.restoredFrame(snapped: drag.initialFrame, restoreSize: size,
            pointerStart: drag.pointerStart, pointerNow: pointer, screenFrame: screen)
        _ = setPosition(requested.origin, on: drag.window)
        // Even when position is refused, a confirmed resize is now the
        // baseline that an immediate re-snap must preserve.
        guard let measured = frame(of: drag.window) else { return }
        lastActions[drag.key] = nil
        settledFrames[drag.key] = nil
        restoreFrames[drag.key] = nil
        drag.initialFrame = CGRect(origin: measured.origin, size: measured.size)
        drag.restorePending = false
    }

    /// `velocity` is in Quartz points per second, like the point.
    private func edgeSnapTarget(atQuartzPoint point: CGPoint, velocity: CGVector) -> WindowEdgeSnapTarget? {
        let appKitPoint = CGPoint(x: point.x, y: menuBarScreenTopY - point.y)
        let screens = NSScreen.screens.map {
            WindowEdgeSnapScreen(frame: $0.frame, visibleFrame: $0.windowLayoutVisibleFrame)
        }
        return WindowEdgeSnapSupport.target(at: appKitPoint,
                                            screens: screens,
                                            velocity: CGVector(dx: velocity.dx, dy: -velocity.dy),
                                            enabledZones: enabledEdgeSnapZones,
                                            layout: edgeSnapLayout)
    }

    /// A pointer that stops at a seam after moving fast sends no further
    /// event, so the last reading would stay fast. One look after it has been
    /// still for long enough reads it as stopped. A mouse can report a
    /// thousand times a second through any drag, text selection included, so
    /// one look waits at a time and moves itself on while events keep coming.
    private func scheduleEdgeSnapStillCheck() {
        guard !edgeSnapStillCheckPending else { return }
        edgeSnapStillCheckPending = true
        armEdgeSnapStillCheck(after: WindowEdgeSnapPointerTrail.stillAfter)
    }

    private func armEdgeSnapStillCheck(after delay: TimeInterval) {
        let check = edgeSnapStillCheckGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            // Every cancel resets the trail, which moves this generation on too.
            guard let self, check == self.edgeSnapStillCheckGeneration else { return }
            let now = Self.uptimeSeconds
            let stillAfter = WindowEdgeSnapPointerTrail.stillAfter
            if let last = self.edgeSnapTrail.lastTime, now - last < stillAfter {
                // The pointer moved since this look was set, so it waits out
                // the rest of the pause from the last event, and never longer
                // than a whole pause for an event stamped ahead of the clock.
                self.armEdgeSnapStillCheck(after: min(stillAfter - (now - last), stillAfter))
                return
            }
            self.edgeSnapStillCheckPending = false
            guard let pointer = self.edgeSnapLastPointer else { return }
            self.updateEdgeSnapDrag(at: pointer, forceSample: true, now: now)
        }
    }

    private func resetEdgeSnapTrail() {
        edgeSnapTrail.reset()
        edgeSnapStillCheckGeneration += 1
        edgeSnapStillCheckPending = false
    }

    private func edgeSnapQuartzScreenFrames() -> [CGRect] {
        let top = menuBarScreenTopY
        return NSScreen.screens.map {
            CGRect(x: $0.frame.minX,
                   y: top - $0.frame.maxY,
                   width: $0.frame.width,
                   height: $0.frame.height)
        }
    }

    private func applyEdgeSnap(_ drag: WindowEdgeSnapDrag,
                               target: WindowEdgeSnapTarget) {
        guard AppFeature.windowLayout.isAvailable,
              UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapEnabled),
              enabledEdgeSnapZones.contains(target.zone), !WindowEdgeSnapSupport.isSystemTilingEnabled,
              AXIsProcessTrusted() else { return }
        // The AX element can outlive its process. Verify both identifiers
        // before reserving history or sending any placement to the app.
        let key = drag.key
        var owner: pid_t = 0
        guard canSetFrame(on: drag.window), AXWindowResolver.windowID(for: drag.window) == key.windowID,
              let measured = frame(of: drag.window), AXUIElementGetPid(drag.window, &owner) == .success,
              owner == key.processID else { return }
        let window = WindowLayoutTarget(window: drag.window, key: key, frame: measured)
        pruneWindowState(keeping: key)
        _ = applyPlacement(target.action, to: window, visibleFrame: target.visibleFrame,
            historyFrame: drag.pressFrame, cyclesRepeatedAction: false)
    }

    private func cancelEdgeSnapTracking() {
        edgeSnapSequenceGeneration += 1
        // A resolve still in flight answers against the old generation and is
        // dropped, so the flag it holds has to be released here or the next
        // drag would never start one.
        edgeSnapResolving = false
        edgeSnapPressOrigin = nil
        edgeSnapPressCandidate = nil
        edgeSnapLastPointer = nil
        resetEdgeSnapTrail()
        edgeSnapSequenceSuppressed = true
        edgeSnapResolveAttempts = 0
        edgeSnapDrag = nil
        edgeSnapFollowsMoveGesture = false
        hideEdgeSnapPreview(immediately: false)
    }

    /// Whether a new native drag or modifier move may be tracked toward an edge.
    private var edgeSnapCanTrack: Bool {
        AppFeature.windowLayout.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.windowEdgeSnapEnabled)
            && !enabledEdgeSnapZones.isEmpty
            && !WindowEdgeSnapSupport.isSystemTilingEnabled
            && AXIsProcessTrusted()
    }

    private var enabledEdgeSnapZones: Set<WindowEdgeSnapZone> {
        WindowEdgeSnapZone.enabledZones(
            from: UserDefaults.standard.string(forKey: DefaultsKey.windowEdgeSnapDisabledZones)
        )
    }

    private var edgeSnapLayout: WindowEdgeSnapLayout {
        WindowEdgeSnapLayout(
            storageValue: UserDefaults.standard.string(forKey: DefaultsKey.windowEdgeSnapZoneActions)
        )
    }

    private func showEdgeSnapPreview(frame: CGRect) {
        edgeSnapPreviewGeneration += 1
        let panel: NSPanel
        if let existing = edgeSnapPreviewPanel {
            panel = existing
        } else {
            panel = makeEdgeSnapPreviewPanel()
            edgeSnapPreviewPanel = panel
        }
        panel.setFrame(frame, display: true)
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.09
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    private func hideEdgeSnapPreview(immediately: Bool) {
        guard let panel = edgeSnapPreviewPanel, panel.isVisible else { return }
        edgeSnapPreviewGeneration += 1
        let generation = edgeSnapPreviewGeneration
        if immediately {
            panel.alphaValue = 0
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self, weak panel] in
            guard let self, let panel,
                  generation == self.edgeSnapPreviewGeneration else { return }
            panel.orderOut(nil)
        }
    }

    private func makeEdgeSnapPreviewPanel() -> NSPanel {
        let panel = OverlayPanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered,
                                 defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,
                                    .transient, .ignoresCycle]
        panel.animationBehavior = .none
        panel.contentView = WindowEdgeSnapPreviewView(frame: .zero)
        return panel
    }

    // MARK: - Move and resize gesture

    private func stopGestureTracking() {
        // Restoring the AX state can enter a nested run loop. Stop taking new
        // presses before returning the one we already held.
        pointerTapDemand.remove(.gesture)
        flushPending(proxy: nil, at: nil)
        if let activeGesture { forwardToEdgeSnap(activeGesture, .moveGestureDropped) }
        activeGesture = nil
        pendingGesture = nil
        endGestureAssistiveMode()
    }

    private var gestureState: WindowGestureState {
        if activeGesture != nil { return .active }
        if pendingGesture != nil { return .pending }
        return .idle
    }

    private var trackedGestureButton: WindowPointerGesture.Button? {
        activeGesture?.button ?? pendingGesture?.button
    }

    /// Whether the button that started the press is still down. Only worth
    /// asking when the tap was switched off, because that is the one moment
    /// the release can reach the app without passing through here.
    private func isTrackedButtonDown() -> Bool {
        guard let button = trackedGestureButton else { return false }
        return CGEventSource.buttonState(.combinedSessionState,
                                         button: button == .primary ? .left : .right)
    }

    /// A press that carries the chord is held back, not taken: the app only
    /// loses it once the pointer moves far enough to mean a window gesture.
    /// A press that ends where it started is handed straight back, so an
    /// ordinary modifier click keeps working in every app.
    private func handleGestureEvent(proxy: CGEventTapProxy?,
                                    type: CGEventType,
                                    event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticEventMarker,
              event.getIntegerValueField(.eventSourceUnixProcessID) != Self.ownProcessID else { return pass }
        let disabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
        var chord: (button: WindowPointerGesture.Button, wantsResize: Bool)?
        func classify() -> WindowGestureInput {
            if disabled { return .tapDisabled(buttonStillDown: isTrackedButtonDown()) }
            guard AXIsProcessTrusted() else { return .accessibilityLost }
            let button: WindowPointerGesture.Button
            switch type {
            case .leftMouseDown, .leftMouseDragged, .leftMouseUp: button = .primary
            case .rightMouseDown, .rightMouseDragged, .rightMouseUp: button = .secondary
            default: return .otherEvent
            }
            switch type {
            case .leftMouseDown, .rightMouseDown:
                chord = gestureChord(type: type, flags: event.flags)
                return .buttonDown(sameButton: trackedGestureButton == button, chordMatched: chord != nil)
            case .leftMouseUp, .rightMouseUp:
                return .buttonUp(tracked: trackedGestureButton == button)
            default:
                let travelled = pendingGesture.map {
                    WindowGestureSupport.exceedsDragSlop(from: $0.origin, to: event.location)
                }
                return .buttonDragged(tracked: trackedGestureButton == button, pastSlop: travelled == true)
            }
        }

        let input = classify()
        let initial = WindowGestureSupport.decide(state: gestureState, input: input)
        let decision: WindowGestureDecision
        switch initial {
        case .restartAsIdle, .flushThenRestart:
            if initial == .restartAsIdle { pendingGesture = nil }
            else { flushPending(proxy: proxy, at: event.location) }
            decision = WindowGestureSupport.decide(state: .idle, input: input)
        default:
            decision = initial
        }

        switch decision {
        case .arm:
            guard let chord else { return pass }
            return arm(chord: chord, event: event)
        case .hold: return nil
        case .promote, .applyMove:
            if decision == .promote {
                guard let pending = pendingGesture else { return nil }
                promote(pending, pointer: event.location)
            }
            guard var step = activeGesture else { return nil }
            // All samples contribute to snap velocity. Promotion has
            // already queued the first frame, only later writes need pacing.
            forwardToEdgeSnap(step, .dragged(location: event.location, time: Self.seconds(of: event)))
            guard decision == .applyMove else { return nil }
            let interval: TimeInterval
            switch step.kind {
            case .resize: interval = resizeGestureUpdateInterval
            case .move: interval = moveGestureUpdateInterval
            }
            let stamp = ProcessInfo.processInfo.systemUptime
            if stamp - step.lastAppliedAt >= interval {
                enqueueGestureApply(step, pointer: event.location)
                step.lastAppliedAt = stamp
                activeGesture = step
            }
            return nil
        case .applyFinish, .dropState:
            let last = activeGesture
            if decision == .dropState {
                if let last { forwardToEdgeSnap(last, .moveGestureDropped) }
            } else if let last {
                enqueueGestureApply(last, pointer: event.location)
            }
            activeGesture = nil
            if decision == .dropState { pendingGesture = nil }
            endGestureAssistiveMode()
            guard decision == .applyFinish else { return pass }
            if let last {
                forwardToEdgeSnap(last, .up(location: event.location, time: Self.seconds(of: event)))
            }
            return nil
        case .flushThenPass, .replayThenPass:
            let unavailable = decision == .flushThenPass && disabled
            flushPending(proxy: unavailable ? nil : proxy, at: unavailable ? nil : event.location)
            return pass
        case .passThrough, .restartAsIdle, .flushThenRestart: return pass
        }
    }

    /// A modifier move tracks the exact window whose frame the gesture writes.
    /// Only moves forward their steps to edge snapping.
    private func forwardToEdgeSnap(_ gesture: WindowPointerGesture,
                                   _ input: WindowEdgeSnapPointerInput) {
        guard gesture.snapsAtEdges, case .move = gesture.kind else { return }
        DispatchQueue.main.async { [weak self] in self?.handleEdgeSnapInput(input) }
    }

    /// Lets every queued frame write land before the caller continues.
    ///
    /// Gesture ends are the only place this is paid, never the per-event path,
    /// and at most one write per window is ever outstanding because they
    /// coalesce. It is what keeps two separate things in order: a gesture's
    /// last write going out before the flag it suspended is restored, and that
    /// whole sequence finishing before the next gesture suspends the flag
    /// again. Without it a second gesture can read the flag while the first
    /// gesture's restore is still queued, and then drive its own writes with
    /// the flag back on, which is the case the suspension exists to prevent.
    private func flushGestureApplies() {
        gestureApplyQueue.sync {}
    }

    private func endGestureAssistiveMode() {
        flushGestureApplies()
        let suspension = gestureAssistiveMode
        gestureAssistiveMode = nil
        // With the grant revoked there is no safe way to touch the app again;
        // the flag comes back when the assistive client sets it.
        guard AXIsProcessTrusted() else { return }
        suspension?.resume()
    }

    private func gestureChord(type: CGEventType,
                              flags: CGEventFlags) -> (button: WindowPointerGesture.Button,
                                                       wantsResize: Bool)? {
        guard type == .leftMouseDown || type == .rightMouseDown else { return nil }
        let saved = UserDefaults.standard.string(forKey: DefaultsKey.windowGestureModifiers)
        let move = WindowGestureSupport.modifiers(from: saved)
        let matches = WindowGestureSupport.modifiersMatch(eventFlags: flags, expected: move)
        if type == .rightMouseDown { return matches ? (.secondary, true) : nil }
        if matches { return (.primary, false) }
        let resize = WindowGestureSupport.resizeModifiers(from: move)
        return WindowGestureSupport.modifiersMatch(eventFlags: flags, expected: resize) ? (.primary, true) : nil
    }
    /// Takes custody of a press that matches the chord over a window this
    /// service can actually move. Anything it cannot move keeps its click.
    private func arm(chord: (button: WindowPointerGesture.Button, wantsResize: Bool),
                     event: CGEvent) -> Unmanaged<CGEvent>? {
        let claims = edgeSnapSystemDrag == .claimed ? nil : edgeSnapOptionClaims
        let pass = Unmanaged.passUnretained(event)
        guard let target = gestureTarget(at: event.location, requiresResize: chord.wantsResize) else { return pass }
        let rect = CGRect(origin: target.frame.origin, size: target.frame.size)
        var operation = WindowPointerGesture.Kind.move
        if chord.wantsResize {
            let edges = WindowGestureSupport.resizeEdges(at: event.location, in: rect)
            guard !edges.isEmpty else { return pass }
            operation = .resize(edges)
        }
        guard let copy = event.copy() else { return pass }
        pendingGesture = PendingWindowGesture(down: copy, button: chord.button, kind: operation,
            window: target.window, app: target.app, originalFrame: rect, origin: event.location,
            optionClaimsAtPress: claims)
        return nil
    }

    /// The press became a gesture. Raising happens here and not at the press,
    /// so a plain modifier click never activates or reorders a window.
    private func promote(_ pending: PendingWindowGesture, pointer: CGPoint) {
        pendingGesture = nil
        // Suspended for the whole gesture, not per frame write: the writes come
        // at pointer speed and the flag only needs to move twice.
        gestureAssistiveMode?.resume()
        gestureAssistiveMode = EnhancedUserInterfaceSuspension.suspend(forAppOf: pending.window)
        if UserDefaults.standard.bool(forKey: DefaultsKey.windowGestureRaiseWindow) {
            _ = pending.app.activate(options: [])
            AXUIElementPerformAction(pending.window, kAXRaiseAction as CFString)
        }
        // Edge snapping follows this exact window. One more question beside
        // the ones above, asked only once a move that may snap has begun, so a
        // plain modifier click never pays for it.
        var snapWindowID: CGWindowID?
        if case .move = pending.kind, pointerTapDemand.contains(.edgeSnap),
           edgeSnapSystemDrag != .claimed, let claims = pending.optionClaimsAtPress,
           let windowID = AXWindowResolver.windowID(for: pending.window),
           claims == edgeSnapOptionClaims {
            snapWindowID = windowID
        }
        // The press point stays the anchor: measuring from where the slop was
        // crossed would leave the window trailing the pointer for good.
        var gesture = WindowPointerGesture(window: pending.window,
                                           kind: pending.kind,
                                           button: pending.button,
                                           originalFrame: pending.originalFrame,
                                           pointerStart: pending.origin,
                                           lastAppliedAt: ProcessInfo.processInfo.systemUptime,
                                           snapsAtEdges: snapWindowID != nil)
        if let windowID = snapWindowID {
            forwardToEdgeSnap(gesture, .moveGestureBegan(pressOrigin: pending.origin,
                                                         initialFrame: pending.originalFrame,
                                                         windowID: windowID,
                                                         processID: pending.app.processIdentifier))
        }
        enqueueGestureApply(gesture, pointer: pointer)
        gesture.lastAppliedAt = ProcessInfo.processInfo.systemUptime
        activeGesture = gesture
    }

    /// Puts a held press back into the stream. It carries the release point
    /// and the current time so the app reads the pair as one short click on
    /// one element, however long the button was held.
    private func flushPending(proxy: CGEventTapProxy?, at point: CGPoint?) {
        guard let pending = pendingGesture else { return }
        pendingGesture = nil
        let down = pending.down
        down.location = point ?? pending.origin
        down.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        // Posted through the tap it is leaving, which places it ahead of
        // the event this callback is about to return.
        if let proxy {
            if MainHandledTap.post(down, through: proxy) { return }
            // The callback stopped waiting for this handler, so the event it
            // held has gone on without the press. Behind its own release the
            // press would stay down with nothing left to lift it.
            guard CGEventSource.buttonState(.combinedSessionState,
                                            button: pending.button == .primary ? .left : .right)
            else { return }
        }
        down.post(tap: .cgSessionEventTap)
    }

    /// Window frames are written here, never on the thread that answers the
    /// event tap.
    ///
    /// `setPosition` and `setSize` are messages to the window's own
    /// application, answered by that application's main thread — the one busy
    /// redrawing the window being dragged. Waiting for that answer inside the
    /// tap callback made every drag in every app wait with it. Nothing reads
    /// the result: every call site already discards it.
    ///
    /// Serial, because a move that lands out of order puts the window back
    /// where the pointer no longer is. Coalescing, because a slow write must
    /// not build a backlog the window then animates through after the drag has
    /// finished: only the newest position is ever pending.
    private let gestureApplyQueue = DispatchQueue(label: "com.yqsoftware.utilities.window-gesture-apply",
                                                  qos: .userInteractive)
    private let gestureApplyLock = NSLock()
    private var pendingGestureApply: (gesture: WindowPointerGesture, pointer: CGPoint)?
    private var gestureApplyDraining = false

    private func enqueueGestureApply(_ gesture: WindowPointerGesture, pointer: CGPoint) {
        gestureApplyLock.lock()
        pendingGestureApply = (gesture, pointer)
        let alreadyDraining = gestureApplyDraining
        gestureApplyDraining = true
        gestureApplyLock.unlock()
        guard !alreadyDraining else { return }
        gestureApplyQueue.async { [weak self] in self?.drainGestureApplies() }
    }

    private func drainGestureApplies() {
        while true {
            gestureApplyLock.lock()
            let next = pendingGestureApply
            pendingGestureApply = nil
            if next == nil { gestureApplyDraining = false }
            gestureApplyLock.unlock()
            guard let next else { return }
            apply(next.gesture, pointer: next.pointer)
        }
    }

    private func apply(_ gesture: WindowPointerGesture, pointer: CGPoint) {
        let initial = gesture.originalFrame
        let destination: CGPoint
        switch gesture.kind {
        case .move:
            destination = WindowGestureSupport.movedOrigin(from: initial.origin,
                pointerStart: gesture.pointerStart, pointerNow: pointer)
        case .resize(let edges):
            let request = WindowGestureSupport.resizedFrame(from: initial, pointerStart: gesture.pointerStart,
                                                            pointerNow: pointer, edges: edges)
            // Move only after the application has imposed its size constraints.
            guard setSize(request.size, on: gesture.window) else { return }
            let measured = frame(of: gesture.window)
            guard let anchor = WindowGestureSupport.anchoredOriginIfNeeded(original: initial,
                    requestedOrigin: request.origin, acceptedSize: measured?.size ?? request.size, edges: edges)
            else { return }
            if let current = measured?.origin,
               !(abs(current.x - anchor.x) > 0.5 || abs(current.y - anchor.y) > 0.5) { return }
            destination = anchor
        }
        _ = setPosition(destination, on: gesture.window)
    }

    private func gestureTarget(at point: CGPoint,
                               requiresResize: Bool) -> WindowGestureTarget? {
        func regularApp(_ pid: pid_t) -> NSRunningApplication? {
            guard pid != ProcessInfo.processInfo.processIdentifier,
                  let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated, app.activationPolicy == .regular else { return nil }
            return app
        }
        func hitWindow() -> AXUIElement? {
            var hit: AXUIElement?
            // Set timeouts on individual elements only. The system-wide
            // element would change the default timeout for the entire app.
            let status = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),
                                                          Float(point.x), Float(point.y), &hit)
            guard status == .success, let hit else { return nil }
            AXUIElementSetMessagingTimeout(hit, 0.25)
            if role(of: hit) == kAXWindowRole as String { return hit }
            return windowAttribute(hit, kAXWindowAttribute as String)
                ?? windowAttribute(hit, kAXTopLevelUIElementAttribute as String)
        }
        func receiver() -> AXUIElement? {
            guard let id = WindowServerSupport.receivingWindow(at: point),
                  let owner = WindowServerSupport.ownerProcessID(ofWindowID: id), regularApp(owner) != nil
            else { return nil }
            let root = AXUIElementCreateApplication(owner)
            return AXWindowResolver.publishedElement(for: id, in: root,
                                                      deadline: ProcessInfo.processInfo.systemUptime + 0.1)
        }

        guard let window = hitWindow() ?? receiver() else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.25)
        guard role(of: window) == kAXWindowRole as String, !boolAttribute(window, "AXFullScreen"),
              canSetPosition(on: window), !requiresResize || canSetSize(on: window) else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(window, &owner) == .success, let app = regularApp(owner),
              let bounds = frame(of: window), bounds.size.width > 80 && bounds.size.height > 80,
              CGRect(origin: bounds.origin, size: bounds.size).contains(point) else { return nil }
        return WindowGestureTarget(window: window, app: app, frame: bounds)
    }

    private func canSetFrame(on window: AXUIElement) -> Bool {
        canSetPosition(on: window) && canSetSize(on: window)
    }

    private func writable(_ key: String, on window: AXUIElement) -> Bool {
        var flag = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(window, key as CFString, &flag)
        return status == .success && flag.boolValue
    }

    private func canSetPosition(on window: AXUIElement) -> Bool {
        writable(kAXPositionAttribute as String, on: window)
    }

    private func canSetSize(on window: AXUIElement) -> Bool {
        writable(kAXSizeAttribute as String, on: window)
    }

    private func canSetFullScreen(on window: AXUIElement) -> Bool {
        writable("AXFullScreen", on: window)
    }
    private func setPosition(_ point: CGPoint, on element: AXUIElement) -> Bool {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    private func setSize(_ size: CGSize, on element: AXUIElement) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    private func frame(of element: AXUIElement) -> WindowLayoutFrame? {
        guard let origin = pointAttribute(element, kAXPositionAttribute as String),
              let size = sizeAttribute(element, kAXSizeAttribute as String),
              size.width > 0,
              size.height > 0
        else { return nil }
        return WindowLayoutFrame(origin: origin, size: size)
    }

    private func bestScreen(for frame: WindowLayoutFrame,
                            screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        let appKitFrame = appKitFrame(fromAX: frame)
        return screens.max { lhs, rhs in
            lhs.frame.intersection(appKitFrame).area < rhs.frame.intersection(appKitFrame).area
        } ?? NSScreen.main ?? screens.first
    }

    private func adjacentScreen(to current: NSScreen,
                                screens: [NSScreen],
                                movingForward: Bool) -> NSScreen? {
        guard let currentIndex = screens.firstIndex(where: { $0 === current }),
              let destinationIndex = WindowLayoutGeometry.adjacentDisplayIndex(
                currentIndex: currentIndex,
                frames: screens.map(\.frame),
                movingForward: movingForward
              )
        else { return nil }
        return screens[destinationIndex]
    }

    private func neighbourScreen(to current: NSScreen,
                                 screens: [NSScreen],
                                 direction: WindowLayoutGeometry.DisplayDirection) -> NSScreen? {
        guard let currentIndex = screens.firstIndex(where: { $0 === current }),
              let destinationIndex = WindowLayoutGeometry.neighbourIndex(
                currentIndex: currentIndex,
                frames: screens.map(\.frame),
                direction: direction
              )
        else { return nil }
        return screens[destinationIndex]
    }

    private func axFrame(fromAppKit rect: NSRect) -> WindowLayoutFrame {
        WindowLayoutFrame(origin: CGPoint(x: rect.minX, y: menuBarScreenTopY - rect.maxY),
                          size: rect.size)
    }

    private func appKitFrame(fromAX frame: WindowLayoutFrame) -> NSRect {
        NSRect(x: frame.origin.x,
               y: menuBarScreenTopY - frame.origin.y - frame.size.height,
               width: frame.size.width,
               height: frame.size.height)
    }

    private var menuBarScreenTopY: CGFloat {
        let menuBarScreen = NSScreen.screens.first {
            abs($0.frame.minX) < 0.5 && abs($0.frame.minY) < 0.5
        }
        return (menuBarScreen ?? NSScreen.main ?? NSScreen.screens.first)?.frame.maxY ?? 0
    }

    private func read(_ name: String, from element: AXUIElement) -> CFTypeRef? {
        var result: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &result)
        return status == .success ? result : nil
    }

    private func role(of element: AXUIElement) -> String? {
        stringAttribute(element, kAXRoleAttribute as String)
    }

    private func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool {
        (read(attribute, from: element) as? Bool) ?? false
    }

    private func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        read(attribute, from: element) as? String
    }

    private func windowAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = read(attribute, from: element), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private func windowsAttribute(_ element: AXUIElement) -> [AXUIElement]? {
        read(kAXWindowsAttribute as String, from: element) as? [AXUIElement]
    }

    private func geometry(_ name: String, from element: AXUIElement, type: AXValueType) -> AXValue? {
        guard let raw = read(name, from: element), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        return AXValueGetType(value) == type ? value : nil
    }

    private func pointAttribute(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let value = geometry(attribute, from: element, type: .cgPoint) else { return nil }
        var result = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &result) ? result : nil
    }

    private func sizeAttribute(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let value = geometry(attribute, from: element, type: .cgSize) else { return nil }
        var result = CGSize.zero
        return AXValueGetValue(value, .cgSize, &result) ? result : nil
    }
}

private struct WindowLayoutTarget {
    let window: AXUIElement
    let key: WindowLayoutWindowKey
    let frame: WindowLayoutFrame

    var windowID: CGWindowID { key.windowID }
}

private struct WindowDirectionalSession {
    let target: WindowLayoutTarget
    let visibleFrame: NSRect
    let pointerOrigin: CGPoint
    var action: WindowDirectionalAction?
    var manualOverride: WindowDirectionalAction?
    let modifierOwnership: WindowDirectionalModifierOwnership?
}

/// Native glass-ring container; no upstream artwork or media is bundled.
private final class WindowDirectionalIndicatorView: NSView {
    private let canvas: WindowDirectionalIndicatorCanvasView

    var action: WindowDirectionalAction? {
        didSet { canvas.action = action }
    }

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        let effect = NSVisualEffectView(frame: CGRect(origin: .zero, size: frameRect.size))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.autoresizingMask = [.width, .height]
        canvas = WindowDirectionalIndicatorCanvasView(
            frame: CGRect(origin: .zero, size: frameRect.size))
        canvas.autoresizingMask = [.width, .height]
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = frameRect.width / 2
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        addSubview(effect)
        addSubview(canvas, positioned: .above, relativeTo: effect)
    }

    required init?(coder: NSCoder) {
        nil
    }
}

/// The canvas stays separate from `NSVisualEffectView`: AppKit may composite
/// the material after a visual-effect subclass draws, hiding custom artwork.
private final class WindowDirectionalIndicatorCanvasView: NSView {
    var action: WindowDirectionalAction? { didSet { needsDisplay = true } }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        let center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        let outerRadius: CGFloat = 84
        let innerRadius: CGFloat = 46
        let track = annulus(center: center, outer: outerRadius, inner: innerRadius)

        // 1. Subtle frosted track background
        context.saveGState()
        context.addPath(track)
        context.setFillColor(NSColor(white: 0.10, alpha: 0.35).cgColor)
        context.fillPath(using: .evenOdd)
        context.restoreGState()

        // 2. Soft borders for track
        context.saveGState()
        context.addPath(track)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        context.setLineWidth(0.75)
        context.strokePath()
        context.restoreGState()

        // 3. Highlight active sector if one of the 8 directions is active
        if let direction = Direction(action: action) {
            let highlight = sector(center: center,
                                   outer: outerRadius - 1.5,
                                   inner: innerRadius + 1.5,
                                   centerAngle: direction.angle)
            context.saveGState()
            context.addPath(highlight)
            context.clip()

            let accent = NSColor.controlAccentColor
            let lighterAccent = accent.blended(withFraction: 0.30, of: .white) ?? accent
            let colors = [
                lighterAccent.withAlphaComponent(0.85).cgColor,
                accent.withAlphaComponent(0.75).cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: colors,
                                         locations: [0, 1]) {
                let rad = direction.angle * .pi / 180
                let startPoint = CGPoint(x: center.x + cos(rad) * innerRadius,
                                         y: center.y + sin(rad) * innerRadius)
                let endPoint = CGPoint(x: center.x + cos(rad) * outerRadius,
                                       y: center.y + sin(rad) * outerRadius)
                context.drawLinearGradient(gradient, start: startPoint, end: endPoint, options: [])
            }
            context.restoreGState()
        }

        // 4. Subtle dividers between the 8 sectors
        drawDividers(center: center, inner: innerRadius + 4, outer: outerRadius - 4, context: context)

        // 5. Directional pips on the outer ring
        drawDirectionPips(center: center, radius: (innerRadius + outerRadius) / 2, activeDirection: Direction(action: action), context: context)

        // 6. Center Hub & Glyph
        drawCenterHub(center: center, action: action, context: context)
    }

    private func annulus(center: CGPoint, outer: CGFloat, inner: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer,
                                   width: outer * 2, height: outer * 2))
        path.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner,
                                   width: inner * 2, height: inner * 2))
        return path
    }

    private func sector(center: CGPoint, outer: CGFloat, inner: CGFloat,
                        centerAngle: CGFloat) -> CGPath {
        let start = (centerAngle - 22.5) * .pi / 180
        let end = (centerAngle + 22.5) * .pi / 180
        let path = CGMutablePath()
        path.addArc(center: center, radius: outer, startAngle: start,
                    endAngle: end, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: end,
                    endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }

    private func drawDividers(center: CGPoint, inner: CGFloat, outer: CGFloat,
                              context: CGContext) {
        context.saveGState()
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        context.setLineWidth(0.6)
        for angle in stride(from: CGFloat(22.5), to: 360, by: 45) {
            let radians = angle * .pi / 180
            context.move(to: CGPoint(x: center.x + cos(radians) * inner,
                                     y: center.y + sin(radians) * inner))
            context.addLine(to: CGPoint(x: center.x + cos(radians) * outer,
                                        y: center.y + sin(radians) * outer))
        }
        context.strokePath()
        context.restoreGState()
    }

    private func drawDirectionPips(center: CGPoint, radius: CGFloat,
                                   activeDirection: Direction?, context: CGContext) {
        for direction in Direction.allCases {
            let isActive = direction == activeDirection
            let rad = direction.angle * .pi / 180
            let pipCenter = CGPoint(x: center.x + cos(rad) * radius,
                                    y: center.y + sin(rad) * radius)
            let pipRadius: CGFloat = isActive ? 3.5 : 2.0
            let pipRect = CGRect(x: pipCenter.x - pipRadius,
                                 y: pipCenter.y - pipRadius,
                                 width: pipRadius * 2,
                                 height: pipRadius * 2)
            context.saveGState()
            if isActive {
                context.setShadow(offset: .zero, blur: 8,
                                  color: NSColor.white.withAlphaComponent(0.8).cgColor)
                context.setFillColor(NSColor.white.cgColor)
            } else {
                context.setFillColor(NSColor.white.withAlphaComponent(0.35).cgColor)
            }
            context.fillEllipse(in: pipRect)
            context.restoreGState()
        }
    }

    private func drawCenterHub(center: CGPoint, action: WindowDirectionalAction?, context: CGContext) {
        let palette: (background: NSColor, rim: NSColor, outline: NSColor, weight: CGFloat)
        switch action {
        case .maximize?:
            palette = (.controlAccentColor.withAlphaComponent(0.30), .controlAccentColor.withAlphaComponent(0.80),
                       .white.withAlphaComponent(0.95), 1.5)
        case .minimize?:
            palette = (.systemYellow.withAlphaComponent(0.22), .systemYellow.withAlphaComponent(0.85),
                       .systemYellow.withAlphaComponent(0.90), 1.5)
        default:
            palette = (NSColor(white: 0.14, alpha: 0.80), .white.withAlphaComponent(0.18),
                       .white.withAlphaComponent(action == nil ? 0.50 : 0.85), 1)
        }
        let hub = CGRect(x: center.x - 38, y: center.y - 38, width: 76, height: 76)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: NSColor.black.withAlphaComponent(0.25).cgColor)
        context.setFillColor(palette.background.cgColor)
        context.fillEllipse(in: hub)
        context.restoreGState()
        context.setStrokeColor(palette.rim.cgColor)
        context.setLineWidth(palette.weight)
        context.strokeEllipse(in: hub.insetBy(dx: 0.5, dy: 0.5))

        func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
            CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        let window = CGRect(x: center.x - 16, y: center.y - 12, width: 32, height: 24)
        context.saveGState()
        context.addPath(rounded(window, 4.5))
        context.setStrokeColor(palette.outline.cgColor)
        context.setLineWidth(1.4)
        context.strokePath()
        context.restoreGState()

        guard let action else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if action == .minimize {
            context.move(to: CGPoint(x: center.x, y: center.y + 4.5))
            context.addLine(to: CGPoint(x: center.x, y: center.y - 3.5))
            context.move(to: CGPoint(x: center.x - 4, y: center.y - 0.5))
            context.addLine(to: CGPoint(x: center.x, y: center.y - 4.5))
            context.addLine(to: CGPoint(x: center.x + 4, y: center.y - 0.5))
            context.setStrokeColor(NSColor.systemYellow.withAlphaComponent(0.95).cgColor)
            context.setLineWidth(1.8)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
            return
        }
        let inner = window.insetBy(dx: 2.5, dy: 2.5)
        if action == .maximize { context.addPath(rounded(inner, 2.5)) }
        else if let region = glyphRegion(for: action, in: inner) { context.addPath(rounded(region, 2)) }
        else { return }
        context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.95).cgColor)
        context.fillPath()
    }

    private func glyphRegion(for action: WindowDirectionalAction, in rect: CGRect) -> CGRect? {
        switch action {
        case .leftHalf: return CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)
        case .rightHalf: return CGRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)
        case .topHalf: return CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height / 2)
        case .bottomHalf: return CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height / 2)
        case .topLeft: return CGRect(x: rect.minX, y: rect.midY, width: rect.width / 2, height: rect.height / 2)
        case .topRight: return CGRect(x: rect.midX, y: rect.midY, width: rect.width / 2, height: rect.height / 2)
        case .bottomLeft: return CGRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height / 2)
        case .bottomRight: return CGRect(x: rect.midX, y: rect.midY, width: rect.width / 2, height: rect.height / 2)
        case .maximize: return rect
        case .minimize: return nil
        }
    }

    private enum Direction: CaseIterable {
        case right, topRight, top, topLeft, left, bottomLeft, bottom, bottomRight

        var angle: CGFloat {
            switch self {
            case .right: return 0
            case .topRight: return 45
            case .top: return 90
            case .topLeft: return 135
            case .left: return 180
            case .bottomLeft: return 225
            case .bottom: return 270
            case .bottomRight: return 315
            }
        }

        var action: WindowDirectionalAction {
            switch self {
            case .right: return .rightHalf
            case .topRight: return .topRight
            case .top: return .topHalf
            case .topLeft: return .topLeft
            case .left: return .leftHalf
            case .bottomLeft: return .bottomLeft
            case .bottom: return .bottomHalf
            case .bottomRight: return .bottomRight
            }
        }

        init?(action: WindowDirectionalAction?) {
            guard let action, let value = Self.allCases.first(where: { $0.action == action }) else {
                return nil
            }
            self = value
        }
    }
}

/// Everything the deferred settle verification needs to finish judging a
/// discrete layout action after the grace period.
private struct SettleContext {
    let window: AXUIElement
    let windowID: CGWindowID
    let frame: WindowLayoutFrame
    let targetRect: NSRect
    let screenVisibleFrame: NSRect
    let action: WindowLayoutAction
    let original: WindowLayoutFrame?
    let previousAction: WindowLayoutAction?
    let previousRestoreFrame: WindowLayoutFrame?
    /// The side key recorded for the size cycle, nil for other placements.
    /// Opt-in drag restoration also uses the settled frame without a side key.
    let cyclePress: WindowLayoutAction?
    let windowKey: WindowLayoutWindowKey
    /// Which published result this settle belongs to; a late failure only
    /// speaks when no newer action has published since.
    let resultGeneration: Int
}

private struct WindowLayoutPlacement {
    let frame: WindowLayoutFrame
    let rect: NSRect
}

private struct WindowGestureTarget {
    let window: AXUIElement
    let app: NSRunningApplication
    let frame: WindowLayoutFrame
}

private enum WindowEdgeSnapPointerInput {
    case down(location: CGPoint, flags: CGEventFlags)
    /// `time` is the event's own timestamp, in seconds of uptime.
    case dragged(location: CGPoint, time: TimeInterval)
    case up(location: CGPoint, time: TimeInterval)
    /// A modifier move took the window and supplies its remaining steps.
    case moveGestureBegan(pressOrigin: CGPoint, initialFrame: CGRect,
                          windowID: CGWindowID, processID: pid_t)
    /// The modifier move ended without a release, so nothing may snap.
    case moveGestureDropped
}

private struct WindowEdgeSnapDrag {
    let window: AXUIElement
    let key: WindowLayoutWindowKey
    var initialFrame: CGRect
    let pointerStart: CGPoint
    let protectsSystemTopEdge: Bool
    let quartzScreenFrames: [CGRect]
    let enabledZones: Set<WindowEdgeSnapZone>
    var lastSampleAt: TimeInterval
    var mismatchCount: Int
    var isMoving: Bool
    var target: WindowEdgeSnapTarget?
    var restorePending = false
    var pressFrame: WindowLayoutFrame {
        WindowLayoutFrame(origin: initialFrame.origin, size: initialFrame.size)
    }
    // Both lookup paths begin with the press geometry. Only an assisted
    // move can skip waiting for a matching WindowServer displacement.
    static func begin(_ resolved: (window: AXUIElement, key: WindowLayoutWindowKey),
                      frame: CGRect, origin: CGPoint, protectsTop: Bool, screens: [CGRect],
                      zones: Set<WindowEdgeSnapZone>, assisted: Bool) -> Self {
        Self(window: resolved.window, key: resolved.key, initialFrame: frame, pointerStart: origin,
             protectsSystemTopEdge: protectsTop, quartzScreenFrames: screens, enabledZones: zones,
             lastSampleAt: 0, mismatchCount: 0, isMoving: assisted, target: nil)
    }
}

/// A press the tap is holding while it is still undecided. It keeps the
/// original event so the click can be handed back untouched, with its
/// modifiers and its click count intact.
private struct PendingWindowGesture {
    let down: CGEvent
    let button: WindowPointerGesture.Button
    let kind: WindowPointerGesture.Kind
    let window: AXUIElement
    let app: NSRunningApplication
    let originalFrame: CGRect
    let origin: CGPoint
    let optionClaimsAtPress: UInt64?
}

private struct WindowPointerGesture {
    enum Button {
        case primary
        case secondary
    }

    enum Kind {
        case move
        case resize(WindowGestureResizeEdges)
    }

    let window: AXUIElement
    let kind: Kind
    let button: Button
    let originalFrame: CGRect
    let pointerStart: CGPoint
    var lastAppliedAt: TimeInterval
    /// Edge snapping was running when the gesture began.
    var snapsAtEdges = false
}

private final class WindowEdgeSnapPreviewView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        updateAppearance()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        updateAppearance()
        setAccessibilityElement(false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        guard let layer else { return }
        let accent = NSColor.controlAccentColor
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.backgroundColor = accent.withAlphaComponent(0.16).cgColor
        layer.borderColor = accent.withAlphaComponent(0.88).cgColor
        layer.borderWidth = 2
    }
}

private extension NSRect {
    var area: CGFloat {
        guard !isNull, !isEmpty else { return 0 }
        return width * height
    }
}
