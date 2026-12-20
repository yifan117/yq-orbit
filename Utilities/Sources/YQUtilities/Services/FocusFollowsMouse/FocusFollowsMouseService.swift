// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Separate hover query results from focus dispatch and track completion ownership.

import AppKit
import ApplicationServices
import CoreGraphics

final class FocusFollowsMouseService {
    static let shared = FocusFollowsMouseService()

    private let queryQueue = DispatchQueue(label: "com.yqsoftware.utilities.focus-follows-mouse")
    private var timer: Timer?
    private var mouseMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var state = FocusFollowsMouseState()
    private var delayMilliseconds = FocusFollowsMouseSupport.defaultDelayMilliseconds
    private var isRunning = false
    private var sessionGeneration: UInt64 = 0

    private struct DesktopContext: Equatable {
        let finder: NSRunningApplication
        let generation: UInt64
        let raise = UserDefaults.standard.bool(forKey: DefaultsKey.focusFollowsMouseRaise)
        let waitForStop = UserDefaults.standard.bool(forKey: DefaultsKey.focusFollowsMouseWaitForStop)
        let delay = FocusFollowsMouseService.savedDelay()
        let exclusions = MouseAppExceptions.shared.list(.focusFollowsMouse)
        // Count physical input only. The handoff sends focus records and,
        // on macOS 27, a press directly to the process.
        let input = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown].map {
            CGEventSource.counterForEventType(.hidSystemState, eventType: $0)
        }

