// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit

/// Takes a switcher or dock-preview selection to a window that lives on a
/// Space the user is not looking at (issue #339). The hop runs in stages, each
/// verified against the window server and escalating only when the previous
/// stage did not make the window's Space visible:
///
///  1. Accessibility is asked to raise the exact window, including windows an
///     app omits from its published list, and the app is activated cooperatively.
///     A successful raise or an app with no visible window gets time to travel
///     natively. Otherwise the window server fronts the target before stepping.
///  2. If the Space still is not visible, the user's own "move a space"
///     shortcut is replayed (key and modifiers read from the system, honoring
///     remaps; skipped entirely when the user disabled it), one step at a
///     time, checking after each press that the Space actually changed.
///  3. Once the window's Space is visible, Accessibility can finally see the
///     window and the regular focus pass raises it.
///
/// Waiting is done by watching the window server, never by sleeping a fixed
/// amount. The new Space is only reported once its animation finishes, so a
/// single check at a chosen moment either fires before the arrival or costs
/// more time than the switch actually took.
///
/// Every stage degrades to plain app activation, which is what happened before
/// these windows were listed at all. The object only exists for the couple of
/// seconds an activation takes and cancels itself when a newer activation
/// starts.
final class SpaceHop {
    private static var current: SpaceHop?

    /// How often the window server is asked whether the Space arrived, and how
    /// long a single switch is given before the hop escalates or gives up. The
    /// switch animation is reported after roughly half a second, so the window
    /// leaves room for a slower machine without ever pressing again mid flight.
    private static let arrivalPollInterval: TimeInterval = 0.05
    private static let arrivalTimeout: TimeInterval = 1.2

    /// Hands the activation over to a hop when the selected window sits on a
    /// hidden Space. Returns false when the regular activation path should
    /// proceed.
    static func beginIfNeeded(windowID: CGWindowID,
                              appPID: pid_t,
                              windowOwnerPID: pid_t,
                              sourcePID: pid_t?,
                              app: NSRunningApplication) -> Bool {
        guard let snapshot = SpaceWindowBridge.topology(),
              SpaceWindowBridge.isParkedOnHiddenSpace(windowID, visibleSpaces: snapshot.visibleSpaces)
        else { return false }
        cancelPending()
        // The app's windows before anything moves: a window it opens during the
        // hop is the user's, and the arrival pulses must leave it in front.
        let focusState = SwitcherWindowFocusRetryState(
            targetWindowID: windowID,
            targetStartedMinimized: false,
            targetWasObservedRestored: true,
            knownWindowIDs: WindowActivator.focusSnapshot(ownerPID: windowOwnerPID))
        let hop = SpaceHop(windowID: windowID, appPID: appPID, windowOwnerPID: windowOwnerPID,
                           sourcePID: sourcePID, focusState: focusState, app: app)
        current = hop
        hop.start()
        return true
    }

    static func cancelPending() {
        current?.restoreCursorIfNeeded()
        current?.cancelled = true
        current?.writeGuard?.invalidate()
        current = nil
    }

    private let windowID: CGWindowID
    private let appPID: pid_t
    private let windowOwnerPID: pid_t
    private let sourcePID: pid_t?
    private let focusState: SwitcherWindowFocusRetryState
    private let app: NSRunningApplication
    private var cancelled = false
    private var writeGuard: SwitcherActivationWriteGuard?
    private var arrowPressesLeft = SpaceHopSupport.maximumArrowSteps
    private var originalCursorLocation: CGPoint?
    private var warpedCursorLocation: CGPoint?

    private init(windowID: CGWindowID, appPID: pid_t, windowOwnerPID: pid_t,
                 sourcePID: pid_t?, focusState: SwitcherWindowFocusRetryState,
                 app: NSRunningApplication) {
        self.windowID = windowID
        self.appPID = appPID
        self.windowOwnerPID = windowOwnerPID
        self.sourcePID = sourcePID
        self.focusState = focusState
        self.app = app
    }

    private func start() {
        if app.isHidden { app.unhide() }
        // Snapshot before raising: the target may already become visible while
        // Accessibility is processing the request.
        let present = appHasWindowOnVisibleSpace()
        let raised = WindowActivator.raiseWindowOnHiddenSpace(windowID: windowID, pid: windowOwnerPID)
        let stage = SpaceHopSupport.firstStage(appHasWindowOnVisibleSpace: present,
                                               directRaiseSucceeded: raised)
        let options: NSApplication.ActivationOptions
        switch stage {
        case .moveASpace:
            SpaceWindowBridge.frontWindow(windowID, ownerPID: windowOwnerPID)
            options = []
        case .waitForActivationTravel:
            // Raising siblings here could redirect an acknowledged raise.
            options = present || raised ? [] : [.activateAllWindows]
        }

        ActivationHandoff.yield(to: app)
        if !app.activate(from: NSRunningApplication.current, options: options) {
            app.activate(options: options)
        }
        guard stage == .waitForActivationTravel else { return stepWithSpaceShortcut() }
        waitForTravel(from: SpaceWindowBridge.topology()?.visibleSpaces ?? []) { outcome in
            switch outcome {
            case .arrived: self.focusOnArrival()
            case .stalled, .landedShort: self.stepWithSpaceShortcut()
            }
        }
    }

    /// How a travel attempt ended.
    private enum TravelOutcome {
        /// The window's Space is the one showing now.
        case arrived
        /// Another Space came up, so the attempt worked but landed short.
        case landedShort
        /// Nothing moved in the time a switch takes.
        case stalled
    }

