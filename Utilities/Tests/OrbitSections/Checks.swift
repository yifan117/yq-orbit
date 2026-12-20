// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20 for synthetic section and row tests.

// Keep real SwiftUI builders. Record the requested leaves without mounting any services.
@MainActor
struct PanelProbe {
    final class Events {
        var mounts: [PanelSectionID] = []
        var collapsible: Bool?
        var action: (() -> Void)?
        var cleaned = false
        var focused: PanelSectionID? = .system
        var metric: Metric?
        var host: NSObject?
    }
    enum Metric { case connectedDevices }
    let events = Events()
    let mediaHost = NSObject()
    var focusedSection: PanelSectionID? {
        get { events.focused }
        nonmutating set { events.focused = newValue }
    }
    var selectedMetric: Metric? {
        get { events.metric }
        nonmutating set { events.metric = newValue }
    }
    var showBrightness = true, showMixer = true, showSystem = true, showNetwork = true
    var showDisk = true, showPower = true, showFanControl = true, showWallpaper = true
    struct Focus { var popoverIsVisible = true }
    var panelFocus = Focus()
    var notchSize: CGSize?

    private func mount(_ id: PanelSectionID, _ collapsible: Bool) -> EmptyView {
        events.mounts.append(id)
        events.collapsible = collapsible
        return EmptyView()
    }
    func KeepAwakeCard(collapsible: Bool) -> EmptyView { mount(.keepAwake, collapsible) }
    func BrightnessSection(collapsible: Bool) -> EmptyView { mount(.brightness, collapsible) }
    func mixerOrPrioritySection(collapsible: Bool) -> EmptyView { mount(.mixer, collapsible) }
    func NetworkSection(collapsible: Bool) -> EmptyView { mount(.network, collapsible) }
    func DiskSection(collapsible: Bool) -> EmptyView { mount(.disk, collapsible) }
    func PowerSection(collapsible: Bool) -> EmptyView { mount(.power, collapsible) }
    func FanControlSection(collapsible: Bool) -> EmptyView { mount(.fanControl, collapsible) }
    func QuickControlsSection(collapsible: Bool) -> EmptyView { mount(.controls, collapsible) }
    func QuickTogglesSection(collapsible: Bool) -> EmptyView { mount(.toggles, collapsible) }
    func WallpaperSection(collapsible: Bool) -> EmptyView { mount(.wallpaper, collapsible) }
    func SystemSection(collapsible: Bool, showConnectedDevices: @escaping () -> Void) -> EmptyView {
        events.action = showConnectedDevices
        return mount(.system, collapsible)
    }
    func startCleaning() { events.cleaned = true }
    func UtilitiesSection(mediaHost: NSObject, collapsible: Bool, startCleaning: @escaping () -> Void) -> EmptyView {
        events.host = mediaHost
        events.action = startCleaning
        return mount(.utilities, collapsible)
    }

    static func check(_ suite: TestSuite) {
        let gates: [PanelSectionID: WritableKeyPath<Self, Bool>] = [
            .brightness: \.showBrightness, .mixer: \.showMixer, .system: \.showSystem,
            .network: \.showNetwork, .disk: \.showDisk, .power: \.showPower,
            .fanControl: \.showFanControl, .wallpaper: \.showWallpaper
        ]
        for id in PanelSectionID.allCases {
            var panel = Self()
            _ = panel.section(for: id)
            suite.expect(panel.events.mounts == [id] && panel.events.collapsible == true, "default \(id)")
            if id == .system {
                suite.expect(panel.focusedSection == .system && panel.selectedMetric == nil, "defer navigation")
                panel.events.action?()
                suite.expect(panel.focusedSection == nil && panel.selectedMetric == .connectedDevices, "devices")
            }
            if id == .utilities {
                suite.expect(panel.events.host === panel.mediaHost && !panel.events.cleaned, "reuse media host")
                panel.events.action?()
                suite.expect(panel.events.cleaned, "forward cleaning action")
            }
            panel.events.action = nil
            for gate in gates.values {
                panel.events.mounts = []
                panel[keyPath: gate] = false
                _ = panel.section(for: id, collapsible: false)
                let hidden = gates[id] == gate
                suite.expect(panel.events.mounts == (hidden ? [] : [id]), "\(id) with \(gate) off")
                if !hidden { suite.expect(panel.events.collapsible == false, "expanded \(id)") }
                panel[keyPath: gate] = true
                panel.events.action = nil
            }
        }
        for enabled in [true, false] {
            var fan = Self()
            fan.showFanControl = enabled
            fan.panelFocus.popoverIsVisible = false
            _ = fan.section(for: .fanControl)
            suite.expect(fan.events.mounts.isEmpty, "closed popover detaches fan editor")
            fan.notchSize = CGSize(width: 300, height: 240)
            _ = fan.section(for: .fanControl)
            suite.expect(fan.events.mounts == (enabled ? [.fanControl] : []), "embedded fan editor")
        }
    }
}

