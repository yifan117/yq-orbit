// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.
import SwiftUI

// Evaluate lazy content eagerly and record actions without mounting any views.
var events: [String] = []
var buttons: [() -> Void] = []
var switches: [String: Binding<Bool>] = [:]
var changes: [String: (Bool, Bool) -> Void] = [:]
func mark(_ event: String) -> EmptyView {
    events.append(event)
    return EmptyView()
}
func reset() {
    events = []
    buttons = []
    switches = [:]
    changes = [:]
}
@propertyWrapper final class Cell<T> {
    var wrappedValue: T
    init(wrappedValue: T) { self.wrappedValue = wrappedValue }
    var projectedValue: Binding<T> {
        Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
    }
}
@dynamicMemberLookup struct Words {
    subscript(dynamicMember name: String) -> String { name }
}
struct Language { let s = Words(), language = "test" }
enum FeatureStrings {
    static func brightness(_ l: String) -> Words { Words() }
    static func recorder(_ l: String) -> Words { Words() }
    static func cpuCores(_ l: String) -> Words { Words() }
    static func batteryTime(_ l: String) -> Words { Words() }
    static func connectedDevices(_ l: String) -> Words { Words() }
    static func mouseClickDebounce(_ l: String) -> Words { Words() }
}
enum AppFeature {
    case monitorCPU, monitorGPU, monitorMemory, connectedDevices, mixer
    case brightness, radialMenu, windowLayout, commandBar, scrollInverter, scrollHorizontal, scrollZoom
    static var hidden: Set<Self> = []
    var isAvailable: Bool { !Self.hidden.contains(self) }
}
#if !NATIVE
struct ForEach: View {
    var body: some View { EmptyView() }
    init<T, ID: Hashable, V: View>(_ items: [T], id: KeyPath<T, ID>, @ViewBuilder content: (T) -> V) {
        precondition(Set(items.map { $0[keyPath: id] }).count == items.count)
        for item in items { _ = content(item) }
    }
    init<T: Identifiable, V: View>(_ items: [T], @ViewBuilder content: (T) -> V) {
        self.init(items, id: \.id, content: content)
    }
}
struct Toggle: View {
    let name: String
    var body: some View { EmptyView() }
    init(_ title: String, isOn: Binding<Bool>) {
        name = title
        switches[title] = isOn
        events.append(title)
    }
    func labelsHidden() -> Self { self }
    func onChange(of: Bool, _ callback: @escaping (Bool, Bool) -> Void) -> Self {
        changes[name] = callback
        return self
    }
}
struct Button: View {
    var body: some View { EmptyView() }
    init<V: View>(role: ButtonRole? = nil, action: @escaping () -> Void, @ViewBuilder label: () -> V) {
        events.append(role == .destructive ? "destructive" : "button")
        buttons.append(action)
        _ = label()
    }
}
struct DisclosureGroup: View {
    var body: some View { EmptyView() }
    init<V: View>(_ title: String, @ViewBuilder content: () -> V) {
        events.append(title)
        _ = content()
        events.append("end")
    }
}
#endif

func SettingsCard<V: View>(title: String? = nil, @ViewBuilder content: () -> V) -> V { content() }
func SettingsRow<V: View>(symbol: String, title: String, caption: String?, @ViewBuilder content: () -> V) -> V { content() }
func DisclosureHeaderRow<V: View>(isExpanded: Binding<Bool>, @ViewBuilder content: () -> V) -> V { content() }
let settingsRowTextInset: CGFloat = 38
enum PanelSectionID: String {
    case system, disk, network, power, mixer
    static var visible: Set<Self> = [.system, .power, .mixer]
    var isAvailable: Bool { Self.visible.contains(self) }
    func title(_ s: Words) -> String { rawValue }
}
enum PowerSampler { static var hasInternalBattery = false }
enum MenuBarMetric: String {
    case cpu, gpu, memory, peripheralBattery
    var symbolName: String { rawValue }
}
func MonitorTokenOption(symbol: String, title: String, isOn: Binding<Bool>) -> EmptyView {
    switches[title] = isOn
    return EmptyView()
}
enum BrightnessSupport { enum KeyStep { case standard, half, quarter } }
struct Display: Identifiable { let id: Int, label: String, isActive: Bool, audio: Int? }
final class Service {
    var displays: [Display] = []
    var displayControlFailure: String?
    var brightnessOSDSupported = false, accessibility = false, isRunning = true, isBusy = false
    var modifiers = 0
    func syncWithPreferences() { events.append("sync") }
    func requestAccessibility() { events.append("permission") }
    var refusedRowShortcutKeys = Set<String>()
    func rowShortcutTakeOverOffer(_ key: GlobalShortcut, for entry: CommandBarEntry) -> Bool { key == .reserved }
    func setRowShortcut(_ key: GlobalShortcut?, for entry: CommandBarEntry) -> String? {
        events.append(entry.stableKey + (key == nil ? "-clear" : "-save"))
        return key == nil ? "failed" : nil
    }
}
enum Permission { case accessibility }
enum Scope { case scrollDirection }
func MouseExceptionsList(scope: Scope) -> EmptyView { mark("exceptions") }
func PermissionRow(kind: Permission) -> EmptyView { mark("grant") }
func MonitorVolumeKeyControls(strings: Words) -> EmptyView { mark("volumeKeys") }
func MonitorSpeakerVolumeRow(displayName: String, audio: Int, strings: Words, compact: Bool) -> EmptyView {
    mark("speaker-" + displayName)
}
func displayControlFailureText(_ failure: String, strings: Words) -> String { events.append(failure); return failure }
func DisplayBrightnessShortcutControls(showsSettingsRow: Bool = false, showsShortcutRows: Bool = true) -> EmptyView {
    mark(showsSettingsRow ? "settings" : "display")
}
typealias HomebrewPopularity = Int
enum GlobalShortcut { case commandBarDefault, reserved, custom }
struct CommandBarEntry { let title: String, stableKey: String }
var recorder: ShortcutRecorderButton?
struct ShortcutRecorderButton: View {
    let shortcut: GlobalShortcut, isEnabled: Bool, waitingTitle: String, emptyTitle: String?
    let clearAction: () -> Void, notCapturedAction: () -> Void, recordingChanged: (Bool) -> Void
    let invalidAction: () -> Void, captureAction: (GlobalShortcut) -> Void
    var body: some View { EmptyView() }
    func frame(width: CGFloat) -> EmptyView { recorder = self; return EmptyView() }
}
enum FeatureGroup { case keys, tools }
struct Role: Identifiable {
    let id: String, group: FeatureGroup, feature: AppFeature, isKeyboardBrightness: Bool
}
enum WindowLayoutAction: String, Identifiable {
    case left, right
    var id: String { rawValue }
    static let shortcutActions: [Self] = [.left, .right]
}
enum DefaultsKey { static let windowLayoutShortcutsEnabled = "enabled" }
struct UserDefaults {
    static let standard = Self()
    func bool(forKey: String) -> Bool { true }
}
extension View { func disclosureIndent() -> Self { self } }
func CentralWindowLayoutShortcutRow(action: WindowLayoutAction, shortcutsEnabled: Bool, showsSuperKeyAlternative: Bool,
                                    superKeyModifiers: Int, text: Words) -> EmptyView { mark(action.id) }