        static func current(generation: UInt64) -> DesktopContext? {
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleIdentifier == Defaults.finderBundleIdentifier,
                  app.bundleURL?.path == "/System/Library/CoreServices/Finder.app" else { return nil }
            return DesktopContext(finder: app, generation: generation)
        }
    }

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in
            self?.syncWithPreferences()
        }
    }

    func syncWithPreferences() {
        let wanted = AppFeature.focusFollowsMouse.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.focusFollowsMouseEnabled)
        if SessionActivitySupport.tapShouldRun(
            featureWanted: wanted,
            accessibilityGranted: AXIsProcessTrusted(),
            sessionIsActive: SessionActivity.shared.isActive
        ) {
            start()
        } else {
            stop()
        }
    }

    func preferencesDidChange() {
        delayMilliseconds = Self.savedDelay()
    }

    func stop() {
        resetMovement()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        isRunning = false
    }

    private func start() {
        preferencesDidChange()
        guard !isRunning else { return }
        guard let mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged],
            handler: { [weak self] event in
                guard let point = event.cgEvent?.location else { return }
                self?.recordMovement(to: point)
            }
        ) else { return }
        self.mouseMonitor = mouseMonitor

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let resets = [(workspaceCenter, NSWorkspace.activeSpaceDidChangeNotification),
                      (workspaceCenter, NSWorkspace.didWakeNotification),
                      (NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)]
        observers = resets.map { center, name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.resetMovement()
            }
        }
        isRunning = true
    }

    private func recordMovement(to point: CGPoint) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.recordMovement(to: point)
            }
            return
        }
        guard isRunning else { return }
        // Raising always waits for the pointer to stop, so windows passed on
        // the way are not reshuffled. Without a raise, the user may instead
        // have the delay count time over a window while the pointer moves.
        let waitsForStop = UserDefaults.standard.bool(forKey: DefaultsKey.focusFollowsMouseRaise)
            || UserDefaults.standard.bool(forKey: DefaultsKey.focusFollowsMouseWaitForStop)
        state.recordMovement(to: point, at: ProcessInfo.processInfo.systemUptime,
                             windowID: waitsForStop ? nil : Self.receivingWindow(at: point))
        startEvaluationTimerIfNeeded()
    }

    private func startEvaluationTimerIfNeeded() {
        guard isRunning, timer == nil, state.hasPendingEvaluation else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.evaluateIfSettled() }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func finishEvaluation(_ evaluation: FocusFollowsMouseEvaluation, succeeded: Bool) {
        state.finishEvaluation(evaluation, succeeded: succeeded)
        startEvaluationTimerIfNeeded()
    }

    private func resetMovement() {
        sessionGeneration &+= 1
        state.reset()
        timer?.invalidate()
        timer = nil
    }

    /// Nothing held down: no mouse button pressed and no modifier. Asked
    /// again when the window query answers, because the query takes long
    /// enough for a click or a shortcut to begin while it runs, and a pointer
    /// that never moved keeps the answer looking current.
    private var nothingIsHeldDown: Bool {
        NSEvent.pressedMouseButtons == 0
            && NSEvent.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
    }

    private func evaluateIfSettled() {
        defer {
            if !state.hasPendingEvaluation {
                timer?.invalidate()
                timer = nil
            }
        }
        guard AXIsProcessTrusted(),
              nothingIsHeldDown,
              let evaluation = state.nextEvaluation(
                  at: ProcessInfo.processInfo.systemUptime,
                  delayMilliseconds: delayMilliseconds)
        else { return }
        if MouseAppExceptions.shared.excludesPointerTarget(
            .focusFollowsMouse, at: evaluation.point) {
            finishEvaluation(evaluation, succeeded: true)
            return
        }
        guard let pointerWindowID = Self.receivingWindow(at: evaluation.point) else {
            finishEvaluation(evaluation, succeeded: false)
            return
        }

        // WindowServer cannot report ignoresMouseEvents. Read our windows on
        // main so full-screen brightness overlays do not block focus everywhere.
        let clickThroughWindowIDs = Set(NSApp.windows.filter(\.ignoresMouseEvents).compactMap {
            CGWindowID(exactly: $0.windowNumber)
        })
        let context = DesktopContext.current(generation: sessionGeneration)
        let finderPID = context?.finder.processIdentifier
        queryQueue.async { [weak self] in
            guard let self else { return }
            let target = FocusFollowsMouseSupport.queryWindow(
                in: WindowServerSupport.onScreenWindowInfo(), at: evaluation.point,
                pointerWindowID: pointerWindowID,
                ownProcessID: ProcessInfo.processInfo.processIdentifier,
                clickThroughWindowIDs: clickThroughWindowIDs
            ) { self.target(at: evaluation.point, processID: $0, frontmostFinder: $0 == finderPID) }
            DispatchQueue.main.async { [weak self] in
                self?.resolve(target, for: evaluation, pointerWindowID: pointerWindowID, context: context)
            }
        }
    }

    // Complete synchronous decisions here. Only an asynchronous focus operation
    // takes ownership of the evaluation and finishes it through its callback.
    private func resolve(_ target: Target?, for evaluation: FocusFollowsMouseEvaluation,
                         pointerWindowID: CGWindowID, context: DesktopContext?) {
        enum Resolution { case rejected, satisfied, transferred }
        var outcome = Resolution.rejected
        defer {
            if outcome != .transferred { finishEvaluation(evaluation, succeeded: outcome == .satisfied) }
        }
        guard let target else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processID
        let current = { [weak self] in
            guard let self, self.isRunning, self.nothingIsHeldDown,
                  self.state.isCurrent(evaluation) else { return false }
            return Self.receivingWindow(at: evaluation.point) == pointerWindowID
        }
        guard current(), let app = NSRunningApplication(processIdentifier: target.processID),
              app.activationPolicy == .regular, !app.isTerminated else { return }
        let needsFocus = FocusFollowsMouseSupport.shouldActivate(
            targetWindowID: target.windowID,
            focusedWindowID: target.focusedWindowID,
            focusedWindowBlocksTarget: target.focusedWindowBlocksTarget,
            focusedWindowSharesRoot: target.focusedWindowSharesRoot,
            targetAppIsFrontmost: frontmost,
            focusIsOnDesktop: target.desktop != nil)
        guard needsFocus else {
            outcome = .satisfied
            return
        }
        // Never travel to another Space during an in-flight desktop transition.
        guard !SpaceWindowBridge.isParkedOnHiddenSpace(target.windowID) else { return }
        if let desktop = target.desktop {
            guard let context, target.windowID == pointerWindowID, context.finder == app,
                  SpaceWindowBridge.isWindowOrderedIn(target.windowID) != false,
                  !SpaceWindowBridge.isParkedOnHiddenSpace(desktop.id) else { return }
            outcome = .transferred
            focusFromDesktop(desktop, target: target, context: context,
                             evaluation: evaluation, isCurrent: current)
        } else if UserDefaults.standard.bool(forKey: DefaultsKey.focusFollowsMouseRaise) {
            WindowActivator.activate(pid: target.processID, windowID: target.windowID,
                                     appName: app.localizedName ?? "", retry: false)
            outcome = .satisfied
        } else {
            outcome = .transferred
            focusInPlace(target, app: app, frontmost: frontmost, evaluation: evaluation, current: current)
        }
    }

    private func focusInPlace(_ target: Target, app: NSRunningApplication, frontmost: Bool,
                              evaluation: FocusFollowsMouseEvaluation, current: @escaping () -> Bool) {
        let activation = WindowActivator.supersedePendingActivations(for: target.processID)
        SpaceWindowBridge.focusWithoutRaise(
            target.windowID, ownerPID: target.processID,
            replacing: frontmost ? target.focusedWindowID : nil,
            while: { current() && WindowActivator.isCurrentActivation(activation) },
            canFocus: { [weak self] id in
                guard let self, self.isRunning, self.nothingIsHeldDown,
                      WindowActivator.isCurrentActivation(activation),
                      !app.isTerminated, !app.isHidden, AXIsProcessTrusted() else { return false }
                let defaults = UserDefaults.standard
                return defaults.bool(forKey: DefaultsKey.focusFollowsMouseEnabled)
                    && !defaults.bool(forKey: DefaultsKey.focusFollowsMouseRaise)
                    && SpaceWindowBridge.isWindowOrderedIn(id) != false
                    && !SpaceWindowBridge.isParkedOnHiddenSpace(id)
            },
            completion: { [weak self] success in self?.finishEvaluation(evaluation, succeeded: success) })
    }

    /// AppKit resolves the window that would receive a click, skipping
    /// input-transparent overlays. Keep this on the main thread; the worker
    /// receives just the ID and never needs a system-wide Accessibility query.
    static func receivingWindow(at axPoint: CGPoint) -> CGWindowID? {
        WindowServerSupport.receivingWindow(at: axPoint)
    }

    private func focusFromDesktop(_ desktop: DesktopFocus, target: Target, context: DesktopContext,
                                  evaluation: FocusFollowsMouseEvaluation, isCurrent: @escaping () -> Bool) {
        guard acceptsDesktopFocus(context) else {
            finishEvaluation(evaluation, succeeded: false)
            return
        }

        let activation = WindowActivator.supersedePendingActivations(for: target.processID)
        func canFocus(_ id: CGWindowID) -> Bool {
            guard acceptsDesktopFocus(context), WindowActivator.isCurrentActivation(activation) else { return false }
            // The worker verifies the desktop by its visible surface. Its
            // ordering can change as a result of our own focus-loss record.
            if id != desktop.id, SpaceWindowBridge.isWindowOrderedIn(id) == false { return false }
            return !SpaceWindowBridge.isParkedOnHiddenSpace(id)
        }

        guard context.raise else {
            SpaceWindowBridge.focusWithoutRaise(
                target.windowID, ownerPID: target.processID, replacing: desktop.id,
                readDesktopFocus: desktop.readAfterLoss, while: isCurrent, canFocus: canFocus,
                completion: { [weak self] success in self?.finishEvaluation(evaluation, succeeded: success) })
            return
        }

        // Revalidate on main between the worker's last read and the AX action.
        // Never ask the switcher to restore a window or visit another Space.
        queryQueue.async {
            func raiseIfVerified() -> Bool {
                let check = desktop.verify(afterLoss: false)
                guard check.focused, check.listed,
                      DispatchQueue.main.sync(execute: { isCurrent() && canFocus(target.windowID) })
                else { return false }
                return AXUIElementPerformAction(desktop.target, kAXRaiseAction as CFString) == .success
            }
            let success = raiseIfVerified()
            DispatchQueue.main.async { self.finishEvaluation(evaluation, succeeded: success) }
        }
    }

    private func acceptsDesktopFocus(_ context: DesktopContext) -> Bool {
        guard isRunning, nothingIsHeldDown, !context.finder.isTerminated, !context.finder.isHidden,
              SessionActivity.shared.isActive, AppFeature.focusFollowsMouse.isAvailable,
              UserDefaults.standard.bool(forKey: DefaultsKey.focusFollowsMouseEnabled),
              AXIsProcessTrusted() else { return false }
        return DesktopContext.current(generation: sessionGeneration) == context
    }

    /// Finder exposes its desktop as a scroll area without a window ID.
    /// Keep both focused elements for this handoff only. All AX reads and
    /// on-screen list copies run on the query queue.
    private struct DesktopFocus {
        let id: CGWindowID
        let pid: pid_t
        let point: CGPoint
        let app: AXUIElement
        let target: AXUIElement
        let scrollArea: AXUIElement
        let group: AXUIElement
        let initialWindows: NSSet
        let queue: DispatchQueue

        static func windowID(at point: CGPoint, ownerPID: pid_t) -> CGWindowID? {
            guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]] else { return nil }
            return FocusFollowsMouseSupport.desktopWindow(in: windows, at: point, ownerPID: ownerPID)
        }

        static func windows(in app: AXUIElement) -> [AXUIElement]? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success
            else { return nil }
            return value as? [AXUIElement]
        }

        func readAfterLoss(_ reply: @escaping (Bool, Bool) -> Void) {
            queue.async {
                let verified = verify(afterLoss: true)
                DispatchQueue.main.async { reply(verified.focused, verified.listed) }
            }
        }

        func verify(afterLoss: Bool) -> (focused: Bool, listed: Bool) {
            let lost = (false, false)
            guard AXIsProcessTrusted(), Self.windowID(at: point, ownerPID: pid) == id else { return lost }

            func read(_ element: AXUIElement, _ key: CFString) -> (AXError, CFTypeRef?) {
                var value: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(element, key, &value)
                return (status, value)
            }

            let (status, window) = read(app, kAXFocusedWindowAttribute as CFString)
            let role: String?
            switch status {
            case .success:
                guard let window, CFEqual(window, scrollArea) else { return lost }
                let (result, value) = read(scrollArea, kAXRoleAttribute as CFString)
                guard result == .success else { return lost }
                role = value as? String
            case .noValue where afterLoss: role = nil
            default: return lost
            }

            let (result, element) = read(app, kAXFocusedUIElementAttribute as CFString)
            let sameGroup = result == .success && element.map { CFEqual($0, group) } == true
            guard FocusFollowsMouseSupport.desktopKeepsFocus(status, role: role, sameGroup: sameGroup),
                  let windows = Self.windows(in: app) else { return lost }

            // A new window invalidates the handoff even if we already saw the target.
            var listed = false
            for candidate in windows {
                guard initialWindows.contains(candidate) else { return lost }
                if CFEqual(candidate, target) { listed = true }
            }
            return (true, listed)
        }
    }

    private func target(at point: CGPoint, processID: pid_t, frontmostFinder: Bool) -> Target? {
        guard processID > 0, processID != ProcessInfo.processInfo.processIdentifier else { return nil }
        // An app-scoped hit test cannot enter our tree if window stacking
        // changes after the ownership lookup. Never fall back to a global query.
        let application = AXUIElementCreateApplication(processID)
        if frontmostFinder, AXUIElementSetMessagingTimeout(application, 0.25) != .success { return nil }
        var rawElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &rawElement) == .success,
              let rawElement
        else { return nil }
        AXUIElementSetMessagingTimeout(rawElement, 0.25)
        guard let window = topLevelWindow(from: rawElement) else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.25)
        var windowProcessID: pid_t = 0
        guard AXUIElementGetPid(window, &windowProcessID) == .success,
              windowProcessID == processID,
              stringAttribute(window, kAXRoleAttribute as String) == (kAXWindowRole as String),
              let windowID = AXWindowResolver.windowID(for: window)
        else { return nil }

        let focusedWindowID: CGWindowID?
        if frontmostFinder {
            // Resolve the ID and role from the same successful AXFocusedWindow
            // read. A second read could belong to a different window.
            func ownedElement(_ attribute: String) -> AXUIElement? {
                var owner: pid_t = 0
                guard let element = elementAttribute(application, attribute),
                      AXUIElementGetPid(element, &owner) == .success, owner == processID,
                      AXUIElementSetMessagingTimeout(element, 0.25) == .success else { return nil }
                return element
            }
            guard let focused = ownedElement(kAXFocusedWindowAttribute as String) else { return nil }
            focusedWindowID = AXWindowResolver.windowID(for: focused)
            if focusedWindowID == nil {
                guard FocusFollowsMouseSupport.focusedWindowIsDesktop(
                        .success, role: stringAttribute(focused, kAXRoleAttribute as String)),
                      stringAttribute(window, kAXSubroleAttribute as String) == kAXStandardWindowSubrole as String,
                      let group = ownedElement(kAXFocusedUIElementAttribute as String),
                      stringAttribute(group, kAXRoleAttribute as String) == kAXGroupRole as String,
                      let windows = DesktopFocus.windows(in: application),
                      windows.contains(where: { CFEqual($0, window) }),
                      let id = DesktopFocus.windowID(at: point, ownerPID: processID), id != windowID
                else { return nil }
                let desktop = DesktopFocus(id: id, pid: processID, point: point, app: application,
                                           target: window, scrollArea: focused, group: group,
                                           initialWindows: NSSet(array: windows), queue: queryQueue)
                let verified = desktop.verify(afterLoss: false)
                guard verified.focused, verified.listed else { return nil }
                return Target(processID: processID, windowID: windowID, focusedWindowID: nil,
                              desktop: desktop, focusedWindowBlocksTarget: false, focusedWindowSharesRoot: false)
            }
        } else {
            focusedWindowID = WindowActivator.focusedWindowID(for: processID)
        }
        // Without a pid the resolver reads only what the app publishes and
        // never looks past it for a window the app left out.
        guard FocusFollowsMouseSupport.followsWindow(
            targetWindowID: windowID, focusedWindowID: focusedWindowID,
            appListsTarget: { AXWindowResolver.element(for: windowID, in: application) != nil })
        else { return nil }
        return Target(processID: processID,
                      windowID: windowID,
                      focusedWindowID: focusedWindowID,
                      desktop: nil,
                      focusedWindowBlocksTarget: focusedWindowID != nil && focusedWindowID != windowID
                          && focusedWindowBlocks(windowID, in: application),
                      focusedWindowSharesRoot: focusedWindowID.map {
                          $0 != windowID && Self.rootWindowID(of: $0) == Self.rootWindowID(of: windowID)
                      } ?? false)
    }

    /// Accessibility reports a child window as a window of its own, so the
    /// window server names the window it is attached to.
    private static func rootWindowID(of windowID: CGWindowID) -> CGWindowID {
        FocusFollowsMouseSupport.rootWindowID(of: windowID,
                                              parentWindowID: SpaceWindowBridge.parentWindowID(of:))
    }

    /// A sheet holds focus for the window it is attached to, and an app-modal
    /// window for every window of its app. Accessibility hit tests land on
    /// the window behind the sheet, so the two look like different windows.
    private func focusedWindowBlocks(_ windowID: CGWindowID, in application: AXUIElement) -> Bool {
        // Every AX reference we follow needs its own timeout, including the
        // last parent whose modal state may apply to the entire app.
        func relatedWindow(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
            guard let window = elementAttribute(element, attribute) else { return nil }
            AXUIElementSetMessagingTimeout(window, 0.25)
            return window
        }

        guard var window = relatedWindow(application, kAXFocusedWindowAttribute as String) else { return false }
        var remainingParents = 4
        while remainingParents > 0 && stringAttribute(window, kAXRoleAttribute as String) == kAXSheetRole as String {
            guard let owner = relatedWindow(window, kAXParentAttribute as String) else { return false }
            if AXWindowResolver.windowID(for: owner) == windowID { return true }
            window = owner
            remainingParents -= 1
        }

        var modal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXModalAttribute as CFString, &modal) == .success
        else { return false }
        return modal as? Bool == true
    }

    private func topLevelWindow(from element: AXUIElement) -> AXUIElement? {
        if stringAttribute(element, kAXRoleAttribute as String) == (kAXWindowRole as String) {
            return element
        }
        return elementAttribute(element, kAXWindowAttribute as String)
    }

    private func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func savedDelay() -> Int {
        FocusFollowsMouseSupport.sanitizedDelay(
            UserDefaults.standard.integer(forKey: DefaultsKey.focusFollowsMouseDelay))
    }

    private struct Target {
        let processID: pid_t
        let windowID: CGWindowID
        let focusedWindowID: CGWindowID?
        let desktop: DesktopFocus?
        let focusedWindowBlocksTarget: Bool
        let focusedWindowSharesRoot: Bool
    }
}
