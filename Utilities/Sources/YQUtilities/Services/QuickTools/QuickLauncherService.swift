// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Shared outside-click handling and consolidated deferred commands.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Everything the quick launcher can hold. Raw values are storage ids for
/// the user's order and hidden set.
enum QuickLauncherItem: String, PanelOrderItem, Identifiable {
    // Case order is the default grid order; the cleaner comes second, right
    // after Keep awake, by the owner's decision. Saved orders are untouched
    // (a case added later joins a saved order at the end).
    case keepAwake, cleaner, toggles, micMute, screenOCR, colorPicker, clipboard, windowLayout,
         cleaning, homebrew, media, urlCleaner, uninstaller, screenshot, screenRecorder,
         cameraPreview, scratchpad

    var id: String { rawValue }

    /// The hub feature behind the tile; off in the hub removes it from the
    /// grid, the hidden list and edit mode until it returns.
    var feature: AppFeature {
        switch self {
        case .keepAwake: return .keepAwake
        case .cleaner: return .cleaner
        case .toggles: return .quickToggles
        case .micMute: return .micMute
        case .screenOCR: return .screenOCR
        case .colorPicker: return .colorPicker
        case .clipboard: return .clipboardHistory
        case .windowLayout: return .windowLayout
        case .cleaning: return .cleaningMode
        case .homebrew: return .homebrew
        case .media: return .mediaTools
        case .urlCleaner: return .urlCleaner
        case .uninstaller: return .uninstaller
        case .screenshot: return .screenshot
        case .screenRecorder: return .screenRecorder
        case .cameraPreview: return .cameraPreview
        case .scratchpad: return .scratchpad
        }
    }
}

/// The floating quick panel: a small, pretty launcher with the user's
/// favorite tools, summoned from anywhere with a global shortcut (⌃⌘V by
/// default; V for YQUtilities). Fully customizable in place: items can be
/// hidden, brought back and reordered by dragging.
final class QuickLauncherService: ObservableObject {
    static let shared = QuickLauncherService()

    static let columns = 3

    @Published private(set) var shortcutRegistrationFailed = false
    @Published var isEditing = false
    /// The tile whose inline options card is open in edit mode. Lives here
    /// (not in the view) so the Esc key monitor can close the card first,
    /// before leaving edit mode and before hiding the panel.
    @Published var editingOptionsItem: QuickLauncherItem?
    /// A utility view (Homebrew, Uninstaller…) currently hosted INSIDE the
    /// launcher, replacing the grid. Everything happens in this panel; the
    /// menu bar popover is never involved.
    @Published private(set) var activeUtility: QuickLauncherItem?
    @Published private(set) var selectedIndex: Int?
    /// Where the keyboard moved the selection, which the island's rail
    /// scrolls to. Hover clears it: centering a hovered tile slid the next
    /// one under the pointer, and the rail kept scrolling by itself.
    @Published private(set) var keyboardIndex: Int?
    @Published private(set) var presentationID = UUID()
    @Published private(set) var hiddenItemsRaw: String = UserDefaults.standard.string(
        forKey: DefaultsKey.quickLauncherHiddenItems) ?? ""

    private let hotkey = QuickToolHotkey(id: 14)
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private let clicks = QuickPanelClicks()
    private var activationObserver: NSObjectProtocol?

    private init() {
        hotkey.onPress = { [weak self] in self?.toggle() }
    }

    func syncWithPreferences() {
        let enabled = AppFeature.quickLauncher.isAvailable
            && UserDefaults.standard.bool(forKey: DefaultsKey.quickLauncherShortcutEnabled)
        let shortcut = GlobalShortcut.saved(for: DefaultsKey.quickLauncherShortcut,
                                            fallback: .quickLauncherDefault)
        shortcutRegistrationFailed = !hotkey.sync(enabled: enabled, shortcut: shortcut,
                                                  storageKey: DefaultsKey.quickLauncherShortcut)
    }

