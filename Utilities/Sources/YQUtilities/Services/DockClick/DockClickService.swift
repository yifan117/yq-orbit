// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separate Dock press decisions, action dispatch and bounded menu inspection.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

/// Adds optional actions when the active app's Dock icon is clicked: minimize
/// its windows, hide the app, or cycle its windows. The Dock's native behavior
/// remains untouched for every other click. Requires Accessibility.
final class DockClickService {
    static let shared = DockClickService()

    private struct ActionRecord {
        let kind: DockClickAction
        let time: CFAbsoluteTime
        /// The windows the action targeted, so a follow-up toggle can undo
        /// exactly them even while the AX state is still settling.
        let targets: [AXUIElement]
    }

    /// A click decided on mouse down, waiting for its mouse up. Acting on the
    /// down used to swallow the very event the Dock needs to start an icon
    /// drag, so the icon of any app the click would act on could never be
    /// reordered (reported with Terminal and Activity Monitor). The action
    /// now commits on a clean mouse up, and movement past the slop replays
    /// the down so the press turns back into a native Dock drag.
    private struct PendingClick {
        let pid: pid_t
        let app: NSRunningApplication
        let origin: CGPoint
        let action: DockClickAction
        let unminimized: [AXUIElement]
        let minimized: [AXUIElement]
        let priorRecord: ActionRecord?
    }

    private struct WindowInventory {
        var unminimized: [AXUIElement] = []
        var minimized: [AXUIElement] = []
        var hasFullscreen = false

        var isEmpty: Bool { unminimized.isEmpty && minimized.isEmpty }
    }

    private struct ClickOptions {
        let cycle: Bool
        let minimize: Bool
        let hide: Bool

        static var current: Self {
            let defaults = UserDefaults.standard
            return Self(cycle: defaults.bool(forKey: DefaultsKey.dockClickCycleWindows),
                        minimize: defaults.bool(forKey: DefaultsKey.dockClickMinimize),
                        hide: defaults.bool(forKey: DefaultsKey.dockClickHide))
        }

        // Reads are synchronous inside the event tap. Only request a window
        // list, z-order or slow retry on paths that actually consume it.
        func resolve(frontmost: Bool, toggle: DockClickAction?,
                     readWindows: (Float) -> WindowInventory,
                     hasVisibleWindows: () -> Bool,
                     countCandidates: ([AXUIElement]) -> Int,
                     ownsBatch: ([AXUIElement]) -> Bool) -> (DockClickAction, WindowInventory) {
            if let toggle { return (toggle, readWindows(0.35)) }

            if hide && !cycle {
                guard frontmost else { return (.passThrough, WindowInventory()) }
                if hasVisibleWindows() { return (.hide, WindowInventory()) }
            }

            var inventory = readWindows(0.35)
            let needsRetry = inventory.isEmpty && hasVisibleWindows()
            if needsRetry { inventory = readWindows(0.7) }

            let canCycle = cycle && frontmost && !inventory.hasFullscreen
            let count = canCycle ? countCandidates(inventory.unminimized) : 0
            let visible = DockClickSupport.effectiveHasUnminimized(
                unminimizedCount: inventory.unminimized.count, minimizedCount: inventory.minimized.count,
                windowServerSeesWindows: needsRetry)
            let choice = DockClickSupport.action(
                appIsFrontmost: frontmost, hasUnminimizedWindows: visible,
                hasMinimizedWindows: !inventory.minimized.isEmpty, hasFullscreenWindows: inventory.hasFullscreen,
                hasModifiers: false, minimizeEnabled: minimize, hideEnabled: hide,
                cycleWindowsEnabled: cycle, cycleCandidateCount: count,
                ownsMinimize: ownsBatch(inventory.minimized))
            return (choice, inventory)
        }
    }

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var dockPIDCache: pid_t?
    private var pendingClick: PendingClick?
    /// Last handled click per app: follow-up clicks toggle from this record
    /// instead of re-deriving from ambiguous mid-animation AX state. The tap
    /// runs on the main run loop, so both dictionaries are main-thread-only.
    private var lastAction: [pid_t: ActionRecord] = [:]
    /// Each app's windows front-to-back the instant before we minimized them.
    /// A restore cannot recover this later — minimized windows are off screen
    /// and carry no z-order — and it is what tells the restore which window to
    /// bring back last (issue #357). Kept OUTSIDE `lastAction` on purpose:
    /// that dictionary is pruned to `toggleIntentWindow`, and a user who
    /// watches the animation finish before clicking again (well over 1.5 s,
    /// the ordinary case) would otherwise never get the captured order. Held
    /// until the matching restore consumes it, so any later click still
    /// rebuilds the stacking the user last saw.
    private var minimizeZOrder: [pid_t: [CGWindowID]] = [:]

