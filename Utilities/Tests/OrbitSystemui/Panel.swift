// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

final class DispatchQueue {
    static let main = DispatchQueue(), background = DispatchQueue()
    enum Priority { case utility }
    static func global(qos: Priority) -> DispatchQueue { background }
    var jobs: [() -> Void] = []
    func async(execute: @escaping () -> Void) { jobs.append(execute) }
    func asyncAfter(deadline: DispatchTime, execute: @escaping () -> Void) { jobs.append(execute) }
    func drain() { while !jobs.isEmpty { jobs.removeFirst()() } }
}

final class Panel {
    final class NSScreen {
        static var screens: [NSScreen] = []
        static var withMenuBar: NSScreen? { screens.first }
        let frame: NSRect
        init(_ y: CGFloat) { frame = NSRect(x: 0, y: y, width: 500, height: 300) }
    }
    struct Window { var frame: NSRect; var screen: NSScreen? }
    final class NSStatusBarButton {
        var window: Window?
        let bounds = NSRect(x: 0, y: 0, width: 40, height: 20)
        func mainItemAnchorRect() -> NSRect { bounds }
        func localPoint(_ point: NSPoint, on screen: NSScreen, in button: NSStatusBarButton) -> NSPoint? { local }
        var local: NSPoint?
    }
    var statusController: NSStatusBarButton! = NSStatusBarButton()
    var freshStatusClick: NSPoint?
    func statusButtonMidX(_ button: NSStatusBarButton, in rect: NSRect? = nil) -> CGFloat? { button.window?.frame.midX }

    enum NotchSupport { static func routesAppPanel() -> Bool { true } }
    final class NotchService {
        static let shared = NotchService()
        var acceptsSystemFeedback = true, toggled = false
        func openAppPanel(toggle: Bool) { toggled = toggle }
    }
    final class MenuPanelFocus {
        static let shared = MenuPanelFocus()
        var activeMetric: Int? = 1
        var resets = 0
        func showNormalPanel() { activeMetric = nil; resets += 1 }
    }
    struct Popover { var isShown = true }
    var popover = Popover()
    var popoverIsOpen: Bool { popover.isShown }
    var activeMetricReading: Int? = 1
    var actions: [String] = []
    func togglePopover(anchorRect: NSRect?) { actions.append(anchorRect == statusController.bounds ? "toggle" : "bad") }
    func reanchorMainPopover() { actions.append("move") }

    final class NSRunningApplication {
        static let current = NSRunningApplication(1)
        let processIdentifier: pid_t
        var isTerminated = false, accepts = false
        var attempts: [String] = []
        init(_ pid: pid_t) { processIdentifier = pid }
        func activate(from: NSRunningApplication, options: [Int]) -> Bool { attempts.append("direct"); return accepts }
        func activate(options: [Int]) -> Bool { attempts.append("fallback"); return true }
    }
    enum ActivationHandoff {
        static func yield(to source: NSRunningApplication) { source.attempts.append("yield") }
    }
    final class NSWorkspace {
        static let shared = NSWorkspace()
        var frontmostApplication: NSRunningApplication? = .current
    }
    let NSApp = (keyWindow: Optional<Int>.none, modalWindow: Optional<Int>.none)
    var switchSpace = false
    func handbackWouldSwitchDesktop(to pid: pid_t) -> Bool { switchSpace }

    enum AppInfo { static var isBeta = false }
    var winner = ""
    func offer(_ intro: String) -> Bool { actions.append(intro); return winner == intro }
    func showWhatsNewIfNeeded() -> Bool { offer("new") }
    func showUpdateHighlightsIfNeeded() -> Bool { offer("highlights") }
    func showSupportUpdateIntroIfNeeded() -> Bool { offer("support") }
    func showUpdateShowcaseIntroIfNeeded() -> Bool { offer("showcase") }
    func showBrightnessUpdatePromptIfNeeded() { actions.append("brightness") }

    func check(_ suite: TestSuite) {
        let first = NSScreen(0), second = NSScreen(300), button = statusController!
        NSScreen.screens = [first, second]
        button.window = Window(frame: NSRect(x: 100, y: 570, width: 40, height: 20), screen: first)
        suite.expect(statusScreen(for: button) === second, "window intersection wins over reported display")
        suite.expect(correctedPopoverMidX(for: button, in: nil, on: second) == nil, "no click leaves anchor alone")
        freshStatusClick = NSPoint(x: 164, y: 290)
        suite.expect(statusScreen(for: button) === first, "click identifies vertically replicated menu")
        suite.expect(correctedPopoverMidX(for: button, in: nil, on: first) == nil, "hit slack is inclusive")
        freshStatusClick?.x = 165
        suite.expect(correctedPopoverMidX(for: button, in: nil, on: first) == 165, "whole button drift")
        button.local = NSPoint(x: 64, y: 0)
        suite.expect(correctedPopoverMidX(for: button, in: button.bounds, on: first) == nil, "one point never falls through")
        button.local?.x = 63
        suite.expect(correctedPopoverMidX(for: button, in: button.bounds, on: first) == 122, "preserve reading offset")

        freshStatusClick = NSPoint(x: -10, y: -10)
        button.window = Window(frame: NSRect(x: -300, y: 0, width: 40, height: 20), screen: second)
        suite.expect(statusScreen(for: button) === second, "offscreen window retains its display")
        button.window = nil
        suite.expect(statusScreen(for: button) === first, "missing window uses bar display")

        let focus = MenuPanelFocus.shared
        toggleMainPopover()
        suite.expect(NotchService.shared.toggled && activeMetricReading == 1, "notch owns toggle")
        NotchService.shared.acceptsSystemFeedback = false
        toggleMainPopover()
        suite.expect(actions.isEmpty && activeMetricReading == nil && focus.resets == 1, "reading collapse precedes movement")
        focus.activeMetric = 2
        DispatchQueue.main.drain()
        suite.expect(actions.isEmpty, "new metric supersedes old move")
        toggleMainPopover()
        DispatchQueue.main.drain()
        toggleMainPopover()
        popover.isShown = false
        toggleMainPopover()
        suite.expect(actions == ["move", "toggle", "toggle"] && focus.resets == 3, "open main toggles without focus reset")

        let app = NSRunningApplication(2)
        returnActivation(to: app, after: .action)
        returnActivation(to: app, after: .escape)
        suite.expect(app.attempts.isEmpty && DispatchQueue.main.jobs.count == 1, "only dismissals queue a handoff")
        switchSpace = true
        DispatchQueue.main.drain()
        suite.expect(app.attempts.isEmpty, "desktop checked at handoff")
        switchSpace = false
        returnActivation(to: app, after: .statusItem)
        DispatchQueue.main.drain()
        suite.expect(app.attempts == ["yield", "direct", "fallback"], "failed activation retries once")
        app.attempts = []
        app.accepts = true
        returnActivation(to: app, after: .escape)
        DispatchQueue.main.drain()
        suite.expect(app.attempts == ["yield", "direct"], "successful activation stops immediately")

        for beta in [false, true] {
            AppInfo.isBeta = beta
            let order = ["new", "highlights"] + (beta ? [] : ["support", "showcase"]) + ["brightness"]
            for index in order.indices {
                actions = []
                winner = order[index]
                presentUpdateIntros()
                suite.expect(actions == Array(order[...index]), "stop at first eligible intro \(winner), beta \(beta)")
            }
        }
    }
}