    func suspend() {
        hotkey.unregister()
        hide()
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    // MARK: - Items

    var visibleItems: [QuickLauncherItem] { items(hidden: false) }
    var hiddenItems: [QuickLauncherItem] { items(hidden: true) }

    private func items(hidden: Bool) -> [QuickLauncherItem] {
        let ids = QuickToolsSupport.hiddenIDs(from: hiddenItemsRaw)
        return orderedItems.filter { ids.contains($0.rawValue) == hidden }
    }

    private var orderedItems: [QuickLauncherItem] {
        PanelLayout.itemOrder(QuickLauncherItem.self, key: DefaultsKey.quickLauncherItemOrder)
            .filter { $0.feature.isAvailable }
    }

    var itemOrderBinding: Binding<[QuickLauncherItem]> {
        Binding {
            self.orderedItems
        } set: { newValue in
            PanelLayout.setItemOrder(newValue, key: DefaultsKey.quickLauncherItemOrder)
            self.objectWillChange.send()
        }
    }

    func setHidden(_ item: QuickLauncherItem, _ hidden: Bool) {
        var ids = QuickToolsSupport.hiddenIDs(from: hiddenItemsRaw)
        if hidden {
            ids.insert(item.rawValue)
            // Hiding the tile whose options card is open would orphan the
            // card below a grid that no longer shows its owner.
            if editingOptionsItem == item { editingOptionsItem = nil }
        } else {
            ids.remove(item.rawValue)
        }
        hiddenItemsRaw = QuickToolsSupport.serializeHiddenIDs(ids)
        UserDefaults.standard.set(hiddenItemsRaw, forKey: DefaultsKey.quickLauncherHiddenItems)
        clampSelection()
    }

    // MARK: - Presentation

    func toggle() {
        if NotchService.shared.openQuickPanel(toggle: true) { return }
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if NotchService.shared.openQuickPanel() { return }
        let panel = ensurePanel()
        prepareForPresentation()
        position(panel)
        installMonitors(for: panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            panel.animator().alphaValue = 1
        }
    }

    /// Both destinations start with usable keyboard navigation. A utility that
    /// is still installed keeps its working state when the island is reopened.
    func prepareForPresentation() {
        refreshAvailability()
        presentationID = UUID()
        isEditing = false
        editingOptionsItem = nil
        selectedIndex = visibleItems.isEmpty ? nil : 0
        keyboardIndex = selectedIndex
    }

    func refreshAvailability() {
        if let activeUtility, !activeUtility.feature.isAvailable { self.activeUtility = nil }
        if let editingOptionsItem, !editingOptionsItem.feature.isAvailable { self.editingOptionsItem = nil }
        clampSelection()
    }

    func hide() {
        if NotchService.shared.expanded, NotchService.shared.selected == .tools { NotchService.shared.collapse() }
        removeMonitors()
        isEditing = false
        editingOptionsItem = nil
        activeUtility = nil
        panel?.orderOut(nil)
    }

    func closeUtility() {
        activeUtility = nil
    }

    /// Hands key focus back after a modal dialog ran on top of the launcher
    /// (choosing a file in Media, for example), so Esc and the keyboard
    /// shortcuts keep working without an extra click.
    func refocusAfterModal() {
        if NotchService.shared.expanded, NotchService.shared.selected == .tools {
            NotchService.shared.presentationWindow?.makeKey(); return
        }
        guard let panel, panel.isVisible else { return }
        panel.makeKey()
    }

    /// The single owner of the dismissal policy: the bare grid behaves like a
    /// transient HUD, but with a utility hosted inside the launcher is a
    /// working window that must survive its own dialogs, admin prompts and
    /// clicks in other apps (dragging a file into Media). Every dismissal
    /// trigger consults this, so a future one cannot forget the rule.
    private var dismissesOnOutsideInteraction: Bool {
        // Edit mode counts as a working window too: the clamshell toggle in
        // the Keep awake options card can raise an admin password prompt,
        // and that prompt's activation must not tear the launcher down.
        activeUtility == nil && !isEditing
    }

    /// Re-fits the panel to its content when the grid gives way to a hosted
    /// utility (and back), keeping the top edge and horizontal center still.
    func refreshPanelLayout() {
        guard let panel, panel.isVisible else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            self.fit(panel, opening: false)
        }
    }

    // MARK: - Actions

    func activateSelection() {
        if let selectedIndex { activate(at: selectedIndex) }
    }

    func activate(at index: Int) {
        let items = visibleItems
        guard items.indices.contains(index) else { return }
        run(items[index])
    }

    func moveSelection(_ direction: QuickToolsSupport.GridDirection,
                       flow: QuickToolsSupport.GridFlow = .rows(columns: QuickLauncherService.columns)) {
        let count = visibleItems.count
        guard count > 0 else { return }
        selectedIndex = QuickToolsSupport.gridIndex(after: selectedIndex ?? 0,
                                                    count: count,
                                                    flow: flow,
                                                    direction: direction)
        keyboardIndex = selectedIndex
    }

    /// The pointer's selection. The hovered tile is already in view, so the
    /// rail stays where it is.
    func select(_ item: QuickLauncherItem) {
        selectedIndex = visibleItems.firstIndex(of: item)
        keyboardIndex = nil
    }

    func run(_ item: QuickLauncherItem) {
        guard !isEditing, item.feature.isAvailable else { return }
        func launch(after delay: Double = 0.15, _ action: @escaping () -> Void) {
            hide()
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
        }
        switch item {
        case .windowLayout, .homebrew, .media, .urlCleaner, .uninstaller, .cleaner, .toggles:
            activeUtility = item
        case .keepAwake: KeepAwakeManager.shared.toggle()
        case .micMute: MicMuteService.shared.toggle()
        case .clipboard: launch(after: 0.1) { ClipboardHistoryService.shared.showHistoryWindow() }
        case .cleaning: launch(after: 0.1) { CleaningModeManager.shared.activate() }
        case .cameraPreview:
            if CameraPreviewService.shared.showInNotchIfEnabled() { hide() }
            else { launch { CameraPreviewService.shared.show() } }
        case .screenOCR: launch { ScreenTextService.shared.capture() }
        case .screenshot: launch { ScreenshotService.shared.capture() }
        case .screenRecorder:
            launch {
                ScreenRecorderService.shared.toggle()
            }
        case .colorPicker: launch { ColorSamplerService.shared.pick() }
        case .scratchpad: launch { ScratchpadService.shared.show() }
        }
    }