    /// Marks the replayed mouse down so the tap lets its own event through
    /// (same magic the snippets tap uses for its synthetic events).
    private static let syntheticEventMarker: Int64 = 0x564F5253
    private var pendingSweeps: [pid_t: DispatchWorkItem] = [:]

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    func syncWithPreferences() {
        let options = ClickOptions.current
        if SessionActivitySupport.tapShouldRun(
            featureWanted: AppFeature.dockClick.isAvailable && (options.minimize || options.hide || options.cycle),
            accessibilityGranted: AXIsProcessTrusted(),
            sessionIsActive: SessionActivity.shared.isActive) {
            start()
        } else {
            stop()
        }
    }

    /// Force-stops the tap regardless of the preference. Used before the app
    /// resets its own permissions, so a revoked Accessibility grant can never
    /// leave a live tap behind.
    func suspend() { stop() }

    private func start() {
        guard tap == nil else { return }
        guard let tap = MainHandledTap.create(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
                | CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
                | CGEventMask(1 << CGEventType.leftMouseUp.rawValue),
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<DockClickService>.fromOpaque(userInfo).takeUnretainedValue()
                return service.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        MainHandledTap.retire(tap, source: runLoopSource)
        tap = nil
        runLoopSource = nil
        for (_, sweep) in pendingSweeps { sweep.cancel() }
        pendingSweeps = [:]
        lastAction = [:]
        minimizeZOrder = [:]
        pendingClick = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
            return Unmanaged.passUnretained(event)
        }
        // The replayed down of a press that became a drag: the Dock must
        // receive it untouched.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMarker {
            return Unmanaged.passUnretained(event)
        }
        switch type {
        case .leftMouseDragged:
            return handleDragged(event)
        case .leftMouseUp:
            return handleUp(event)
        case .leftMouseDown:
            // Never let an up lost to a tap timeout leak into another press.
            pendingClick = nil
            let point = event.location
            let shortcuts: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            guard event.flags.intersection(shortcuts).isEmpty, let app = clickTarget(at: point) else {
                return Unmanaged.passUnretained(event)
            }
            return preparePress(on: app, at: point) ? nil : Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func clickTarget(at point: CGPoint) -> NSRunningApplication? {
        // AX can report parked icons on a display without a Dock. First
        // confirm ownership of the visible strip, allowing preview cards
        // and the app's native modifier shortcuts to own their clicks.
        guard Self.insideDockStrip(point), !DockPreviewService.shared.panelCovers(axPoint: point),
              AXIsProcessTrusted(), let dockPID = dockProcessID() else { return nil }
        let ownsPoint = DockClickSupport.dockOwnsPoint(
            point, windows: WindowServerSupport.onScreenWindows(), dockProcessID: dockPID,
            dockLayer: Int(CGWindowLevelForKey(.dockWindow)), ownProcessID: getpid()
        ) {
            var hit: AXUIElement?
            var owner: pid_t = 0
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x),
                                                   Float(point.y), &hit) == .success,
                  let hit, AXUIElementGetPid(hit, &owner) == .success else { return nil }
            return owner
        }
        guard ownsPoint, let app = dockApplication(at: point),
              app.processIdentifier != getpid(), !DockClickSupport.isOwnBundleIdentifier(app.bundleIdentifier)
        else { return nil }
        return app
    }

    /// True consumes the down. A debounced press consumes it without
    /// arming any action. Other handled presses wait for a clean release.
    private func preparePress(on app: NSRunningApplication, at point: CGPoint) -> Bool {
        let pid = app.processIdentifier
        let now = CFAbsoluteTimeGetCurrent()
        lastAction = lastAction.filter { now - $0.value.time < DockClickSupport.toggleIntentWindow }
        let record = lastAction[pid]
        let decision = DockClickSupport.repeatDecision(lastAction: record?.kind,
                                                       elapsed: record.map { now - $0.time })
        let toggle: DockClickAction?
        switch decision {
        case .swallow: return true
        case .toggle(let opposite): toggle = opposite
        case .deriveFromState: toggle = nil
        }

        let options = ClickOptions.current
        let frontmost = !app.isHidden && (app.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid)
        let (action, inventory) = options.resolve(
            frontmost: frontmost, toggle: toggle,
            readWindows: { Self.standardWindows(pid: pid, timeout: $0) },
            hasVisibleWindows: { Self.windowServerHasStandardWindows(pid: pid) },
            countCandidates: { Self.cycleCandidates(pid: pid, windows: $0).count },
            ownsBatch: { ownsMinimize(pid: pid, minimized: $0) })
        guard action != .passThrough else { return false }
        pendingClick = PendingClick(pid: pid, app: app, origin: point, action: action,
                                    unminimized: inventory.unminimized, minimized: inventory.minimized,
                                    priorRecord: record)
        return true
    }

    /// Movement while a click is pending: past the slop the press is a Dock
    /// icon drag, so the swallowed down is replayed (marked, letting it
    /// through) and the Dock takes over; jitter below the slop stays part of
    /// the pending click.
    private func handleDragged(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard let pending = pendingClick else { return Unmanaged.passUnretained(event) }
        let point = event.location
        if DockClickSupport.isDragMovement(from: pending.origin, to: point) {
            pendingClick = nil
            guard let down = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                                     mouseType: .leftMouseDown,
                                     mouseCursorPosition: point,
                                     mouseButton: .left) else { return nil }
            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
            down.post(tap: .cghidEventTap)
        }
        return nil
    }

    /// A clean release commits the pending action; the up is swallowed like
    /// the down was, so the Dock never sees half a click.
    private func handleUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard let pending = pendingClick else { return Unmanaged.passUnretained(event) }
        pendingClick = nil
        commit(pending)
        return nil
    }

    /// Applies a decided click. A Dock Preview panel keeps a pre-click idea
    /// of which windows are minimized, and a swallowed click never reaches
    /// its listen-only tap, so it is told directly.
    private func commit(_ pending: PendingClick) {
        let pid = pending.pid
        let now = CFAbsoluteTimeGetCurrent()
        let targets: [AXUIElement]
        switch pending.action {
        case .passThrough: return
        case .cycleWindows, .hide:
            targets = []
        case .minimize:
            targets = pending.unminimized
        case .restore:
            // AX may still list part of the previous batch as visible.
            let batch = pending.priorRecord
            let previous = batch?.kind == .minimize ? batch?.targets ?? [] : []
            targets = previous + pending.minimized
        }
        lastAction[pid] = ActionRecord(kind: pending.action, time: now, targets: targets)

        // Restore must disarm the opposite sweep immediately, before its
        // background work starts. Its notification is queued after that work.
        if pending.action == .restore {
            let stacking = minimizeZOrder.removeValue(forKey: pid) ?? []
            cancelSweep(pid: pid)
            restoreBackToFront(targets, pid: pid, frontToBack: stacking, actionTime: now)
        } else if pending.action == .minimize {
            captureStacking(pid: pid)
        }

        DispatchQueue.main.async { [weak self] in
            DockPreviewService.shared.dockClickWasHandled()
            switch pending.action {
            case .hide: _ = pending.app.hide()
            case .cycleWindows: Self.cycleWindows(pid: pid, windows: pending.unminimized)
            case .minimize: self?.postMinimizeAll(pid: pid, fallbackWindows: targets, actionTime: now)
            case .restore, .passThrough: break
            }
        }
        if pending.action == .minimize {
            scheduleSweep(pid: pid, targets: targets, minimized: true, delay: DockClickSupport.minimizeSweepDelay)
        }
    }

    private func captureStacking(pid: pid_t) {
        minimizeZOrder[pid] = Self.onScreenWindowIDs(pid: pid)
        guard minimizeZOrder.count > 32 else { return }
        minimizeZOrder = minimizeZOrder.filter { NSRunningApplication(processIdentifier: $0.key) != nil }
    }

    // MARK: - Settling sweep

    /// Re-asserts the action once the animation settles: windows the batched
    /// Minimize All left behind (apps without the standard binding) get
    /// minimized individually, and a restore that clicked in while minimizes
    /// were still in flight re-opens the stragglers. Only the windows captured
    /// at click time are swept — re-querying at fire time would grab windows
    /// the user changed in the meantime — and each new action for the same app
    /// cancels the previous sweep, so exactly one direction wins.
    private func scheduleSweep(pid: pid_t,
                               targets: [AXUIElement],
                               minimized: Bool,
                               delay: TimeInterval,
                               refocus: AXUIElement? = nil) {
        cancelSweep(pid: pid)
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSweeps.removeValue(forKey: pid)
            // Read before hopping off the main thread: whether the app kept
            // the front seat decides if a swept straggler may take focus.
            let appIsFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            let value: CFBoolean = minimized ? kCFBooleanTrue : kCFBooleanFalse
            DispatchQueue.global(qos: .userInteractive).async {
                // != also sweeps windows whose state cannot be read (nil):
                // setting an already-correct state is a no-op, while skipping
                // an unreadable one leaves Java app windows behind (#200).
                var sweptRestoreStraggler = false
                for window in targets where Self.isMinimized(window) != minimized {
                    AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, value)
                    sweptRestoreStraggler = !minimized
                }
                // A straggler the sweep re-opened animates in on top of the
                // window the restore pinned focus to, splitting stacking and
                // focus again (issue #357) — re-pin, but only while the app is
                // still frontmost, so a user who moved elsewhere during the
                // settle delay is never yanked back. `refocus` is nil when the
                // restore could not name a front window; correcting toward a
                // guess would be the same mistake, so the stacking is left
                // alone.
                guard sweptRestoreStraggler, appIsFrontmost,
                      let front = refocus, Self.isMinimized(front) == false else { return }
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.35)
                AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, front)
                AXUIElementPerformAction(front, kAXRaiseAction as CFString)
            }
        }
        pendingSweeps[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Disarms the app's pending sweep and drops it, so a cancelled work item
    /// stops holding on to the window elements it captured.
    private func cancelSweep(pid: pid_t) {
        pendingSweeps.removeValue(forKey: pid)?.cancel()
    }

    private enum MinimizeMenuOutcome {
        /// A menu action ran: the app is animating its own batch.
        case performed
        /// Nothing ran and the synthetic shortcut is unsafe (conflicting or
        /// disabled item); only per-window sets may proceed.
        case shortcutUnsafe
        /// The menu hierarchy exposed no usable action; the shortcut is a
        /// safe last resort alongside the per-window sets.
        case unavailable
    }

    private func postMinimizeAll(pid: pid_t, fallbackWindows: [AXUIElement], actionTime: CFAbsoluteTime) {
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            // Pressing the app's own Minimize All menu item beats synthesizing
            // ⌥⌘M: it targets the right app even if focus shifts, skips every
            // event tap in between, and is layout-independent (kVK_ANSI_M is a
            // physical key — on AZERTY it doesn't type an M at all).
            switch Self.handleMinimizeMenu(pid: pid) {
            case .performed:
                // A short beat later, windows an untruthful or plain-Minimize
                // action left up get the per-window set after all. The menu
                // walk above can take longer than the whole toggle gap, so
                // this has to re-check that the minimize is still the app's
                // current action: firing it blind would re-minimize a batch a
                // restore click had already brought back, with nothing left
                // to undo it.
                DispatchQueue.main.asyncAfter(deadline: .now() + DockClickSupport.minimizeMenuVerifyDelay) {
                    guard let self, self.lastAction[pid]?.time == actionTime else { return }
                    DispatchQueue.global(qos: .userInteractive).async {
                        for window in fallbackWindows where Self.isMinimized(window) != true {
                            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString,
                                                         kCFBooleanTrue)
                        }
                    }
                }
            case .shortcutUnsafe:
                Self.setMinimized(true, windows: fallbackWindows)
            case .unavailable:
                Self.setMinimized(true, windows: fallbackWindows)
                DispatchQueue.main.async {
                    Self.postMinimizeAllShortcut()
                }
            }
        }
    }

    /// A partial menu scan cannot rule out a conflicting shortcut. Track
    /// unsafe fallback separately from the two explicit AX actions.
    private struct MinimizeMenu {
        var remaining = 600
        private var batch: AXUIElement?
        private var single: AXUIElement?
        private var unsafe = false

        mutating func inspect(_ item: AXUIElement, key: @autoclosure () -> String?,
                              flags: @autoclosure () -> Int?, identifier: @autoclosure () -> String?) -> Bool {
            guard remaining > 0 else {
                unsafe = true
                return false
            }
            remaining -= 1
            guard let command = key(), command.uppercased() == "M" else { return true }
            switch flags() {
            case 0:
                if single == nil { single = item }
            case 2:
                if DockClickSupport.isVerifiedMinimizeAll(commandCharacter: command, modifiers: 2,
                                                          identifier: identifier()) {
                    if batch == nil { batch = item }
                } else {
                    unsafe = true
                }
            default: break
            }
            return true
        }

        func perform(enabled: (AXUIElement) -> Bool, press: (AXUIElement) -> Bool) -> MinimizeMenuOutcome {
            if let batch {
                guard enabled(batch) else { return .shortcutUnsafe }
                if press(batch) { return .performed }
            }
            if let single, enabled(single), press(single) { return .performed }
            return unsafe ? .shortcutUnsafe : .unavailable
        }
    }

    private static func handleMinimizeMenu(pid: pid_t) -> MinimizeMenuOutcome {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        func children(_ node: AXUIElement) -> [AXUIElement] {
            DockAccessibility.elements(node, kAXChildrenAttribute as String) ?? []
        }
        guard let bar = DockAccessibility.element(app, kAXMenuBarAttribute as String) else { return .unavailable }

        var scan = MinimizeMenu()
        // Start at the Window end of the bar. Ignore submenus, and stop
        // before making any attribute reads beyond the item budget.
        walk: for entry in children(bar).reversed() {
            for menu in children(entry) {
                for item in children(menu) {
                    guard scan.inspect(item, key: DockAccessibility.text(item, "AXMenuItemCmdChar"),
                                       flags: DockAccessibility.integer(item, "AXMenuItemCmdModifiers"),
                                       identifier: DockAccessibility.text(item, kAXIdentifierAttribute as String))
                    else { break walk }
                }
            }
        }
        return scan.perform(
            enabled: { DockAccessibility.boolean($0, kAXEnabledAttribute as String) != false },
            press: { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success })
    }

    private static func postMinimizeAllShortcut() {
        // The modifier KEYS must be pressed and released explicitly, mirroring
        // real typing. Posting only the M events with ⌘⌥ flags latches those
        // modifiers into the session's flag state — every later click becomes
        // a ⌘⌥-click system-wide until the user physically presses them.
        let source = CGEventSource(stateID: .hidSystemState)
        let sequence: [(key: Int, down: Bool, flags: CGEventFlags)] = [
            (kVK_Command, true, [.maskCommand]),
            (kVK_Option, true, [.maskCommand, .maskAlternate]),
            (kVK_ANSI_M, true, [.maskCommand, .maskAlternate]),
            (kVK_ANSI_M, false, [.maskCommand, .maskAlternate]),
            (kVK_Option, false, [.maskCommand]),
            (kVK_Command, false, []),
        ]
        for step in sequence {
            guard let event = CGEvent(keyboardEventSource: source,
                                      virtualKey: CGKeyCode(step.key),
                                      keyDown: step.down) else { continue }
            event.flags = step.flags
            event.post(tap: .cghidEventTap)
        }
    }

    private static func setMinimized(_ minimized: Bool, windows: [AXUIElement]) {
        let value: CFBoolean = minimized ? kCFBooleanTrue : kCFBooleanFalse
        for window in windows {
            DispatchQueue.global(qos: .userInteractive).async {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, value)
            }
        }
    }

    /// Whether the pending click may reclaim this app's minimized windows.
    ///
    /// The capture written at minimize time is the only claim this feature has
    /// on them. It survives until a restore consumes it, so a user who brought
    /// the windows back another way leaves it behind; a leftover is dropped
    /// here rather than carried, so the next click starts from the truth.
    private func ownsMinimize(pid: pid_t, minimized: [AXUIElement]) -> Bool {
        guard let captured = minimizeZOrder[pid] else { return false }
        let stillDown = Set(minimized.compactMap(AXWindowResolver.windowID))
        guard DockClickSupport.capturedMinimizeStillHolds(captured: captured,
                                                          stillMinimized: stillDown) else {
            minimizeZOrder.removeValue(forKey: pid)
            return false
        }
        return true
    }

    /// Brings a minimized batch back rearmost first, so the window that was
    /// frontmost when they went down is the last one to animate in and lands
    /// on top by itself. Nothing is raised or re-stacked afterwards: pulling
    /// the right window to the front after the fact is precisely the flick
    /// the user sees (issue #357), so the order has to be right instead.
    ///
    /// Each window is read back and retried once before moving on. The set is
    /// a fire-and-forget AX write, and a window whose write the app dropped
    /// while still settling its own minimize would otherwise come back later
    /// — out of order, on top of the window that should own the top slot.
    ///
    /// The app is activated only once the rear windows are up. Activating
    /// while everything is still minimized invites macOS to bring the app's
    /// main window back on its own, ahead of the batch, which buries the
    /// window the user actually wants at the bottom of the pile.
    private func restoreBackToFront(_ targets: [AXUIElement],
                                    pid: pid_t,
                                    frontToBack: [CGWindowID],
                                    actionTime: CFAbsoluteTime) {
        guard !targets.isEmpty else {
            // An AX-blind app (issue #200) reaches a restore with nothing to
            // restore: its windows never made it into either list. The click
            // was swallowed, so the Dock will not act either — bring the app
            // forward or the icon looks dead.
            Self.activate(pid: pid)
            return
        }
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.35)
            let ids = targets.map { AXWindowResolver.windowID(for: $0) }
            // Without a captured order (the app was minimized by other means)
            // the app's own main window is the best guess at where the user
            // left off.
            let preferredFront = frontToBack.isEmpty
                ? DockAccessibility.element(axApp, kAXMainWindowAttribute as String)
                    .flatMap(AXWindowResolver.windowID)
                : nil
            let sequence = DockClickSupport.restoreSequence(ids: ids,
                                                            frontToBack: frontToBack,
                                                            preferredFront: preferredFront)
            guard let frontSlot = sequence.last else {
                Self.activate(pid: pid)
                return
            }
            let ordered = sequence.map { targets[$0] }
            let available = Set(ids.compactMap { $0 })
            let known = frontToBack.first(where: available.contains) ?? preferredFront
            let front = targets[frontSlot]
            // Only force focus when the last restoration matches evidence
            // from the captured stack or the app's main window.
            let pinnedFront = known.flatMap { ids[frontSlot] == $0 ? front : nil }
            ordered.dropLast().forEach(Self.restore)
            Self.activate(pid: pid)
            Self.restore(front)
            if let pinnedFront {
                AXUIElementSetAttributeValue(axApp, kAXMainWindowAttribute as CFString, pinnedFront)
                AXUIElementSetAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, pinnedFront)
            }

            DispatchQueue.main.async {
                // Only the click that started this walk may schedule its
                // sweep: if another action for the app clicked in meanwhile,
                // its sweep owns the direction now.
                guard let self, self.lastAction[pid]?.time == actionTime else { return }
                self.scheduleSweep(pid: pid, targets: ordered, minimized: false,
                                   delay: DockClickSupport.restoreSweepDelay, refocus: pinnedFront)
            }
        }
    }

    /// Brings an app forward from whatever queue the caller is on.
    ///
    /// A bare `activate()` is not enough here. Since macOS 14 an app that is
    /// not itself frontmost cannot raise another one, and this tap swallowed
    /// the click precisely so the Dock would not act — so nobody else is going
    /// to. The restore then half-lands: unminimizing needs no activation
    /// rights, so the windows come back and are immediately stacked under
    /// whichever app is still active. Yielding this app's activation first is
    /// what makes the request cooperative, the same sequence the Switcher,
    /// Space hop and process list already use.
    ///
    /// Options stay empty on purpose: `restoreBackToFront` earns the batch's
    /// stacking one window at a time, and `.activateAllWindows` would re-raise
    /// the whole app over it — the flick issue #357 was about.
    private static func activate(pid: pid_t) {
        DispatchQueue.main.async {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
            ActivationHandoff.yield(to: app)
            if !app.activate(from: NSRunningApplication.current, options: []) {
                app.activate(options: [])
            }
        }
    }

    /// Unminimizes one window and confirms it took, retrying once. Blocking on
    /// the read keeps the batch in step: the next window must not start its
    /// animation until this one has actually begun its own.
    private static func restore(_ window: AXUIElement) {
        guard isMinimized(window) != false else { return }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        guard isMinimized(window) == true else { return }
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }

    /// Cycles through an app's windows on the current Space by raising the
    /// rearmost one to the front, mimicking ⌘` (Command-Tilde) behavior.
    ///
    /// The rearmost window comes from the WindowServer's real z-order, not the
    /// AX windows array: that array keeps the focused window first, so
    /// "advance from the focused one" degenerates into flipping between the
    /// two frontmost windows and the rest are never visited. Raising the true
    /// rearmost window walks every window in round-robin order.
    private static func cycleWindows(pid: pid_t, windows: [AXUIElement]) {
        let candidates = cycleCandidates(pid: pid, windows: windows)
        // More than one only fails here when a window closed between the press
        // and the release; the click was decided on the same list.
        guard candidates.count > 1, let rearWindow = candidates.last else { return }

        AXUIElementPerformAction(rearWindow, kAXRaiseAction as CFString)
        let app = AXUIElementCreateApplication(pid)
        // Runs on main, and a hung app would otherwise hold the focus write
        // for the multi-second AX default with the menu bar and every panel
        // frozen behind it.
        AXUIElementSetMessagingTimeout(app, 0.35)
        AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, rearWindow)
    }

    /// The passed windows that the WindowServer currently lists on screen,
    /// front to back. Windows on other Spaces are not in that list, which is
    /// wanted: cycling from the Dock must not yank the user across Spaces.
    ///
    /// Both the decision to cycle and the raise read this list. They used to
    /// disagree — the decision counted every AX window, Spaces included, so a
    /// Space holding one window still promised a rotation and the raise then
    /// had to guess (issue #1204).
    private static func cycleCandidates(pid: pid_t, windows: [AXUIElement]) -> [AXUIElement] {
        let ids = windows.map { AXWindowResolver.windowID(for: $0) }
        let indices = DockClickSupport.cycleCandidateIndices(
            windowIDs: ids,
            onScreenFrontToBack: onScreenWindowIDs(pid: pid))
        return indices.map { windows[$0] }
    }

    // MARK: - Geometry

    /// Cheap pre-filter before any AX call, in the event's top-left-origin
    /// global coordinates. With magnification the hovered icon can grow above
    /// the reserved strip; such clicks fall back to the Dock's native handling.
    private static func insideDockStrip(_ point: CGPoint) -> Bool {
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        for screen in NSScreen.screens {
            let frame = axRect(screen.frame, primaryHeight: primaryHeight)
            let visible = axRect(screen.visibleFrame, primaryHeight: primaryHeight)
            if DockClickSupport.dockStripContains(point, screenFrame: frame, visibleFrame: visible) {
                return true
            }
        }
        return false
    }

    private static func axRect(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX,
               y: primaryHeight - rect.maxY,
               width: rect.width,
               height: rect.height)
    }

    // MARK: - Dock hit test

    /// Resolves which Dock app icon a click landed on by walking the Dock's
    /// item list and matching along the Dock's LONG axis only. Position-based
    /// AX hit-testing is useless here: macOS reports the Dock strip's AX
    /// frames shifted on the short axis (observed ~72 pt on macOS 27), while
    /// the long-axis coordinates stay truthful. The strip gate above already
    /// bounded the short axis.
    ///
    /// The tile's place in that list is carried into the resolution: several
    /// tiles can name one bundle, one per process of an app that runs as
    /// several.
    private func dockApplication(at point: CGPoint) -> NSRunningApplication? {
        guard let dockPID = dockProcessID() else { return nil }
        let dockElement = AXUIElementCreateApplication(dockPID)
        AXUIElementSetMessagingTimeout(dockElement, 0.35)
        guard let children = DockAccessibility.elements(dockElement, kAXChildrenAttribute as String) else { return nil }

        for child in children where DockAccessibility.role(child) == "AXList" {
            guard let items = DockAccessibility.elements(child, kAXChildrenAttribute as String),
                  let listFrame = DockAccessibility.frame(child)
            else { continue }
            let horizontal = listFrame.width >= listFrame.height
            for (index, item) in items.enumerated() {
                guard let frame = DockAccessibility.frame(item) else { continue }
                let hit = horizontal
                    ? (point.x >= frame.minX && point.x <= frame.maxX)
                    : (point.y >= frame.minY && point.y <= frame.maxY)
                guard hit, let url = DockAccessibility.url(item) else { continue }
                // Which tile was hit, not just which bundle it names, decides
                // the process the click acts on: an app running as several
                // processes gets a tile each and every one carries the same URL,
                // while everything this service does afterwards is keyed by pid.
                return DockTileResolver.application(forTileAt: index,
                                                    in: items,
                                                    bundlePath: url.standardizedFileURL.path)
            }
        }
        return nil
    }

    private func dockProcessID() -> pid_t? {
        let pid = DockAccessibility.processID(cached: dockPIDCache)
        dockPIDCache = pid
        return pid
    }

    // MARK: - Windows

    private static func isMinimized(_ window: AXUIElement) -> Bool? {
        DockAccessibility.boolean(window, kAXMinimizedAttribute as String)
    }

    /// The pid's normal on-screen windows in the WindowServer's front-to-back
    /// order. AX-free and cheap, and the only place the real stacking can be
    /// read: the AX windows array does not reliably report it.
    private static func onScreenWindowIDs(pid: pid_t) -> [CGWindowID] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return info.compactMap { entry -> CGWindowID? in
            guard entry[kCGWindowOwnerPID as String] as? pid_t == pid,
                  entry[kCGWindowLayer as String] as? Int == 0,
                  let number = entry[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return number
        }
    }

    /// Whether the window server lists any normal on-screen window for the
    /// pid. AX-free, so it stays truthful for apps whose accessibility side
    /// is busy or unresponsive.
    private static func windowServerHasStandardWindows(pid: pid_t) -> Bool {
        !onScreenWindowIDs(pid: pid).isEmpty
    }

    /// The app's standard windows split by minimized state, plus whether any
    /// window is fullscreen (those can't minimize and must veto the action).
    private static func standardWindows(pid: pid_t, timeout: Float) -> WindowInventory {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var result = WindowInventory()
        let candidates = DockAccessibility.elements(app, kAXWindowsAttribute as String) ?? []
        for candidate in candidates {
            AXUIElementSetMessagingTimeout(candidate, timeout)
            guard DockAccessibility.role(candidate) == kAXWindowRole as String else { continue }
            // A minimised window can become a dialog. An unknown state,
            // common with busy Java apps, still permits a minimise attempt.
            if isMinimized(candidate) == true {
                result.minimized.append(candidate)
            } else if DockAccessibility.boolean(candidate, "AXFullScreen") == true {
                result.hasFullscreen = true
            } else {
                let role = DockAccessibility.text(candidate, kAXSubroleAttribute as String)
                if role == nil || role == "AXStandardWindow" {
                    result.unminimized.append(candidate)
                }
            }
        }
        return result
    }
}

