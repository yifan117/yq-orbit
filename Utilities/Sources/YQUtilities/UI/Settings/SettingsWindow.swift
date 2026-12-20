// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import AppKit

/// Handles side buttons before the hosted SwiftUI controls can consume them.
class SettingsWindow: NSWindow {
    var router = SettingsRouter.shared
    // The app supplies capture state without making the window own a global input service.
    var isMouseButtonCaptureActive: () -> Bool = { false }
    private var navigationButtons: Set<Int> = []

    static func navigationMenu(language: AppLanguage) -> NSMenu {
        let strings = SettingsNavigationStrings.localized(language)
        let menu = NSMenu(title: strings.go)
        // The commands other apps declare for Back and Forward, so the key macOS
        // moves them to on this keyboard is the one the side buttons look for.
        menu.addItem(NSMenuItem(title: strings.back, action: #selector(goBack(_:)),
                                keyEquivalent: MouseNavigationSupport.commandCharacter(for: .back)))
        menu.addItem(NSMenuItem(title: strings.forward, action: #selector(goForward(_:)),
                                keyEquivalent: MouseNavigationSupport.commandCharacter(for: .forward)))
        menu.items.first?.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        menu.items.last?.image = NSImage(systemSymbolName: "chevron.forward", accessibilityDescription: nil)
        return menu
    }

    /// The Go item for a direction, wherever `navigationMenu` sits in `mainMenu`.
    static func navigationItem(for direction: MouseNavigationDirection, in mainMenu: NSMenu) -> NSMenuItem? {
        let action = direction == .back ? #selector(goBack(_:)) : #selector(goForward(_:))
        for menu in mainMenu.items.compactMap(\.submenu) {
            if let item = menu.items.first(where: { $0.action == action }) { return item }
        }
        return nil
    }

    private var canNavigate: Bool {
        isKeyWindow && attachedSheet == nil && NSApp.modalWindow == nil && !isMouseButtonCaptureActive()
    }

    private func isPageVisible(_ page: SettingsPage) -> Bool {
        FeatureVisibilitySupport.isPageVisible(page, isAvailable: { $0.isAvailable })
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(goBack(_:)): return canNavigate && router.canGoBack(isPageVisible: isPageVisible)
        case #selector(goForward(_:)): return canNavigate && router.canGoForward(isPageVisible: isPageVisible)
        default: return super.validateMenuItem(menuItem)
        }
    }

    @objc func goBack(_ sender: Any?) {
        guard canNavigate else { return }
        router.goBack(isPageVisible: isPageVisible)
    }

    @objc func goForward(_ sender: Any?) {
        guard canNavigate else { return }
        router.goForward(isPageVisible: isPageVisible)
    }

    override func sendEvent(_ event: NSEvent) {
        if !handlesNavigation(event) { super.sendEvent(event) }
    }

    private func handlesNavigation(_ event: NSEvent) -> Bool {
        // Only a down event starts ownership. Focus may change before
        // release, so drag and up follow the recorded button alone.
        switch event.type {
        case .otherMouseDragged: return navigationButtons.contains(event.buttonNumber)
        case .otherMouseUp: return navigationButtons.remove(event.buttonNumber) != nil
        case .otherMouseDown: break
        default: return false
        }
        let number = Int64(event.buttonNumber)
        guard canNavigate, let action = MouseNavigationSupport.direction(forButtonNumber: number),
              !RadialMenuSupport.claimsMouseButton(number),
              !MouseButtonShortcutSupport.claimsButton(number) else { return false }
        navigationButtons.insert(event.buttonNumber)
        if action == .back { goBack(nil) } else { goForward(nil) }
        return true
    }
}
