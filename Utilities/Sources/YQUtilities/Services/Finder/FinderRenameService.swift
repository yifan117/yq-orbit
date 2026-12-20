// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Share key tap run-loop ownership with file shortcuts.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Shared by both Finder taps. Leave timeouts to the caller. Setting one
/// on the system-wide root would change the default for the entire process.
enum FinderFocus {
    static func role(in root: AXUIElement) -> String? {
        func attribute(_ name: String, of element: AXUIElement, type: CFTypeID) -> CFTypeRef? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == type else { return nil }
            return raw
        }

        guard let focus = attribute(kAXFocusedUIElementAttribute, of: root, type: AXUIElementGetTypeID())
        else { return nil }
        return attribute(kAXRoleAttribute, of: focus as! AXUIElement, type: CFStringGetTypeID()) as? String
    }
}

/// Turns one chosen key combination into Finder's native Rename command.
/// Unrelated keys stay on the tap thread's fast path, and the tap only lives
/// while the feature is on and Accessibility is available.
final class FinderRenameService {
    static let shared = FinderRenameService()

    private static let finderBundleID = "com.apple.finder"

    private let routeLock = NSLock()
    private var routeShortcut = GlobalShortcut.finderRenameDefault

    private let lifecycleLock = NSLock()
    private var tap: CFMachPort?

    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var shouldStopTapThread = false
    private var pendingStartAfterStop = false

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    func syncWithPreferences() {
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.finderRenameShortcut,
                                            fallback: .finderRenameDefault)
        routeLock.withLock { routeShortcut = shortcut }
        let enabled = AppFeature.finderRename.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.finderRenameEnabled)
        if SessionActivitySupport.tapShouldRun(featureWanted: enabled,
                                               accessibilityGranted: AXIsProcessTrusted(),
                                               sessionIsActive: SessionActivity.shared.isActive) {
            // This tap is tail-append, so the WindowServer answers a symbolic
            // hotkey long before the key reaches it: on a taken-over key the
            // claim is what makes the key arrive at all.
            SystemShortcutTakeover.claim(DefaultsKey.finderRenameShortcut, shortcut: shortcut)
            installTap()
        } else {
            removeTap()
        }
    }

    func suspend() {
        removeTap()
    }

    private func installTap() {
        let worker = lifecycleLock.withLock { () -> Thread? in
            guard tapThread == nil else {
                pendingStartAfterStop = pendingStartAfterStop || shouldStopTapThread
                return nil
            }
            shouldStopTapThread = false
            pendingStartAfterStop = false
            let worker = FinderKeyTapDriver.worker("YQUtilities Finder Rename") { [weak self] in
                self?.runEventTap()
            }
            tapThread = worker
            return worker
        }
        worker?.start()
    }

    private func removeTap() {
        // The claim goes with the tap, so a key held for a rename that is no
        // longer listening — switched off, or suspended for an uninstall —
        // goes back to macOS.
        SystemShortcutTakeover.release(DefaultsKey.finderRenameShortcut)
        let (port, loop) = lifecycleLock.withLock {
            pendingStartAfterStop = false
            shouldStopTapThread = tapThread != nil
            return (tap, tapRunLoop)
        }
        FinderKeyTapDriver.stop(port, loop)
    }

    private func runEventTap() {
        let created = FinderKeyTapDriver.serve(
            owner: self, placement: .tailAppendEventTap,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<FinderRenameService>.fromOpaque(context).takeUnretainedValue()
                return owner.route(type: type, event: event)
            },
            prepare: { loop in
                lifecycleLock.withLock {
                    tapRunLoop = loop
                    return !shouldStopTapThread
                }
            },
            attach: { port in lifecycleLock.withLock { tap = port } },
            stopped: { lifecycleLock.withLock { shouldStopTapThread } },
            retire: { CFMachPortInvalidate($0) })
        let restart = lifecycleLock.withLock {
            let requested = pendingStartAfterStop
            tapRunLoop = nil
            tapThread = nil
            tap = nil
            shouldStopTapThread = false
            pendingStartAfterStop = false
            return requested
        }
        if !created {
            DispatchQueue.main.async { SystemShortcutTakeover.release(DefaultsKey.finderRenameShortcut) }
        } else if restart {
            installTap()
        }
    }

    /// Runs on the tap thread. Every unrelated key returns after an in-memory
    /// comparison; Finder and Accessibility are consulted only for the chosen
    /// combination.
    private func route(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let original = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // A deliberate stop also generates a disable notification.
            let (port, stopping) = lifecycleLock.withLock { (tap, shouldStopTapThread) }
            guard !stopping, let port else { return original }
            guard SessionActivity.shared.isActive, AXIsProcessTrusted() else {
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
                return original
            }
            CGEvent.tapEnable(tap: port, enable: true)
            return original
        }

        guard type == .keyDown, routeLock.withLock({ routeShortcut }).matches(event: event),
              AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == Self.finderBundleID else { return original }
        let role = focusedRole(for: app.processIdentifier)
        guard FinderRenameSupport.acceptsFocusedRole(role), let rename = event.copy()
        else { return original }
        rename.flags = []
        rename.setIntegerValueField(.keyboardEventKeycode, value: Int64(kVK_Return))
        return .passRetained(rename)
    }

    private func focusedRole(for pid: pid_t) -> String? {
        let finder = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(finder, 0.15)
        return FinderFocus.role(in: finder)
    }
}