@MainActor
struct ToolProbe {
    var showUninstaller = false, showCleanerPanel = false, showURLCleaner = false
    var showHomebrewPanel = false, showMediaPanel = false, showClipboardPanel = false
    var showRecentCapturesPanel = false, showWindowLayoutPanel = false
    var showAppUpdatesPanel = false, showPortManagerPanel = false

    static func check(_ suite: TestSuite) {
        let priority: [(WritableKeyPath<Self, Bool>, SettingsPage)] = [
            (\.showUninstaller, .uninstaller), (\.showCleanerPanel, .cleaner),
            (\.showURLCleaner, .urlCleaner), (\.showHomebrewPanel, .homebrew),
            (\.showMediaPanel, .media), (\.showClipboardPanel, .clipboard),
            (\.showRecentCapturesPanel, .screenshot), (\.showWindowLayoutPanel, .windowLayout),
            (\.showAppUpdatesPanel, .appUpdates), (\.showPortManagerPanel, .portManager)
        ]
        var tools = Self()
        suite.expect(tools.hostedSettingsPage == nil, "list has no destination")
        for (flag, page) in priority.reversed() {
            tools[keyPath: flag] = true
            suite.expect(tools.hostedSettingsPage == page, "\(page) wins over later tools")
        }
        for (flag, page) in priority {
            tools = Self()
            tools[keyPath: flag] = true
            suite.expect(tools.hostedSettingsPage == page, "individual route for \(page)")
        }
    }
}

@MainActor
final class RowProbe {
    let title = "Tool", caption = "Detail", systemImage = "star"
    var badge: String?, shortcutHint: String?, visibility: Binding<Bool>?
    var isEditing = false, showsDragHandle = true, needsAttention = false, captionStaysVisible = false
    private var leaves: [String] = []
    private var hideBinding: Binding<Bool>?

    func Image(systemName: String) -> SwiftUI.Image {
        leaves.append(systemName)
        return SwiftUI.Image(systemName: systemName)
    }
    func Text(_ text: String) -> SwiftUI.Text {
        leaves.append(text)
        return SwiftUI.Text(text)
    }
    func PanelDragHandle() -> EmptyView { leaves.append("drag"); return EmptyView() }
    func PanelBetaBadge(text: String) -> EmptyView { leaves.append(text); return EmptyView() }
    func PanelHiddenBadge() -> EmptyView { leaves.append("hidden"); return EmptyView() }
    func PanelInlineHideButton(isVisible: Binding<Bool>) -> EmptyView {
        hideBinding = isVisible
        leaves.append("hide")
        return EmptyView()
    }

    func check(_ suite: TestSuite) {
        func expect(_ extras: [String], chevron: Bool = false) {
            leaves = []
            hideBinding = nil
            _ = rowContent(showChevron: chevron)
            let expected = [title, systemImage] + extras
            suite.expect(leaves.sorted() == expected.sorted(), "expected \(expected), got \(leaves)")
        }
        expect(["chevron.right"], chevron: true)
        shortcutHint = "⌘K"
        badge = "Beta"
        needsAttention = true
        expect(["Beta", "Detail", "⌘K"])
        needsAttention = false
        captionStaysVisible = true
        expect(["Beta", "Detail", "⌘K", "chevron.right"], chevron: true)
        captionStaysVisible = false
        badge = nil
        isEditing = true
        expect(["drag", "Detail", "⌘K"])
        var visible = false
        visibility = Binding(get: { visible }, set: { visible = $0 })
        expect(["drag", "Detail", "hidden", "hide"], chevron: true)
        hideBinding?.wrappedValue = true
        suite.expect(visible, "inline button edits the original binding")
        showsDragHandle = false
        expect(["Detail", "hide"])
        isEditing = false
        visible = false
        expect(["⌘K", "chevron.right"], chevron: true)
    }
}

@MainActor
func runChecks() {
    let suite = TestSuite()
    PanelProbe.check(suite)
    ToolProbe.check(suite)
    RowProbe().check(suite)
    suite.finish()
}
