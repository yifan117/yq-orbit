// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Resolves an Accessibility window element to its WindowServer id and vice versa.
/// Exported by ApplicationServices and SkyLight / HIServices; used by macOS window switchers.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement,
                                   _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

enum AXWindowResolver {
    private typealias CreateWithRemoteTokenFunction =
        @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    private static let createWithRemoteToken: CreateWithRemoteTokenFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2) /* RTLD_DEFAULT */,
                                 "_AXUIElementCreateWithRemoteToken") else {
            return nil
        }
        return unsafeBitCast(symbol, to: CreateWithRemoteTokenFunction.self)
    }()

    static func windowID(for element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }

    private static let remoteElementIDLimit: UInt64 = 3_000
    static let remoteLookupBudget: TimeInterval = 0.15

    /// Resolves the Accessibility element representing `windowID` within `axApp`.
    /// Some apps omit off-Space and fullscreen windows from their published list.
    /// Check main and focused references before opting into remote lookup.
    static func element(for windowID: CGWindowID, in axApp: AXUIElement, pid: pid_t? = nil) -> AXUIElement? {
        var appPID: pid_t = 0
        guard windowID != 0,
              AXUIElementGetPid(axApp, &appPID) == .success,
              appPID > 0, appPID != ProcessInfo.processInfo.processIdentifier,
              pid == nil || pid == appPID else { return nil }
        // Keep each read lazy. Main and focused are useful even when the
        // application declined to provide its complete list.
        for key in [kAXWindowsAttribute, kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            var response: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, key as CFString, &response) == .success,
                  let response else { continue }
            let candidates: [AXUIElement]
            if key == kAXWindowsAttribute {
                guard let list = response as? [AXUIElement] else { continue }
                candidates = list
            } else {
                guard CFGetTypeID(response) == AXUIElementGetTypeID() else { continue }
                candidates = [response as! AXUIElement]
            }
            for item in candidates {
                if let match = actionElement(item, matching: windowID, ownerPID: appPID) { return match }
            }
        }

        guard let pid, let element = resolveRemoteElement(windowID: windowID, pid: pid) else { return nil }
        // The remote lookup is for a window its app leaves out of the list
        // while the window is still there, on another Space or in full
        // screen. An app also stops listing a window it closed and kept, and
        // that window's element goes on answering: raising it puts the
        // closed window back on screen (issue #4939). A closed window
        // resolves to nothing, whatever the caller meant to do with it.
        guard !SpaceWindowBridge.unlistedWindowWasClosed(windowID, ownerPID: pid,
                                                         isMinimized: { isMinimized(element) })
        else { return nil }
        return element
    }

    /// A pointer callback cannot pay an ordinary timeout for every published
    /// window. Share one deadline across the list, references and candidates,
    /// and stop at the first unanswered message. Never probe remote tokens.
    static func publishedElement(for windowID: CGWindowID, in axApp: AXUIElement,
                                 deadline: TimeInterval) -> AXUIElement? {
        var pid: pid_t = 0
        guard windowID != 0, deadline.isFinite,
              AXUIElementGetPid(axApp, &pid) == .success,
              pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        enum Check { case match, skip, stop }
        func check(_ item: AXUIElement) -> Check {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return .stop }
            guard prepareForRequest(item, deadline: deadline) else { return .skip }
            var actual: CGWindowID = 0
            switch _AXUIElementGetWindow(item, &actual) {
            case .cannotComplete: return .stop
            case .success where actual == windowID: break
            default: return .skip
            }
            guard prepareForRequest(item, deadline: deadline) else { return .skip }
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(item, kAXRoleAttribute as CFString, &value)
            guard status != .cannotComplete, ProcessInfo.processInfo.systemUptime < deadline else { return .stop }
            return status == .success && value as? String == kAXWindowRole as String ? .match : .skip
        }

        for key in [kAXWindowsAttribute, kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            guard prepareForRequest(axApp, deadline: deadline) else { return nil }
            var response: CFTypeRef?
            switch AXUIElementCopyAttributeValue(axApp, key as CFString, &response) {
            case .cannotComplete: return nil
            case .success: break
            default: continue
            }
            guard let response else { continue }
            let candidates: [AXUIElement]
            if key == kAXWindowsAttribute {
                candidates = response as? [AXUIElement] ?? []
            } else {
                guard CFGetTypeID(response) == AXUIElementGetTypeID() else { continue }
                candidates = [response as! AXUIElement]
            }
            for item in candidates {
                switch check(item) {
                case .match: return item
                case .skip: continue
                case .stop: return nil
                }
            }
        }
        return nil
    }

    /// A matching child reports its containing window's id too. Verify the role
    /// before returning an action target. Each exact object gets its own timeout;
    /// the matching published reference adds at most one role request.
    private static func actionElement(_ candidate: AXUIElement, matching windowID: CGWindowID,
                                      ownerPID: pid_t) -> AXUIElement? {
        guard AXUIElementSetMessagingTimeout(candidate, 0.35) == .success,
              self.windowID(for: candidate) == windowID,
              isWindow(candidate, ownerPID: ownerPID) else { return nil }
        return candidate
    }

    /// Adapts the shared scan for activation, position and minimize callers.
    /// Restore their ordinary timeout after the short lookup requests.
    private static func resolveRemoteElement(windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        guard let element = elementsOnHiddenSpace(windowIDs: [windowID], pid: pid)[windowID],
              AXUIElementSetMessagingTimeout(element, 0.35) == .success else { return nil }
        return element
    }

    /// Finds exact AXWindow roots in one bounded scan per app. The undocumented
    /// token contains pid, a zero word, the Cocoa marker, then the element id.
    /// Each IPC uses the remaining deadline; an unresponsive app discards the
    /// batch so callers cannot start title reads against that same stalled app.
    /// The deadline cannot interrupt a synchronous system call already in flight.
    /// Partial answers retain short timeouts so title reads can share this budget.
    static func elementsOnHiddenSpace(windowIDs: Set<CGWindowID>, pid: pid_t,
                                      budget: TimeInterval = remoteLookupBudget,
                                      isCancelled: () -> Bool = { false }) -> [CGWindowID: AXUIElement] {
        var remaining = windowIDs
        remaining.remove(0)
        guard let createWithRemoteToken, !remaining.isEmpty, budget.isFinite, budget > 0,
              pid > 0, pid != ProcessInfo.processInfo.processIdentifier, !isCancelled() else { return [:] }
        let deadline = ProcessInfo.processInfo.systemUptime + budget

        // Write the fixed 12-byte prefix once. The counter is unaligned and
        // must immediately follow the marker, without struct padding.
        var token = Data(count: 20)
        token.withUnsafeMutableBytes { bytes in
            bytes.storeBytes(of: pid, as: pid_t.self)
            bytes.storeBytes(of: UInt32(0x636f_636f), toByteOffset: 8, as: UInt32.self)
        }
        var matches: [CGWindowID: AXUIElement] = [:]
        for serial in 0..<remoteElementIDLimit {
            guard !isCancelled(), ProcessInfo.processInfo.systemUptime < deadline else { break }
            token.withUnsafeMutableBytes {
                $0.storeBytes(of: serial, toByteOffset: 12, as: UInt64.self)
            }
            guard let candidate = createWithRemoteToken(token as CFData)?.takeRetainedValue(),
                  !isCancelled(), prepareForRequest(candidate, deadline: deadline) else { continue }

            var id: CGWindowID = 0
            switch _AXUIElementGetWindow(candidate, &id) {
            case .cannotComplete: return [:]
            case .success where remaining.contains(id): break
            default: continue
            }
            guard !isCancelled(), prepareForRequest(candidate, deadline: deadline) else { continue }
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(candidate, kAXRoleAttribute as CFString, &value) {
            case .cannotComplete: return [:]
            case .success where value as? String == kAXWindowRole as String:
                matches[id] = candidate
                remaining.remove(id)
                if remaining.isEmpty { return matches }
            default: continue
            }
        }
        return matches
    }

    /// A zero timeout restores the global default, so an exhausted budget must
    /// skip the request. Timeouts apply only to this exact AX object.
    static func prepareForRequest(_ element: AXUIElement, deadline: TimeInterval) -> Bool {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return false }
        let timeout = Float(min(0.05, remaining))
        guard timeout > 0 else { return false }
        return AXUIElementSetMessagingTimeout(element, timeout) == .success
    }

    /// Callers pass only references the app itself named as windows. Premiere
    /// Pro 2026 gives its project window the layout area role, and it must
    /// stay an action target. In any other app a layout area is a child that
    /// reports its containing window's id, so it never stands in for the window.
    private static func isWindow(_ element: AXUIElement, ownerPID: pid_t) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success,
              let role = value as? String else { return false }
        if role == kAXWindowRole as String { return true }
        // Only an element with another role pays for the app lookup.
        return SwitcherSupport.describesWindow(role: role, bundleIdentifier: bundleIdentifier(of: ownerPID))
    }

    private static func bundleIdentifier(of pid: pid_t) -> String? {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    /// Nil when the window does not answer: an unread state is not a
    /// restored window.
    private static func isMinimized(_ element: AXUIElement) -> Bool? {
        var minimized: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString,
                                            &minimized) == .success else { return nil }
        return minimized as? Bool
    }
}