    private func clampSelection() {
        let count = visibleItems.count
        guard count > 0 else {
            selectedIndex = nil
            return
        }
        selectedIndex = min(selectedIndex ?? 0, count - 1)
    }

    // MARK: - Panel

    /// Borderless panels refuse key status by default, and the launcher needs
    /// it for arrows, digits and Esc. Borderless also removes the invisible
    /// title-bar strip that would swallow clicks on the header controls.
    private final class KeyableLauncherPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = KeyableLauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 380),
                                         styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered,
                                         defer: false)
        panel.title = AppInfo.name
        panel.isReleasedWhenClosed = false
        // Item drag-to-reorder needs the mouse drag for itself; a background-
        // movable window would win the gesture and drag the whole panel.
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingController(rootView: QuickLauncherView())
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        self.panel = panel
        return panel
    }

    /// Spotlight-style placement: centered on the screen with the mouse,
    /// a bit above the middle so the eyes land on it naturally.
    private func position(_ panel: NSPanel) {
        fit(panel, opening: true)
    }

    private func fit(_ panel: NSPanel, opening: Bool) {
        let view = panel.contentViewController?.view
        view?.layoutSubtreeIfNeeded()
        let size = view?.fittingSize ?? (opening ? NSSize(width: 420, height: 380) : panel.frame.size)
        let screen = NSScreen.pointerVisibleFrame
        let reference = opening ? screen : panel.frame
        let left = reference.midX - size.width / 2
        let bottom = opening ? screen.minY + (screen.height - size.height) * 0.62 : reference.maxY - size.height
        let origin = CGPoint(x: max(screen.minX + 16, min(left, screen.maxX - size.width - 16)),
                             y: max(screen.minY + 16, bottom))
        panel.setFrame(NSRect(origin: origin, size: size), display: true, animate: !opening)
    }

    // MARK: - Monitors

    func handlePanelKey(_ event: NSEvent,
                        flow: QuickToolsSupport.GridFlow = .rows(columns: QuickLauncherService.columns)) -> NSEvent? {
        let key = Int(event.keyCode)
        if key == kVK_Escape {
            guard (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            switch (activeUtility, editingOptionsItem, isEditing) {
            case (.some, _, _): activeUtility = nil
            case (_, .some, _): editingOptionsItem = nil
            case (_, _, true): isEditing = false
            default: hide()
            }
            return nil
        }
        guard !isEditing, activeUtility == nil,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
        let arrows: [Int: QuickToolsSupport.GridDirection] = [
            kVK_LeftArrow: .left, kVK_RightArrow: .right, kVK_UpArrow: .up, kVK_DownArrow: .down
        ]
        if let direction = arrows[key] {
            moveSelection(direction, flow: flow)
        } else if key == kVK_Return || key == kVK_ANSI_KeypadEnter {
            activateSelection()
        } else if let slot = Self.digitIndex(for: event.keyCode) {
            activate(at: slot)
        } else {
            return event
        }
        return nil
    }

    private func installMonitors(for panel: NSPanel) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, event.window === panel else { return event }
            return self.handlePanelKey(event)
        }
        clicks.install(on: panel, enabled: { [weak self] in
            self?.dismissesOnOutsideInteraction == true
        }, dismiss: { [weak self] in self?.hide() })
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  self.dismissesOnOutsideInteraction,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  app.bundleIdentifier != AssistiveKeyboard.bundleID
            else { return }
            self.hide()
        }
    }

    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        clicks.remove()
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    private static func digitIndex(for keyCode: UInt16) -> Int? {
        let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                      kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        let keypad = [kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
                      kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        return digits.firstIndex(of: Int(keyCode)) ?? keypad.firstIndex(of: Int(keyCode))
    }
}

/// Both floating editors exempt the resize border and the Accessibility Keyboard.
/// Evaluate dismissal permission at click time so a modal can take over in place.
final class QuickPanelClicks {
    private var monitors = [Any]()

    func install(on panel: NSPanel, enabled: @escaping () -> Bool, dismiss: @escaping () -> Void) {
        remove()
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let check: (NSEvent, Bool) -> Void = { [weak panel] event, global in
            guard let panel, panel.isVisible, enabled() else { return }
            let belongs = global ? event.windowNumber == panel.windowNumber : event.window === panel
            guard !belongs, !panel.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) else { return }
            if global && AssistiveKeyboard.ownsCocoaPoint(NSEvent.mouseLocation) { return }
            dismiss()
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: buttons) { event in
            check(event, false)
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: buttons) { check($0, true) }
        monitors = [local, global].compactMap { $0 }
    }

    func remove() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }
}
