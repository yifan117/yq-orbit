// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

final class Panel {
    struct NSRunningApplication { let bundleIdentifier: String? }
    final class NSWorkspace {
        static let shared = NSWorkspace()
        static let applicationUserInfoKey = "app"
        static let didActivateApplicationNotification = Notification.Name("activation")
        let notificationCenter = NotificationCenter()
        var frontmostApplication: NSRunningApplication?
        var accessibilityDisplayShouldReduceMotion = false
        var modalWindow: NSWindow?
        func activate(_ id: String?) {
            let app = NSRunningApplication(bundleIdentifier: id)
            frontmostApplication = app
            notificationCenter.post(name: Self.didActivateApplicationNotification, object: nil,
                                    userInfo: [Self.applicationUserInfoKey: app])
        }
    }
    static let NSApp = NSWorkspace.shared
    enum AssistiveKeyboard {
        static let bundleID = "keyboard"
        static func ownsCocoaPoint(_ location: Int) -> Bool { location == 2 }
    }
    class NSWindow {
        var parent: NSWindow?, sheetParent: NSWindow?
    }
    final class NSPanel: NSWindow {
        var isVisible = true
        var attachedSheet: NSWindow?
        let windowNumber = 7
        var log = [String]()
        func endSheet(_ sheet: NSWindow) { log.append("sheet"); attachedSheet = nil }
        func orderOut(_ sender: Any?) { log.append("out"); isVisible = false }
    }
    final class NSEvent {
        enum Button { case leftMouseDown, rightMouseDown, otherMouseDown }
        typealias EventTypeMask = Set<Button>
        static var mouseLocation = 0
        var window: NSWindow?, windowNumber = 0
        static var local: ((NSEvent) -> NSEvent?)?
        static var global: ((NSEvent) -> Void)?
        static func addLocalMonitorForEvents(matching: EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any {
            local = handler
            return true
        }
        static func addGlobalMonitorForEvents(matching: EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any {
            global = handler
            return false
        }
        static func removeMonitor(_ token: Any) {
            if token as! Bool { local = nil } else { global = nil }
        }
    }

    var historyIsRunning = false, historyPanelWasKey = false
    var candidates = Set<String>()
    var activationObserver: NSObjectProtocol?
    var localClickMonitor: Any?, outsideClickMonitor: Any?
    var panel: NSPanel? = NSPanel()
    var shelfSlideGeneration = 0, shelfIsSlidingOut = false
    enum Layout { case cards, quick }
    var quickLayout = Layout.cards
    static func mouseIsInside(_ panel: NSPanel) -> Bool { NSEvent.mouseLocation == 1 }
    func invalidatePlainPaste() { panel?.log.append("invalidate") }
    func cancelSearch(on: Layout) { panel?.log.append("search") }
    func captureIfChanged(historyPanelClosing: Bool) { if historyPanelClosing { panel?.log.append("copy") } }
    func removeKeyMonitor() { panel?.log.append("keys") }
    func clearQuickBatchSelection() { panel?.log.append("clear") }
    func shelfDidLeave() { panel?.log.append("left") }
    func slideShelf(_ target: NSPanel, in: Bool) { target.log.append("slide"); shelfIsSlidingOut = true }

    func check(_ suite: TestSuite) {
        let workspace = NSWorkspace.shared
        workspace.activate("first")
        setHistoryRunning(true)
        workspace.activate("second")
        workspace.activate(nil)
        setHistoryRunning(true)
        suite.expect(candidates == ["first", "second"], "repeat start retains seed and all activations")
        historyPanelWasKey = true
        setHistoryRunning(false)
        workspace.activate("third")
        suite.expect(candidates.isEmpty && !historyPanelWasKey, "stop detaches and resets attribution")

        let target = panel!, event = NSEvent()
        target.attachedSheet = NSWindow()
        installDismissMonitors(for: target)
        event.window = NSWindow()
        event.window?.parent = target
        suite.expect(NSEvent.local?(event) === event, "local clicks pass through")
        event.window = nil
        workspace.modalWindow = NSWindow()
        _ = NSEvent.local?(event)
        workspace.modalWindow = nil
        NSEvent.mouseLocation = 1
        NSEvent.global?(event)
        NSEvent.mouseLocation = 2
        NSEvent.global?(event)
        NSEvent.mouseLocation = 0
        event.windowNumber = target.windowNumber
        NSEvent.global?(event)
        workspace.activate(AssistiveKeyboard.bundleID)
        suite.expect(target.log.isEmpty, "owned, modal, inside and assistive clicks leave the panel open")
        event.windowNumber = 0
        NSEvent.global?(event)
        suite.expect(target.log == ["invalidate", "search", "copy", "keys", "sheet", "slide", "clear"]
                     && NSEvent.local == nil && NSEvent.global == nil, "outside dismissal order and monitor teardown")
        target.log = []
        hideHistoryWindow(forPlainPaste: true)
        suite.expect(target.log == ["search", "keys", "clear"], "plain paste preserves request, no duplicate slide")
        target.log = []
        shelfIsSlidingOut = false
        installDismissMonitors(for: target)
        suite.expect(NSEvent.local?(event) === event && target.log.contains("slide"),
                     "outside local click dismisses while passing the event through")
        target.log = []
        workspace.accessibilityDisplayShouldReduceMotion = true
        installDismissMonitors(for: target)
        workspace.activate("outside")
        suite.expect(target.log.suffix(3) == ["out", "left", "clear"] && shelfSlideGeneration == 1,
                     "external activation dismisses immediately with reduced motion")
    }
}
