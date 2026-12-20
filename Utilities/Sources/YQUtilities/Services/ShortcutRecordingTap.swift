// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Route draining events separately from active shortcut capture.
// Modified by YQ Software Solutions on 2026-12-20. Handle live recording tap reuse separately from installation.

import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// While a shortcut field is listening, every key press belongs to the field.
/// This active tap swallows key events ahead of the system, other apps'
/// global shortcuts and this app's own menu, and hands them to the field.
/// Without it, typing a combination something answers to performs that action
/// instead of landing in the field: recording Command Q would quit an app,
/// and combinations the system consumes could never be recorded at all.
///
/// The tap lives only while a field records, plus the tail of a key still
/// held when recording ends, so its release and autorepeats cannot reach the
/// app as a fresh press of the recorded combination. Only one field ever
/// records at a time (the ShortcutCapture invariant), so one static tap is
/// enough. Main thread only. Without Accessibility, begin fails and the
/// field falls back to plain view events, which is how it always worked.
enum ShortcutRecordingTap {
    private static var tap: CFMachPort?
    private static var runLoopSource: CFRunLoopSource?
    private static var handler: ((Int64, GlobalShortcutModifiers, CGEventFlags) -> Void)?
    /// The key most recently pressed while recording and possibly still down.
    private static var heldKeyCode: Int64?
    /// Set when recording ends with a key still down: its autorepeats and
    /// release keep being swallowed until the release arrives.
    private static var drainingKeyCode: Int64?
    private static var drainWatchdog: DispatchWorkItem?
    /// This tap sits at the HID head, ahead of the super key's HID tail even
    /// after a restart, so the trigger key arrives bare. Reading it the same way
    /// as the super key lets a field record the combination the way it will be
    /// pressed later, instead of asking for the chosen modifiers by hand.
    private static var superState = SuperKeySupport.State()
    private static var superKeyTap: CFMachPort?
    private static var observingSession = false