/// Both Dock features read the same AX element types. Timeouts and the
/// choice of which process to query remain with the caller.
enum DockAccessibility {
    static func processID(cached: pid_t?) -> pid_t? {
        if let pid = cached, NSRunningApplication(processIdentifier: pid)?.isTerminated == false {
            return pid
        }
        return NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == "com.apple.dock"
        }?.processIdentifier
    }

    private static func read(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(node, key as CFString, &value)
        return status == .success ? value : nil
    }

    static func elements(_ node: AXUIElement, _ key: String) -> [AXUIElement]? {
        read(node, key) as? [AXUIElement]
    }

    static func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = read(node, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func role(_ node: AXUIElement) -> String? {
        text(node, kAXRoleAttribute as String)
    }

    static func text(_ node: AXUIElement, _ key: String) -> String? {
        read(node, key) as? String
    }

    static func integer(_ node: AXUIElement, _ key: String) -> Int? {
        (read(node, key) as? NSNumber)?.intValue
    }

    static func boolean(_ node: AXUIElement, _ key: String) -> Bool? {
        read(node, key) as? Bool
    }

    static func url(_ node: AXUIElement) -> URL? {
        guard let value = read(node, kAXURLAttribute as String), CFGetTypeID(value) == CFURLGetTypeID()
        else { return nil }
        return (value as! CFURL) as URL
    }

    static func frame(_ node: AXUIElement) -> CGRect? {
        func geometry(_ key: String, type: AXValueType) -> AXValue? {
            guard let raw = read(node, key), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
            let value = raw as! AXValue
            return AXValueGetType(value) == type ? value : nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = geometry(kAXPositionAttribute as String, type: .cgPoint),
              AXValueGetValue(position, .cgPoint, &origin),
              let extent = geometry(kAXSizeAttribute as String, type: .cgSize),
              AXValueGetValue(extent, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
