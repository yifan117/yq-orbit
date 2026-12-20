// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitAnchorsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Panel = MenuPanelRecoveryTests
        let previousWorkspace = Panel.NSWorkspace.shared
        let previousQueue = Panel.DispatchQueue.main
        let previousFocus = Panel.MenuPanelFocus.shared
        defer {
            Panel.NSWorkspace.shared = previousWorkspace
            Panel.DispatchQueue.main = previousQueue
            Panel.MenuPanelFocus.shared = previousFocus
        }
        Panel.NSWorkspace.shared = Panel.NSWorkspace()
        let queue = Panel.Queue()
        Panel.DispatchQueue.main = queue
        Panel.MenuPanelFocus.shared = Panel.MenuPanelFocus()
        for shown in [false, true] {
            let host = Panel.Host()
            host.statusController.setMicBadgeHeld(true)
            host.beginPanelActivationTracking()
            var button: Panel.NSStatusBarButton? = Panel.NSStatusBarButton()
            host.switchMetricPopover(to: "cpu", anchoredTo: button!, anchorRect: .zero)
            button = nil
            host.popover.isShown = shown
            queue.drainDelayed()
            suite.expect(!host.popoverIsSwitchingAnchor && !Panel.MenuPanelFocus.shared.switching
                         && Panel.MenuPanelFocus.shared.request == nil,
                         "a lost metric button ends the switch without a focus request")
            suite.expect(host.statusController.held == shown && host.activationTracking == shown,
                         "a competing presentation keeps its badge and activation tracking")
            host.endPanelActivationTracking()
        }
        let button = Panel.NSStatusBarButton()
        var owner: Panel.Host? = Panel.Host()
        owner?.switchMetricPopover(to: "cpu", anchoredTo: button, anchorRect: .zero)
        owner = nil
        queue.drainDelayed()
        suite.expect(!Panel.MenuPanelFocus.shared.switching && Panel.MenuPanelFocus.shared.request == nil,
                     "a vanished owner releases the shared switch without presenting")
    }
}