    /// Starts swallowing key events and delivering each fresh press to the
    /// handler. Returns false when the tap cannot exist (no Accessibility),
    /// in which case the caller keeps its ordinary event path.
    @discardableResult
    static func begin(_ newHandler: @escaping (Int64, GlobalShortcutModifiers, CGEventFlags) -> Void) -> Bool {
        drainWatchdog?.cancel()
        drainWatchdog = nil
        drainingKeyCode = nil
        heldKeyCode = nil
        resetSuperKey()
        // Registered before the Accessibility check: ShortcutCapture.begin() has
        // already switched the global shortcuts off, and the resign must give them back.
        if !observingSession {
            observingSession = true
            SessionActivity.shared.onChange { if !$0 { tearDown(); ShortcutCapture.end() } }
        }
        drainGeneration += 1  // a re-begin owns the drain's next generation
        // A live tap can switch handlers immediately. A dead port must
        // relinquish its callback before we ask the system for another.
        if let existing = tap {
            if CGEvent.tapIsEnabled(tap: existing) {
                handler = newHandler
                return true
            }
            tearDown()
        }
        guard AXIsProcessTrusted() else { return false }
        let events: [CGEventType] = [.keyDown, .keyUp]
        let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = MainHandledTap.create(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in ShortcutRecordingTap.handle(type: type, event: event) },
            userInfo: nil
        ) else { return false }
        tap = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        runLoopSource = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: port, enable: true)
        handler = newHandler
        return true
    }

    /// Safe to call twice and when begin failed. When the recorded key is
    /// still down, the tap lingers just long enough to swallow its release.
    static func end() {
        handler = nil
        guard tap != nil else { return }
        if let heldKeyCode { drainingKeyCode = heldKeyCode }
        drainGeneration += 1
        if !drainIsSettled {
            armDrainWatchdog()
        } else {
            tearDown()
        }
    }

    /// True once the recorded key's held-key drain is over.
    private static var drainIsSettled: Bool {
        drainingKeyCode == nil
    }

    /// The drain must outlive the key, not the clock: each swallowed
    /// autorepeat pushes the deadline back, so the tap dies after a second of
    /// silence instead of mid-hold, where the key's remaining repeats would
    /// reach the frontmost app as fresh presses of the recorded combination.
    /// A given battery keyboard's autorepeat pauses for up to that second
    /// when momentum restarts, so the deadline itself re-asks first: it
    /// stands the tap down only when nothing is still held, keeping the one
    /// true failure mode covered — a release or repeat lost to a switched
    /// session — without dropping a held key mid-hold.
    private static func armDrainWatchdog() {
        drainWatchdog?.cancel()
        let watchdog = DispatchWorkItem { watchdogPass() }
        drainWatchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: watchdog)
    }

    /// A lost release must not leave a held key held forever, and a long
    /// pause between autorepeats must not drop it mid-hold: the deadline asks
    /// the keyboard itself. A key no longer held has a lost keyUp; a key still
    /// down keeps the tap up.
    /// `keyState` waits on a lock the main run loop itself has to service,
    /// so the read hops off main — a main-thread call here would deadlock
    /// the app, the same trap `SuperKeyService` documents — and its answer
    /// comes back to `applyKeyboardSnapshot` under the generation it was
    /// asked under.
    private static func watchdogPass() {
        guard tap != nil else { return }
        guard !drainIsSettled else { return tearDown() }
        guard let draining = drainingKeyCode else { return tearDown() }
        let generation = drainGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            let keyIsDown = [draining: CGEventSource.keyState(.hidSystemState, key: CGKeyCode(draining))]
            DispatchQueue.main.async {
                ShortcutRecordingTap.applyKeyboardSnapshot(
                    keyIsDown: keyIsDown, draining: draining, generation: generation)
            }
        }
    }

    /// Generations name a snapshot: a read that took longer than the events
    /// it was asked about re-checks against the drain it returns to, so a
    /// late answer never drops a debt the drain has since changed. Every
    /// held-key event bumps the generation; an answer that lands stale
    /// re-arms the check instead of applying.
    private static var drainGeneration = 0

    /// Applies the keyboard's answer. Runs on main: the key codes it drops
    /// were checked against this exact generation of the drain, and events
    /// that arrived while the background read ran get to change the answer.
    private static func applyKeyboardSnapshot(keyIsDown: [Int64: Bool],
                                              draining: Int64,
                                              generation: Int) {
        guard tap != nil else { return }
        // Stale answers may schedule another check but must never end a new capture.
        if generation == drainGeneration {
            if drainingKeyCode == draining && keyIsDown[draining] == false { drainingKeyCode = nil }
            if drainIsSettled { return tearDown() }
        }
        if !drainIsSettled { armDrainWatchdog() }
    }

    private static func tearDown() {
        drainWatchdog?.cancel()
        drainWatchdog = nil
        drainingKeyCode = nil
        heldKeyCode = nil
        handler = nil
        superKeyTap = nil
        superState.reset()
        drainGeneration += 1
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        MainHandledTap.retire(tap, source: runLoopSource)
        tap = nil
        runLoopSource = nil
    }

    /// A keyboard can disappear on wake and return under the same event tap.
    static func resetSuperKey() {
        superKeyTap = nil
        superState.reset()
    }

    private static func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // We may have missed the Super Key release. Keep draining the recorded key.
            superState.reset()
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                DispatchQueue.main.async { tearDown(); ShortcutCapture.end() }
            }
            return Unmanaged.passUnretained(event)
        }
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let handler else {
            guard keyCode == drainingKeyCode else { return Unmanaged.passUnretained(event) }
            // Both repeat and release invalidate any pending physical-key read.
            drainGeneration += 1
            if type == .keyUp { drainingKeyCode = nil }
            if drainIsSettled { tearDown() } else { armDrainWatchdog() }
            return nil
        }

        let keyboard = SuperKeyService.shared.keyboardTapForRecording
        if keyboard !== superKeyTap {
            superKeyTap = keyboard
            superState.reset()
        }

        let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        var modifiers = GlobalShortcutModifiers(cgFlags: event.flags)
        let input: SuperKeySupport.Event
        switch (keyCode, type) {
        case (SuperKeySupport.triggerKeyCode, .keyDown):
            input = .triggerDown(isRepeat: repeating, hasPrimaryModifiers: !modifiers.isEmpty,
                                 timestamp: EventTimestamp.nanoseconds(of: event))
        case (SuperKeySupport.triggerKeyCode, _):
            input = .triggerUp(timestamp: EventTimestamp.nanoseconds(of: event))
        default:
            input = .otherKey
        }
        if superState.shouldCapture(input, enabled: keyboard != nil) {
            switch superState.decide(input) {
            case .addModifiers: modifiers.formUnion(SuperKeyService.shared.modifiers)
            case .soloTap, .soloHold, .swallow: return nil
            case .interceptAndRemap, .pass: break
            }
        }

        // Store the held key before invoking a handler which may end recording.
        guard type == .keyDown else {
            if heldKeyCode == keyCode { heldKeyCode = nil }
            return nil
        }
        heldKeyCode = keyCode
        if !repeating { handler(keyCode, modifiers, event.flags) }
        return nil
    }
}