func KeyboardBrightnessShortcutToggle(isEnabled: Binding<Bool>) -> EmptyView { mark("keyboard") }
func RadialMenuShortcutsRow(text: Words) -> EmptyView { mark("radial") }

@MainActor struct MonitorPanelConfig {
    let l10n = Language(), text = Words()
    // MONITOR_PREFS
    private func block<V: View>(_ id: PanelConfigBlock, title: String, master: Binding<Bool>,
                                @ViewBuilder _ content: @escaping () -> V) -> V {
        events.append(title)
        return content()
    }
    func itemTile(_ title: String, symbol: String, value: Binding<Bool>, available: Bool,
                  options: AnyView? = nil, summary: String = "") -> EmptyView {
        switches[title] = value
        return mark("\(title):\(available):\(summary)")
    }
    let brightness = Service(), inverter = Service(), permissions = Service()
    @Cell var brightnessEnabled = false
    @Cell var brightnessKeysEnabled = false
    @Cell var brightnessOSDEnabled = false
    @Cell var displayVolume = false
    @Cell var displayVolumeKeys = false
    @Cell var brightnessOptionsExpanded = false
    @Cell var step = BrightnessSupport.KeyStep.standard
    var brightnessKeyStepBinding: Binding<BrightnessSupport.KeyStep> { $step }
    func displayRow(_ display: Display) -> EmptyView { mark(display.label) }
    @Cell var invertVertical = false
    @Cell var invertHorizontal = false
    @Cell var horizontalScrollEnabled = false
    @Cell var horizontalScrollModifier = 0
    @Cell var scrollZoomEnabled = false
    func modifierKeys(_ value: Binding<Int>) -> EmptyView { mark("modifier") }
    func activeBadge(_ title: String) -> EmptyView { mark(title) }

    let homebrew = Service()
    @Cell var pendingAction: HomebrewPendingAction? = nil
    func detailRow(_ title: String, _ value: String) -> EmptyView { mark(title + "=" + value) }
    func packageKindLabel(_ kind: HomebrewPackageKind) -> String { kind.rawValue }
    func popularityDescription(_ popularity: Int) -> String { String(popularity) }
    func activeStatus(for package: HomebrewPackage) -> String? { homebrew.isBusy ? "running" : nil }
    func activeActionTitle(for status: String) -> String { events.append(status); return status }
    func statusBadge(_ package: HomebrewPackage) -> EmptyView { EmptyView() }

    let service = Service(), superKey = Service()
    @Cell var message: String? = nil
    @Cell var pendingTakeOver: (CommandBarEntry, GlobalShortcut)? = nil
    @Cell var keyboardBrightnessShortcutsEnabled = false
    var availableRoles: [Role] = []
    var expandedFeatures: [FeatureGroup: Set<AppFeature>] = [:]
    func featureHeader(_ feature: AppFeature, roles: [Role], count: Int, in group: FeatureGroup) -> EmptyView {
        mark("header-\(count)")
    }
    func roleRow(_ role: Role, showsFeatureContext: Bool = true, reservesClearButtonSpace: Bool = false) -> EmptyView {
        mark(role.id + (showsFeatureContext ? "-single" : "") + (reservesClearButtonSpace ? "-space" : ""))
    }
}
