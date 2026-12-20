// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20. Separate click capture, restore choice and delayed frame verification.

import AppKit
import ApplicationServices
import Combine
import CoreGraphics

/// Makes the green traffic-light button maximize in the current Space instead
/// of entering macOS fullscreen. The event tap is installed only while the user
/// has opted in and Accessibility is granted.
final class WindowMaximizer: ObservableObject {
    static let shared = WindowMaximizer()

    @Published private(set) var isRunning = false

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pendingClick: ClickTarget?
    private var originalFrames: [CGWindowID: AXFrame] = [:]
    private var maximizedFrames: [CGWindowID: AXFrame] = [:]
    private var frameAnimations: [CGWindowID: Timer] = [:]
    private var assistiveModeSuspensions: [CGWindowID: EnhancedUserInterfaceSuspension] = [:]

    private let clickTolerance: CGFloat = 8
    private let frameTolerance: CGFloat = 4
    private let zoomAnimationDuration: TimeInterval = 0.22

    private init() {
        SessionActivity.shared.onChange { [weak self] _ in self?.syncWithPreferences() }
    }

    func syncWithPreferences() {
        let wanted = AppFeature.windowMaximizer.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.windowMaximizeEnabled)
        if SessionActivitySupport.tapShouldRun(featureWanted: wanted,
                                               accessibilityGranted: AXIsProcessTrusted(),
                                               sessionIsActive: SessionActivity.shared.isActive) {
            start()
        } else {
            stop()
        }
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        MainHandledTap.retire(tap, source: runLoopSource)
        tap = nil
        runLoopSource = nil
        pendingClick = nil
        for timer in frameAnimations.values { timer.invalidate() }
        frameAnimations.removeAll()
        for suspension in assistiveModeSuspensions.values { suspension.resume() }
        assistiveModeSuspensions.removeAll()
        originalFrames.removeAll()
        maximizedFrames.removeAll()
        isRunning = false
    }

    private func start() {
        guard tap == nil else {
            isRunning = true
            return
        }

        let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        guard let tap = MainHandledTap.create(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<WindowMaximizer>.fromOpaque(userInfo).takeUnretainedValue()
                return service.handle(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            isRunning = false
            return
        }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        MainHandledTap.serve(source)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // The next release may belong to a click that passed through during the gap.
            pendingClick = nil
            if SessionActivity.shared.isActive, AXIsProcessTrusted(), let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                DispatchQueue.main.async { [weak self] in self?.syncWithPreferences() }
            }
            return Unmanaged.passUnretained(event)
        }

        // Never touch Accessibility from inside the tap when it is not granted:
        // a revoked permission (System Settings, or the app's own "Clear all
        // permissions") would make the AX hit-test below hang and freeze input.
        guard AXIsProcessTrusted() else { return Unmanaged.passUnretained(event) }

        let pass = Unmanaged.passUnretained(event)
        if type == .leftMouseDown {
            let shortcuts: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
            pendingClick = event.flags.intersection(shortcuts).isEmpty ? target(at: event.location) : nil
            return pendingClick == nil ? pass : nil
        }
        guard type == .leftMouseUp, let down = pendingClick else { return pass }
        pendingClick = nil
        // Once the down was swallowed the release must never reach the app alone.
        let point = event.location
        guard down.acceptsMouseUp(at: point, tolerance: clickTolerance) else { return nil }
        if let up = target(at: point), up.windowID == down.windowID {
            if !toggle(up) { pressNativeButtonIfSafe(up) }
        } else {
            pressNativeButtonIfSafe(down)
        }
        return nil
    }

    private func target(at point: CGPoint) -> ClickTarget? {
        guard let candidate = WindowServerTrafficLightHitTest.candidate(at: point, button: .zoom),
              !isExcluded(pid: candidate.pid),
              let element = elementAt(point: point),
              let window = topLevelWindow(from: element),
              isNamedWindow(window),
              pid(of: window) == candidate.pid,
              !boolAttribute(window, "AXFullScreen"),
              let buttonFrame = greenButtonFrame(in: window, containing: point),
              let windowID = AXWindowResolver.windowID(for: window),
              let frame = frame(of: window)
        else { return nil }

        return ClickTarget(window: window,
                           button: buttonFrame.button,
                           windowID: windowID,
                           frame: frame,
                           buttonFrame: buttonFrame.frame,
                           allowsNativeFallback: buttonFrame.allowsNativeFallback)
    }

    /// The list is read here rather than cached: this only runs for a press on
    /// a green button, and a restored backup needs no reload to take effect.
    private func isExcluded(pid: pid_t) -> Bool {
        let excluded = UserDefaults.standard.stringArray(forKey: DefaultsKey.windowMaximizeExcludedApps) ?? []
        guard !excluded.isEmpty else { return false }
        return WindowMaximizerSupport.excludes(
            bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
            excludedBundleIdentifiers: excluded)
    }

    @discardableResult
    private func toggle(_ target: ClickTarget) -> Bool {
        guard let current = frame(of: target.window),
              let screen = bestScreen(for: current)
        else { return false }

        let id = target.windowID
        let layout = axFrame(fromAppKit: screen.windowLayoutVisibleFrame)
        // The Stage Manager strip may have changed since we applied the frame.
        let destination: AXFrame
        let restoring: Bool
        if let saved = originalFrames[id], saved.size.width > 80, saved.size.height > 80,
           current.isClose(to: layout, tolerance: frameTolerance)
            || maximizedFrames[id].map({ current.isClose(to: $0, tolerance: frameTolerance) }) == true {
            destination = saved
            restoring = true
        } else {
            destination = layout
            restoring = false
            originalFrames[id] = current
            maximizedFrames[id] = layout
        }

        // Keep the pair on a successful zoom or a failed restore so the user can retry.
        let finished: (Bool) -> Void = { [weak self] success in
            if restoring ? success : !success {
                self?.originalFrames.removeValue(forKey: id)
                self?.maximizedFrames.removeValue(forKey: id)
            }
        }
        guard changeFrame(to: destination, of: target, completion: finished) else {
            finished(false)
            return false
        }
        return true
    }

    // The suspension lives in a dictionary rather than in the completion so a
    // superseding click or a stop() mid animation, which drop the completion,
    // cannot leave the app's assistive mode switched off.
    private func changeFrame(to frame: AXFrame,
                             of target: ClickTarget,
                             completion: @escaping (Bool) -> Void) -> Bool {
        assistiveModeSuspensions.removeValue(forKey: target.windowID)?.resume()
        assistiveModeSuspensions[target.windowID] = EnhancedUserInterfaceSuspension.suspend(forAppOf: target.window)
        let started = animateFrame(frame, on: target.window, windowID: target.windowID) { [weak self] success in
            self?.assistiveModeSuspensions.removeValue(forKey: target.windowID)?.resume()
            completion(success)
        }
        if !started {
            assistiveModeSuspensions.removeValue(forKey: target.windowID)?.resume()
        }
        return started
    }

    private func animateFrame(_ targetFrame: AXFrame,
                              on window: AXUIElement,
                              windowID: CGWindowID,
                              completion: @escaping (Bool) -> Void) -> Bool {
        guard let start = frame(of: window),
              canSetFrame(on: window) else { return false }
        frameAnimations[windowID]?.invalidate()

        let startedAt = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }

            let elapsed = Date().timeIntervalSince(startedAt)
            let progress = min(1, elapsed / self.zoomAnimationDuration)
            let eased = CGFloat(1 - pow(1 - progress, 3))
            let next = start.interpolated(to: targetFrame, progress: eased)
            _ = self.applyFrame(next, on: window)

            guard progress >= 1 else { return }
            timer.invalidate()
            self.frameAnimations[windowID] = nil
            self.settleFrame(targetFrame, on: window, windowID: windowID,
                             fallback: start, attempt: 0, completion: completion)
        }
        timer.tolerance = 0.004
        frameAnimations[windowID] = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    private func canSetFrame(on window: AXUIElement) -> Bool {
        func writable(_ name: String) -> Bool {
            var flag = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(window, name as CFString, &flag) == .success
                && flag.boolValue
        }
        let position = writable(kAXPositionAttribute)
        let size = writable(kAXSizeAttribute)
        return position && size
    }

    private func elementAt(point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        // No cap here: on the system-wide element a timeout is the default for
        // every question this process asks, whoever asks it (#938).
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element
        else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.35)
        return element
    }


    /// An application element answers a role query by switching a Chromium app's
    /// renderers into full accessibility mode for the rest of the process's life
    /// (issue #953), so it must never be asked for one. Its own pid names it:
    /// the element built from that pid is the same element, since Accessibility
    /// compares by value rather than by identity. Asking each element for its
    /// own pid also keeps this right where a parent chain crosses processes,
    /// which a sentinel built once from the starting element would miss.
    private func isApplicationElement(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != 0 else { return false }
        return CFEqual(element, AXUIElementCreateApplication(pid))
    }

    /// For an element another element named as its window. Premiere Pro 2026
    /// gives its project window the layout area role; the parent walk below
    /// keeps asking for the window role, since a layout area can also sit
    /// inside a window.
    private func isNamedWindow(_ element: AXUIElement) -> Bool {
        let role = role(of: element)
        if role == (kAXWindowRole as String) { return true }
        guard role == "AXLayoutArea", let pid = pid(of: element) else { return false }
        return SwitcherSupport.describesWindow(
            role: role,
            bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
    }

    private func topLevelWindow(from element: AXUIElement) -> AXUIElement? {
        guard !isApplicationElement(element) else { return nil }
        if role(of: element) == (kAXWindowRole as String) { return element }

        for attribute in [kAXWindowAttribute, kAXTopLevelUIElementAttribute] {
            guard let candidate = elementAttribute(element, attribute as String) else { continue }
            AXUIElementSetMessagingTimeout(candidate, 0.35)
            if isNamedWindow(candidate) { return candidate }
        }

        // The chain above a window is the application element itself, so an
        // element that never yields a window — a menu bar item, a detached
        // palette — walks onto it. Asking that element for a role is what puts
        // a Chromium app's renderers into full accessibility mode for the rest
        // of the process's life (issue #953), so stop there instead: the walk
        // already ends with no window in that case.
        var current = element
        for _ in 0..<8 {
            guard let parent = elementAttribute(current, kAXParentAttribute as String) else { return nil }
            if isApplicationElement(parent) { return nil }
            if role(of: parent) == (kAXWindowRole as String) { return parent }
            current = parent
        }
        return nil
    }

    private func greenButtonFrame(in window: AXUIElement, containing point: CGPoint) -> ButtonFrame? {
        for entry in [
            (attribute: kAXZoomButtonAttribute as String, allowsNativeFallback: true),
            (attribute: kAXFullScreenButtonAttribute as String, allowsNativeFallback: false)
        ] {
            guard let button = elementAttribute(window, entry.attribute),
                  boolAttribute(button, kAXEnabledAttribute as String, default: true),
                  let frame = frame(of: button),
                  frame.insetBy(dx: -3, dy: -3).contains(point)
            else { continue }
            return ButtonFrame(button: button,
                               frame: frame,
                               allowsNativeFallback: entry.allowsNativeFallback)
        }
        return nil
    }

    // Some apps commit Accessibility size changes with a short delay, so reading
    // the frame right after setting it can still return the old value. Give the
    // window a grace period before deciding the app refused the frame; restoring
    // on a stale read is what used to leave a window moved to the screen edge
    // without ever growing. The wait lives in frameAnimations so a new animation
    // for the same window cancels a pending settle instead of fighting it.
    private func settleFrame(_ target: AXFrame,
                             on window: AXUIElement,
                             windowID: CGWindowID,
                             fallback: AXFrame,
                             attempt: Int,
                             completion: @escaping (Bool) -> Void) {
        func rollback() {
            restoreFrame(fallback, on: window)
            completion(false)
        }
        guard applyFrame(target, on: window) else { return rollback() }
        if let observed = frame(of: window),
           WindowMaximizerSupport.overshoots(observed.size, target: target.size) {
            var approach = target
            approach.origin = WindowMaximizerSupport.approachOrigin(for: target.origin, tolerance: frameTolerance)
            _ = applyFrame(approach, on: window)
            _ = applyFrame(target, on: window)
        }

        func settled(_ owner: WindowMaximizer) -> Bool {
            owner.frame(of: window)?.isClose(to: target, tolerance: owner.frameTolerance) == true
        }
        if settled(self) { return completion(true) }
        guard attempt < 2 else { return rollback() }

        // Check again after the app has processed its pending resize notifications.
        let retry = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            guard let self else { return completion(false) }
            self.frameAnimations.removeValue(forKey: windowID)
            if settled(self) { return completion(true) }
            self.settleFrame(target, on: window, windowID: windowID,
                             fallback: fallback, attempt: attempt + 1, completion: completion)
        }
        frameAnimations[windowID] = retry
        RunLoop.main.add(retry, forMode: .common)
    }

    private func applyFrame(_ frame: AXFrame, on window: AXUIElement) -> Bool {
        let positioned = setPosition(frame.origin, on: window)
        let sized = setSize(frame.size, on: window)
        let repositioned = positioned && setPosition(frame.origin, on: window)
        return positioned && sized && repositioned
    }

    private func restoreFrame(_ frame: AXFrame?, on window: AXUIElement) {
        guard let frame else { return }
        _ = setPosition(frame.origin, on: window)
        _ = setSize(frame.size, on: window)
        _ = setPosition(frame.origin, on: window)
    }

    private func pressNativeButtonIfSafe(_ target: ClickTarget) {
        guard target.allowsNativeFallback else { return }
        AXUIElementPerformAction(target.button, kAXPressAction as CFString)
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

    private func frame(of element: AXUIElement) -> AXFrame? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = geometry(element, kAXPositionAttribute, type: .cgPoint),
              AXValueGetValue(position, .cgPoint, &origin),
              let dimensions = geometry(element, kAXSizeAttribute, type: .cgSize),
              AXValueGetValue(dimensions, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return AXFrame(origin: origin, size: size)
    }

    private func read(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success
        else { return nil }
        return result
    }

    private func geometry(_ element: AXUIElement, _ attribute: String, type: AXValueType) -> AXValue? {
        guard let raw = read(element, attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        return AXValueGetType(value) == type ? value : nil
    }

    private func elementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = read(element, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid == 0 ? nil : pid
    }

    private func role(of element: AXUIElement) -> String? {
        read(element, kAXRoleAttribute) as? String
    }

    private func boolAttribute(_ element: AXUIElement, _ attribute: String, default defaultValue: Bool = false) -> Bool {
        read(element, attribute) as? Bool ?? defaultValue
    }

    private func bestScreen(for frame: AXFrame) -> NSScreen? {
        let rect = appKitFrame(fromAX: frame)
        let screens = NSScreen.screens
        var winner: NSScreen?
        var area: CGFloat = -1
        for screen in screens {
            let intersection = screen.frame.intersection(rect).area
            if intersection > area {
                winner = screen
                area = intersection
            }
        }
        return winner ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func axFrame(fromAppKit rect: NSRect) -> AXFrame {
        AXFrame(origin: CGPoint(x: rect.minX, y: menuBarScreenTopY - rect.maxY),
                size: rect.size)
    }

    private func appKitFrame(fromAX frame: AXFrame) -> NSRect {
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
}

private struct ClickTarget {
    let window: AXUIElement
    let button: AXUIElement
    let windowID: CGWindowID
    let frame: AXFrame
    let buttonFrame: AXFrame
    let allowsNativeFallback: Bool

    func acceptsMouseUp(at point: CGPoint, tolerance: CGFloat) -> Bool {
        buttonFrame.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }
}

private struct ButtonFrame {
    let button: AXUIElement
    let frame: AXFrame
    let allowsNativeFallback: Bool
}

private struct AXFrame: Equatable {
    var origin: CGPoint
    var size: CGSize

    var minX: CGFloat { origin.x }
    var minY: CGFloat { origin.y }
    var maxX: CGFloat { origin.x + size.width }
    var maxY: CGFloat { origin.y + size.height }

    func contains(_ point: CGPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    func insetBy(dx: CGFloat, dy: CGFloat) -> AXFrame {
        AXFrame(origin: CGPoint(x: origin.x + dx, y: origin.y + dy),
                size: CGSize(width: size.width - dx * 2, height: size.height - dy * 2))
    }

    func isClose(to other: AXFrame, tolerance: CGFloat) -> Bool {
        abs(origin.x - other.origin.x) <= tolerance
            && abs(origin.y - other.origin.y) <= tolerance
            && abs(size.width - other.size.width) <= tolerance
            && abs(size.height - other.size.height) <= tolerance
    }

    func interpolated(to other: AXFrame, progress: CGFloat) -> AXFrame {
        func mix(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            start + (end - start) * progress
        }
        let position = CGPoint(x: mix(origin.x, other.origin.x), y: mix(origin.y, other.origin.y))
        let dimensions = CGSize(width: mix(size.width, other.size.width), height: mix(size.height, other.size.height))
        return AXFrame(origin: position, size: dimensions)
    }
}

private extension NSRect {
    var area: CGFloat {
        guard !isNull, !isEmpty else { return 0 }
        return width * height
    }
}
