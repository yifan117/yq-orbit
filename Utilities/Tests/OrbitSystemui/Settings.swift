// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

// Exercise the builders and bindings without hosting a window.
@dynamicMemberLookup struct Words {
    subscript(dynamicMember key: String) -> String { key }
}
@propertyWrapper final class Cell<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
    var projectedValue: Binding<Value> {
        Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 })
    }
}

@MainActor struct Settings {
    let l10n = (s: Words(), language: "test"), displaySleepStrings = Words()
    let settingsRowTextInset: CGFloat = 38
    @Cell var trace: [String] = []
    func record(_ name: String) -> EmptyView { trace.append(name); return EmptyView() }
    enum PowerSampler { static var hasInternalBattery = false }
    enum Permission { case accessibility }
    struct Permissions { var accessibility = false }
    var permissions = Permissions()
    struct Lid {
        var clamshellPreferred = false, dimScreenOnLidClose = false
        var clamshellSetupInProgress = false, clamshellSetupFailed = false
    }
    @Cell var awake = Lid()
    @Cell var batteryLimit = 0
    @Cell var keepAwakeMouseJiggle = false
    @Cell var keepAwakeMouseJiggleInterval = 5
    @Cell var keepAwakeAutoStart = false
    @Cell var keepAwakeRightClickToggle = false
    @Cell var showCountdown = false
    @Cell var keepAwakeAllowDisplaySleep = false
    @Cell var keepAwakeActiveIcon = ""
    @Cell var keepAwakeIconTint = ""
    func SettingsCard<V: View>(title: String, @ViewBuilder content: () -> V) -> V { content() }
    func SettingsRow<V: View>(symbol: String, title: String, caption: String?, @ViewBuilder content: () -> V) -> V {
        trace.append(title)
        return content()
    }
    func PermissionRow(kind: Permission) -> EmptyView { record("permission") }
    func KeepAwakeMouseJiggleIntervalPicker(selection: Binding<Int>) -> EmptyView { record("interval") }
    func KeepAwakeIconPicker(iconValue: Binding<String>, tintValue: Binding<String>) -> EmptyView { record("icon") }

    struct BrightnessDisplay {
        var isBuiltIn = false, isActive = true
        var method: Int? = 1, nameKey: String?
        let label = "fixture", id = 3, brightness = 0.375, brightnessTarget = 77
    }
    enum FeatureStrings { static func brightness(_ language: String) -> Words { Words() } }
    final class BrightnessService {
        static let shared = BrightnessService()
        var writes: [(Double, Int, Int, Bool)] = []
        func setBrightness(_ value: Double, for id: Int, target: Int, showOSD: Bool) { writes.append((value, id, target, showOSD)) }
        func isDisplayPending(_ id: Int) -> Bool { false }
    }
    let brightness = BrightnessService.shared
    @Cell var brightnessOSDEnabled = false
    @Cell var level: Binding<Double>? = nil
    func Slider(value: Binding<Double>, in range: ClosedRange<Double>) -> EmptyView {
        precondition(range == 0...1)
        level = value
        return record("slider")
    }
    func DisplayRenameButton(display: BrightnessDisplay, language: String) -> EmptyView { record("rename") }
    func SoftwareDimmingButton(display: BrightnessDisplay) -> EmptyView { record("dim") }
    func DisplayPowerButton(display: BrightnessDisplay) -> EmptyView { record("power") }

    struct Brew {
        var isLoadingDetails = false
        var selectedPackage: String?, untrustedTap: String?, errorMessage: String?
    }
    var homebrew = Brew()
    func ProgressView(_ title: String) -> EmptyView { record("loading") }
    var emptyDetail: EmptyView { record("empty") }
    var operationLog: EmptyView { record("log") }
    func packageDetail(_ package: String) -> EmptyView { record(package) }
    func HomebrewTrustCard(tap: String) -> EmptyView { record(tap) }
    func Label(_ title: String, systemImage: String) -> EmptyView { record(title) }

    var colorScheme: ColorScheme = .light
    var liquidGlassEnabled = false, reduceTransparency = false
    enum PanelSurface { static func baseFill(for scheme: ColorScheme) -> Color { .black } }
    var standardSurface: EmptyView { record("standard") }

    mutating func check(_ suite: TestSuite) {
        _ = keepAwakeOptionsCard
        let fixed = ["keepAwakeAutoStart", "keepAwakeRightClickToggle", "showCountdown",
                     "allowDisplaySleep", "keepAwakeMouseJiggle"]
        suite.expect(trace == fixed + ["icon", "clamshellTitle"], "default options and order")
        trace = []
        awake.clamshellPreferred = true
        PowerSampler.hasInternalBattery = true
        keepAwakeMouseJiggle = true
        _ = keepAwakeOptionsCard
        suite.expect(trace == fixed + ["interval", "permission", "icon", "batteryDisableBelow",
                                        "clamshellTitle", "dimScreenOnLidCloseTitle"], "dependent options")
        trace = []
        permissions.accessibility = true
        _ = keepAwakeOptionsCard
        suite.expect(!trace.contains("permission"), "suppress granted permission")

        trace = []
        var display = BrightnessDisplay(nameKey: "external")
        _ = displayRow(display)
        suite.expect(trace == ["rename", "slider", "dim", "power"] && level?.wrappedValue == 0.375, "adjustable display")
        brightnessOSDEnabled = true
        level?.wrappedValue = 0.75
        suite.expect(brightness.writes.count == 1 && brightness.writes[0] == (0.75, 3, 77, true), "route and current OSD")
        for active in [true, false] {
            trace = []
            display.isActive = active
            display.nameKey = nil
            display.method = active ? nil : 1
            _ = displayRow(display)
            suite.expect(trace == ["dim", "power"], "no slider without active route")
        }

        trace = []
        homebrew.errorMessage = ""
        _ = detailPane
        suite.expect(trace == ["empty", "log"], "empty state omits blank diagnostic")
        trace = []
        homebrew = Brew(isLoadingDetails: true, selectedPackage: "brew", untrustedTap: "tap", errorMessage: "failure")
        _ = detailPane
        suite.expect(trace == ["loading", "brew", "tap", "failure", "log"], "independent notices and persistent log")

        trace = []
        _ = surface
        liquidGlassEnabled = true
        suite.expect(glassTintOpacity == 0.35, "light tint")
        colorScheme = .dark
        suite.expect(glassTintOpacity == 0.45, "dark tint")
        reduceTransparency = true
        _ = surface
        suite.expect(glassTintOpacity == nil && trace == ["standard", "standard"], "glass opt-in respects accessibility")
    }
}