    /// Watches the window server after a travel attempt. The new Space is only
    /// reported once its animation ends, so this waits for the outcome instead
    /// of guessing how long that takes.
    private func waitForTravel(from visibleBefore: Set<UInt64>,
                                deadline: DispatchTime? = nil,
                                then completion: @escaping (TravelOutcome) -> Void) {
        let limit = deadline ?? .now() + Self.arrivalTimeout
        func poll() {
            guard !cancelled else { return }
            guard let visible = SpaceWindowBridge.topology()?.visibleSpaces else {
                return completion(.stalled)
            }
            guard SpaceWindowBridge.isParkedOnHiddenSpace(windowID, visibleSpaces: visible) else {
                return completion(.arrived)
            }
            guard visible == visibleBefore else { return completion(.landedShort) }
            guard DispatchTime.now() < limit else { return completion(.stalled) }
            schedule(after: Self.arrivalPollInterval, poll)
        }
        schedule(after: Self.arrivalPollInterval, poll)
    }

    /// The hop is over (arrived, gave up or was replaced); drop the keep-alive.
    private func finish() {
        restoreCursorIfNeeded()
        if SpaceHop.current === self { SpaceHop.current = nil }
    }

    private func restoreCursorIfNeeded() {
        guard let original = originalCursorLocation,
              let warped = warpedCursorLocation else { return }
        originalCursorLocation = nil
        warpedCursorLocation = nil
        if let current = CGEvent(source: nil)?.location,
           abs(current.x - warped.x) < 2 && abs(current.y - warped.y) < 2 {
            CGWarpMouseCursorPosition(original)
        }
    }

    /// One press of the user's "move a space" shortcut toward the target,
    /// re-deciding the direction from a fresh topology every step and stopping
    /// the moment a press changes nothing (shortcut intercepted, edge of the
    /// row, topology changed under us).
    private func stepWithSpaceShortcut() {
        guard !cancelled else { return }
        guard !windowSpaceIsVisible() else { return focusOnArrival() }
        guard arrowPressesLeft > 0 else { return finish() }
        arrowPressesLeft -= 1

        guard let map = SpaceWindowBridge.topology(),
              let target = SpaceWindowBridge.spaces(of: windowID).first,
              let distance = SpaceHopSupport.arrowSteps(
                orderedSpacesPerDisplay: map.orderedSpacesPerDisplay,
                visibleSpaces: map.visibleSpaces, target: target),
              let binding = SpaceWindowBridge.spaceShortcut(distance < 0 ? .left : .right)
        else {
            // Unavailable route or disabled shortcut. Try the AX pulses.
            return focusOnArrival()
        }

        func positionPointer() {
            guard map.displays.count > 1,
                  let id = map.displays.first(where: { $0.spaces.contains(target) })?.displayID else { return }
            let bounds = CGDisplayBounds(id)
            let pointer = NSEvent.mouseLocation
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id
            }), !NSMouseInRect(pointer, screen.frame, false) else { return }

            // Keep the original Quartz position across intermediate hops.
            let centre = CGPoint(x: bounds.midX, y: bounds.midY)
            originalCursorLocation = originalCursorLocation ?? CGEvent(source: nil)?.location
            warpedCursorLocation = centre
            CGWarpMouseCursorPosition(centre)
        }

        positionPointer()
        let previous = map.visibleSpaces
        SpaceWindowBridge.pressSpaceShortcut(binding)
        waitForTravel(from: previous) { outcome in
            // Only evidence of motion warrants another shortcut.
            switch outcome {
            case .arrived: self.focusOnArrival()
            case .stalled: self.finish()
            case .landedShort: self.stepWithSpaceShortcut()
            }
        }
    }

    /// Accessibility starts describing the window shortly after its Space
    /// becomes visible; a couple of pulses cover the settling time. Only the
    /// first one raises unconditionally; the others retry unless the target's
    /// Space is visible and it is the focused window of the process that owns it, with that process in front.
    private func focusOnArrival() {
        let writeGuard = self.writeGuard ?? SwitcherActivationWriteGuard()
        self.writeGuard = writeGuard
        for (index, delay) in [0.15, 0.45, 0.9].enumerated() {
            schedule(after: delay) {
                guard !self.cancelled, writeGuard.isActive, !self.app.isTerminated else { return }
                guard SpaceHopSupport.arrivalPulseShouldFocus(
                    isFirstPulse: index == 0,
                    targetSpaceIsVisible: self.windowSpaceIsVisible(),
                    targetWindowID: self.windowID,
                    windowOwnerPID: self.windowOwnerPID,
                    frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                    focusedWindowID: WindowActivator.focusedWindowID(for: self.windowOwnerPID))
                else {
                    return
                }
                WindowActivator.focusAfterSpaceHop(windowID: self.windowID,
                                                   appPID: self.appPID,
                                                   windowOwnerPID: self.windowOwnerPID,
                                                   sourcePID: self.sourcePID,
                                                   state: self.focusState,
                                                   writeGuard: writeGuard)
            }
        }
        schedule(after: 1.0) { self.finish() }
    }

    /// Whether some visible Space now contains the target window.
    private func windowSpaceIsVisible() -> Bool {
        !SpaceWindowBridge.isParkedOnHiddenSpace(windowID)
    }

    /// An on-screen window (layer 0, visible) means the app is present on a
    /// visible Space, so activating it will not travel anywhere by itself.
    private func appHasWindowOnVisibleSpace() -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { info in
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID == appPID || ownerPID == windowOwnerPID,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0
            else { return false }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            return alpha > 0
        }
    }

    private func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
