// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import SwiftUI
import UserNotifications

struct MonitorAlertsControls: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var features = FeatureRuntime.shared
    let compact: Bool
    @State private var notificationsDenied = false
    @AppStorage(DefaultsKey.monitorAlertCPU) private var alertCPU = false
    @AppStorage(DefaultsKey.monitorAlertCPUTemperature) private var alertCPUTemperature = false
    @AppStorage(DefaultsKey.monitorAlertBatteryTemperature) private var alertBatteryTemperature = false
    @AppStorage(DefaultsKey.monitorAlertMemory) private var alertMemory = false
    @AppStorage(DefaultsKey.monitorAlertDisk) private var alertDisk = false
    @AppStorage(DefaultsKey.monitorAlertBattery) private var alertBattery = false
    @AppStorage(DefaultsKey.monitorAlertCPUThreshold) private var alertCPUThreshold = 90
    @AppStorage(DefaultsKey.monitorAlertCPUTemperatureThreshold) private var alertCPUTemperatureThreshold = 90
    @AppStorage(DefaultsKey.monitorAlertBatteryTemperatureThreshold) private var alertBatteryTemperatureThreshold = 40
    @AppStorage(DefaultsKey.monitorAlertDiskFreePercent) private var alertDiskFreePercent = 10
    @AppStorage(DefaultsKey.monitorAlertBatteryPercent) private var alertBatteryPercent = 15
    @AppStorage(DefaultsKey.monitorAlertCooldownMinutes) private var alertCooldown = 15
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue

    private var text: MonitorAlertFeatureStrings {
        FeatureStrings.monitorAlerts(l10n.language)
    }

    private var selectedTemperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnit) ?? .celsius
    }

    private func formattedTemperature(_ celsius: Int) -> String {
        MetricFormat.temperature(Double(celsius), unit: selectedTemperatureUnit)
    }

    var body: some View {
        // The panel keeps its compact checkbox list; Settings draws one label
        // per alert, with its limit on the label's options half.
        Group {
            if compact {
                checklist
            } else {
                tiles
            }
        }
        .onAppear {
            sanitizeAlertValues()
            refreshNotificationStatus()
        }
        .onChange(of: alertCPU) { _, _ in MonitorAlertService.shared.syncWithPreferences(); refreshNotificationStatus() }
        .onChange(of: alertCPUTemperature) { _, _ in MonitorAlertService.shared.syncWithPreferences(); refreshNotificationStatus() }
        .onChange(of: alertBatteryTemperature) { _, _ in MonitorAlertService.shared.syncWithPreferences(); refreshNotificationStatus() }
        .onChange(of: alertMemory) { _, _ in MonitorAlertService.shared.syncWithPreferences(); refreshNotificationStatus() }
        .onChange(of: alertDisk) { _, _ in MonitorAlertService.shared.syncWithPreferences(); refreshNotificationStatus() }
        .onChange(of: alertBattery) { _, _ in MonitorAlertService.shared.syncWithPreferences(); refreshNotificationStatus() }
        .onChange(of: alertCPUThreshold) { _, _ in sanitizeAlertValues() }
        .onChange(of: alertCPUTemperatureThreshold) { _, _ in sanitizeAlertValues() }
        .onChange(of: alertBatteryTemperatureThreshold) { _, _ in sanitizeAlertValues() }
        .onChange(of: alertDiskFreePercent) { _, _ in sanitizeAlertValues() }
        .onChange(of: alertBatteryPercent) { _, _ in sanitizeAlertValues() }
        .onChange(of: alertCooldown) { _, _ in sanitizeAlertValues() }
    }

    private var tiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: monitorTokenColumns, spacing: 8) {
                availableAlertTokens
            }
            .monitorTokenGroup()
            SettingsRow(symbol: "bell.badge", title: text.cooldown) {
                cooldownPicker.labelsHidden().fixedSize()
            }
            .disabled(!repeatSettingApplies)
            if notificationsDenied, anyAlertEnabled {
                alertCaption(text.notificationsDenied, style: .orange)
            }
            alertCaption(text.caption, style: .secondary)
        }
    }

    private func alertCaption(_ message: String, style: some ShapeStyle) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(style)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var availableAlertTokens: some View {
        if AppFeature.monitorCPU.isAvailable {
            thresholdToken(text.cpu, symbol: "cpu", enabled: $alertCPU,
                           label: text.cpuThreshold, value: $alertCPUThreshold, range: 50...100)
            thresholdToken(text.cpuTemperature, symbol: "thermometer.medium", enabled: $alertCPUTemperature,
                           label: text.cpuTemperatureThreshold, value: $alertCPUTemperatureThreshold,
                           range: 70...105, format: formattedTemperature)
        }
        if AppFeature.monitorMemory.isAvailable {
            alertToken(text.memory, symbol: "memorychip", isOn: $alertMemory, limit: nil)
        }
        if AppFeature.monitorDisk.isAvailable {
            thresholdToken(text.disk, symbol: "internaldrive", enabled: $alertDisk,
                           label: text.diskThreshold, value: $alertDiskFreePercent, range: 5...30)
        }
        if AppFeature.monitorPower.isAvailable, PowerSampler.hasInternalBattery {
            thresholdToken(text.batteryTemperature, symbol: "thermometer.high", enabled: $alertBatteryTemperature,
                           label: text.batteryTemperatureThreshold, value: $alertBatteryTemperatureThreshold,
                           range: 30...50, format: formattedTemperature)
            thresholdToken(text.battery, symbol: "battery.25percent", enabled: $alertBattery,
                           label: text.batteryThreshold, value: $alertBatteryPercent, range: 5...50)
        }
    }

    private func thresholdToken(_ title: String, symbol: String, enabled: Binding<Bool>,
                                label: String, value: Binding<Int>, range: ClosedRange<Int>,
                                format: @escaping (Int) -> String = { "\($0)%" }) -> some View {
        let limit = Limit(label: label, value: value, range: range, step: 5, formatValue: format)
        return alertToken(title, symbol: symbol, isOn: enabled, limit: limit)
    }

    private struct Limit {
        let label: String
        let value: Binding<Int>
        let range: ClosedRange<Int>
        let step: Int
        let formatValue: (Int) -> String
    }

    /// One alert as a label, with the limit it fires at on its options half.
    private func alertToken(_ title: String, symbol: String, isOn: Binding<Bool>, limit: Limit?) -> some View {
        MonitorToken(symbol: symbol, title: title, included: isOn,
                     options: limit.map { limit in
                         AnyView(Stepper(value: limit.value, in: limit.range, step: limit.step) {
                             Text("\(limit.label) \(limit.formatValue(limit.value.wrappedValue))").monospacedDigit()
                         })
                     },
                     optionsSummary: limit.map { $0.formatValue($0.value.wrappedValue) } ?? "")
    }

    private var cooldownPicker: some View {
        Picker(text.cooldown, selection: $alertCooldown) {
            Text(text.cooldown2).tag(2)
            Text(text.cooldown5).tag(5)
            Text(text.cooldown15).tag(15)
            Text(text.cooldown30).tag(30)
            Text(text.cooldown60).tag(60)
        }
        .pickerStyle(.menu)
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(text.caption)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if AppFeature.monitorCPU.isAvailable {
                Toggle(text.cpu, isOn: $alertCPU)
                if alertCPU {
                    Stepper("\(text.cpuThreshold) \(alertCPUThreshold)%",
                            value: $alertCPUThreshold,
                            in: 50...100,
                            step: 5)
                }
                Toggle(text.cpuTemperature, isOn: $alertCPUTemperature)
                if alertCPUTemperature {
                    Stepper("\(text.cpuTemperatureThreshold) \(formattedTemperature(alertCPUTemperatureThreshold))",
                            value: $alertCPUTemperatureThreshold,
                            in: 70...105,
                            step: 5)
                }
            }
            if AppFeature.monitorMemory.isAvailable {
                Toggle(text.memory, isOn: $alertMemory)
            }
            if AppFeature.monitorDisk.isAvailable {
                Toggle(text.disk, isOn: $alertDisk)
                if alertDisk {
                    Stepper("\(text.diskThreshold) \(alertDiskFreePercent)%",
                            value: $alertDiskFreePercent,
                            in: 5...30,
                            step: 5)
                }
            }
            if AppFeature.monitorPower.isAvailable, PowerSampler.hasInternalBattery {
                Toggle(text.batteryTemperature, isOn: $alertBatteryTemperature)
                if alertBatteryTemperature {
                    Stepper("\(text.batteryTemperatureThreshold) \(formattedTemperature(alertBatteryTemperatureThreshold))",
                            value: $alertBatteryTemperatureThreshold,
                            in: 30...50,
                            step: 5)
                }
                Toggle(text.battery, isOn: $alertBattery)
                if alertBattery {
                    Stepper("\(text.batteryThreshold) \(alertBatteryPercent)%",
                            value: $alertBatteryPercent,
                            in: 5...50,
                            step: 5)
                }
            }
            if repeatSettingApplies {
                cooldownPicker
            }
            // Alerts silently cannot fire when macOS notifications are denied
            // for the app; without this line that state is invisible (the
            // user just never hears anything).
            if notificationsDenied, anyAlertEnabled {
                Text(text.notificationsDenied)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
    }

    private var anyAlertEnabled: Bool {
        MonitorAlertService.anyEnabled(in: .standard)
    }

    private var repeatSettingApplies: Bool {
        MonitorAlertService.anyEnabled(in: .standard, includingDisk: false)
    }

    /// Checked slightly delayed so a just-fired authorization prompt has a
    /// chance to be answered before the warning appears.
    private func refreshNotificationStatus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                DispatchQueue.main.async {
                    notificationsDenied = settings.authorizationStatus == .denied
                }
            }
        }
    }

    private func sanitizeAlertValues() {
        let limits: [(Binding<Int>, Int, ClosedRange<Int>)] = [
            ($alertCPUThreshold, 90, 50...100),
            ($alertCPUTemperatureThreshold, 90, 70...105),
            ($alertBatteryTemperatureThreshold, 40, 30...50),
            ($alertDiskFreePercent, 10, 5...30),
            ($alertBatteryPercent, 15, 5...50)
        ]
        for (setting, fallback, range) in limits {
            setting.wrappedValue = Defaults.sanitizedPercent(setting.wrappedValue, fallback: fallback, range: range)
        }
        alertCooldown = Defaults.sanitizedMonitorAlertCooldown(alertCooldown)
    }
}
