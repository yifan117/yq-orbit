// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: separate user visibility from reading availability.

import SwiftUI

/// The "Power" card: how much the Mac is drawing overall, from the adapter, and
/// to/from the battery. Rows that the hardware cannot report are simply hidden;
/// a Mac that reports nothing shows a short note instead.
struct PowerSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @Environment(\.colorScheme) private var colorScheme
    var collapsible = true
    @AppStorage(DefaultsKey.monitorGraphPower) private var showGraph = true
    @AppStorage(DefaultsKey.monitorSysBattery) private var showCharge = true
    @AppStorage(DefaultsKey.monitorPwrTemperature) private var showTemperature = true
    @AppStorage(DefaultsKey.monitorPwrPeripherals) private var showPeripherals = false
    @AppStorage(DefaultsKey.monitorGraphBattery) private var graphBattery = true
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(DefaultsKey.monitorPwrSystem) private var pwrSystem = true
    @AppStorage(DefaultsKey.monitorPwrAdapter) private var pwrAdapter = true
    @AppStorage(DefaultsKey.monitorPwrBattery) private var pwrBattery = true
    @AppStorage(DefaultsKey.monitorPwrTimeRemaining) private var pwrTimeRemaining = true
    @AppStorage(DefaultsKey.monitorPwrHealth) private var pwrHealth = true
    @AppStorage(DefaultsKey.panelPowerOrder) private var powerOrderRaw = ""
    @State private var draggingBlock: Block?

    var body: some View {
        PanelSection(.power, title: l10n.s.powerSection, collapsible: collapsible,
                     supportsEditing: true,
                     resetAction: resetPanelDefaults) { editing in
            VStack(alignment: .leading, spacing: 10) {
                if blocks(editing: editing).isEmpty {
                    Text(l10n.s.powerUnavailable)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                ForEach(Array(blocks(editing: editing).enumerated()), id: \.element) { index, block in
                    if index > 0 { Divider() }
                    PanelReorderableItem(item: block,
                                         isEnabled: editing,
                                         order: blockOrderBinding,
                                         dragging: $draggingBlock) {
                        HStack(alignment: .top, spacing: 8) {
                            if editing {
                                PanelDragHandle()
                            }
                            blockContent(block, editing: editing)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .panelCard()
        }
    }

    private enum Block: String, PanelOrderItem { case charge, temperature, system, adapter, battery, remaining, health, peripherals }

    private var orderedBlocks: [Block] {
        _ = powerOrderRaw
        return PanelLayout.itemOrder(Block.self, key: DefaultsKey.panelPowerOrder)
    }

    private var blockOrderBinding: Binding<[Block]> {
        Binding {
            orderedBlocks
        } set: { newValue in
            PanelLayout.setItemOrder(newValue, key: DefaultsKey.panelPowerOrder)
        }
    }

    private func blocks(editing: Bool) -> [Block] {
        orderedBlocks.filter { block in
            guard isAvailable(block) else { return false }
            return setting(block).visible.wrappedValue ? hasReading(block) : editing
        }
    }

    private func isAvailable(_ block: Block) -> Bool {
        switch block {
        case .system, .adapter, .peripherals: return true
        case .charge, .temperature, .battery, .remaining, .health: return PowerSampler.hasInternalBattery
        }
    }

    private func setting(_ block: Block) -> (label: String, icon: String, visible: Binding<Bool>) {
        let s = l10n.s
        switch block {
        case .system: return (s.powerSystem, "bolt.fill", $pwrSystem)
        case .adapter: return (s.powerAdapter, "powerplug.fill", $pwrAdapter)
        case .battery: return (s.powerBattery, "battery.100.bolt", $pwrBattery)
        case .health: return (s.powerHealth, "heart.fill", $pwrHealth)
        case .remaining: return (FeatureStrings.batteryTime(l10n.language).title, "clock", $pwrTimeRemaining)
        case .charge: return (s.batteryCharge, "battery.100", $showCharge)
        case .temperature: return (s.monitorShowBatteryTemperature, "thermometer.medium", $showTemperature)
        case .peripherals:
            return (s.monitorShowPeripheralBattery, MenuBarMetric.peripheralBattery.symbolName, $showPeripherals)
        }
    }

    private func hasReading(_ block: Block) -> Bool {
        let snapshot = monitor.snapshot
        let power = snapshot.power.flatMap { $0.isEmpty ? nil : $0 }
        switch block {
        case .charge: return snapshot.power?.chargePercent != nil
        case .temperature: return snapshot.batteryTemperature != nil
        case .peripherals: return !snapshot.peripheralBatteries.isEmpty
        case .system: return power?.systemWatts != nil
        case .adapter: return power?.externalConnected == true && power?.adapterWatts != nil
        case .battery: return power?.hasBattery == true && power?.batteryWatts != nil
        case .health: return power?.healthPercent != nil
        case .remaining:
            guard let power else { return false }
            return power.hasBattery && !(power.externalConnected || power.isCharging)
        }
    }

    @ViewBuilder
    private func blockContent(_ block: Block, editing: Bool) -> some View {
        let item = setting(block)
        if !item.visible.wrappedValue {
            if editing {
                PanelHiddenItemRow(title: item.label, systemImage: item.icon, isVisible: item.visible)
            }
        } else {
            switch block {
            case .charge: batteryUsageRow(editing: editing)
            case .peripherals:
                if !monitor.snapshot.peripheralBatteries.isEmpty { peripheralBatteryRows(editing: editing) }
            case .system:
                if let watts = monitor.snapshot.power?.systemWatts {
                    let tint = PanelMetricColor.orange(for: colorScheme)
                    VStack(alignment: .leading, spacing: 6) {
                        row(icon: item.icon, color: tint, label: item.label, value: MetricFormat.watts(watts),
                            visible: item.visible, editing: editing)
                        let samples = monitor.snapshot.systemPowerHistory
                        if showGraph, samples.count >= 2 {
                            let ceiling = MetricFormat.graphCeiling(samples.max() ?? 0, unitStep: 1000)
                            Sparkline(values: samples, color: tint, maxValue: ceiling, showsZeroBaseline: true)
                                .frame(height: 30)
                                .graphCeilingLabel(MetricFormat.watts(ceiling))
                        }
                    }
                }
            default:
                if let reading = reading(block) {
                    row(icon: reading.icon ?? item.icon, color: reading.tint, label: item.label,
                        value: reading.value, caption: reading.caption, visible: item.visible, editing: editing)
                }
            }
        }
    }

    private struct Reading {
        let value: String
        var tint: Color = .secondary
        var caption: String?
        var icon: String?
    }

    private func reading(_ block: Block) -> Reading? {
        let snapshot = monitor.snapshot
        if block == .temperature {
            let unit = TemperatureUnit(rawValue: temperatureUnit) ?? .celsius
            return snapshot.batteryTemperature.map { Reading(value: MetricFormat.temperature($0, unit: unit)) }
        }
        guard let power = snapshot.power else { return nil }
        switch block {
        case .adapter where power.externalConnected:
            return power.adapterWatts.map {
                Reading(value: MetricFormat.watts($0), tint: .accentColor, caption: adapterCaption(power))
            }
        case .battery where power.hasBattery:
            guard let flow = power.batteryWatts else { return nil }
            let charging = flow >= 0
            return Reading(value: MetricFormat.watts(abs(flow)),
                           tint: charging ? PanelMetricColor.green(for: colorScheme) : .secondary,
                           caption: charging ? l10n.s.powerCharging : l10n.s.powerOnBattery,
                           icon: charging ? nil : "battery.50")
        case .health:
            guard let health = power.healthPercent else { return nil }
            return Reading(value: "\(Int(health.rounded()))%", tint: PanelMetricColor.pink(for: colorScheme),
                           caption: power.cycleCount.map { "\($0) \(l10n.s.powerCycles)" })
        case .remaining where power.hasBattery && !power.externalConnected && !power.isCharging:
            let labels = FeatureStrings.batteryTime(l10n.language)
            let estimate = power.timeRemainingSeconds.flatMap(BatteryTimeSupport.formatted)
            return Reading(value: estimate ?? "...", tint: PanelMetricColor.green(for: colorScheme),
                           caption: estimate == nil ? labels.calculating : labels.systemEstimate)
        default: return nil
        }
    }

    private func subsectionLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
    }

    /// External power earns the bolt whether or not a charge is running, so a
    /// Mac held at a limit is not drawn as one on its own battery.
    private var batteryUsageSymbol: String {
        switch BatteryPowerSupport.state(isCharging: monitor.snapshot.power?.isCharging ?? false,
                                         externalConnected: monitor.snapshot.power?.externalConnected ?? false,
                                         hasBattery: monitor.snapshot.power?.hasBattery ?? true) {
        case .charging, .externalPower: return "bolt.fill"
        case .onBattery, .unavailable: return "battery.100"
        }
    }

    @ViewBuilder
    private func batteryUsageRow(editing: Bool) -> some View {
        if let charge = monitor.snapshot.power?.chargePercent {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: batteryUsageSymbol)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Text(l10n.s.batteryLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 52, alignment: .leading)
                    UsageBar(fraction: Double(charge) / 100, tint: chargeTint(charge))
                    Text("\(charge)%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .frame(width: 38, alignment: .trailing)
                    if editing {
                        PanelInlineHideButton(isVisible: $showCharge)
                    }
                }
                if graphBattery, monitor.snapshot.batteryHistory.count >= 2 {
                    Sparkline(values: monitor.snapshot.batteryHistory,
                              color: PanelMetricColor.green(for: colorScheme),
                              maxValue: 1,
                              showsZeroBaseline: true)
                        .frame(height: 30)
                        .graphCeilingLabel(MetricFormat.percent(1))
                }
                EnergyAppsBreakdown()
            }
        }
    }

    private func peripheralBatteryRows(editing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                subsectionLabel(l10n.s.monitorShowPeripheralBattery)
                Spacer(minLength: 0)
                if editing {
                    PanelInlineHideButton(isVisible: $showPeripherals)
                }
            }
            ForEach(PeripheralBatterySupport.sorted(monitor.snapshot.peripheralBatteries).prefix(5)) { device in
                HStack(spacing: 8) {
                    Image(systemName: peripheralIcon(for: device.kind))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Text(device.name)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("\(device.percent)%")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
            let extra = max(0, monitor.snapshot.peripheralBatteries.count - 5)
            if extra > 0 {
                Text("+\(extra)")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func peripheralIcon(for kind: PeripheralBatteryKind) -> String {
        switch kind {
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .trackpad: return "rectangle.and.hand.point.up.left"
        case .audio: return "headphones"
        case .device: return "battery.100"
        }
    }

    private func chargeTint(_ charge: Int) -> Color {
        if charge < 20 { return PanelMetricColor.red(for: colorScheme) }
        if charge < 40 { return PanelMetricColor.yellow(for: colorScheme) }
        return PanelMetricColor.green(for: colorScheme)
    }

    private func resetPanelDefaults() {
        PanelLayout.resetItemOrder(key: DefaultsKey.panelPowerOrder)
        powerOrderRaw = ""
        showCharge = true
        showTemperature = true
        pwrSystem = true
        pwrAdapter = true
        pwrBattery = true
        pwrTimeRemaining = true
        pwrHealth = true
        showPeripherals = false
    }

    private func adapterCaption(_ power: PowerReading) -> String {
        if let rated = power.adapterMaxWatts {
            return String(format: l10n.s.powerAdapterMaxFormat, MetricFormat.watts(rated))
        }
        return l10n.s.powerPluggedIn
    }

    private func row(icon: String, color: Color, label: String, value: String, caption: String? = nil,
                     visible: Binding<Bool>, editing: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.primary.opacity(0.74))
                if let caption {
                    Text(caption)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .frame(minWidth: 44, alignment: .trailing)
            if editing {
                PanelInlineHideButton(isVisible: visible)
            }
        }
    }
}

private struct EnergyAppsBreakdown: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @AppStorage(DefaultsKey.monitorInterval) private var monitorInterval = 2
    @State private var expanded = false
    @State private var rows: [ProcessUsage] = []
    @State private var loading = false
    @State private var lastRefresh = Date.distantPast
    @State private var requestID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
                requestID = UUID()
                if expanded {
                    rows = ProcessUsageService.shared.cachedTop(.energy, limit: 15) ?? []
                    refresh()
                } else {
                    rows = []
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(l10n.s.energyAppsTitle)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(OrbitPress())
            if expanded {
                if rows.isEmpty {
                    Text(loading ? l10n.s.breakdownMeasuring : l10n.s.energyAppsIdle)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(rows) { row in
                        ProcessUsageRow(row: row,
                                        value: String(format: "%.1f%%", locale: MetricFormat.locale, row.value),
                                        iconSize: 14, leadingPadding: 16)
                    }
                }
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .onReceive(monitor.$snapshot) { _ in
            guard expanded, !loading,
                  Date().timeIntervalSince(lastRefresh) >= Double(Defaults.sanitizedMonitorInterval(monitorInterval))
            else { return }
            refresh()
        }
        .onDisappear {
            expanded = false
            requestID = UUID()
            rows = []
            loading = false
        }
    }

    private func refresh() {
        lastRefresh = Date()
        loading = true
        let currentRequest = requestID
        let interval = Double(Defaults.sanitizedMonitorInterval(monitorInterval))
        DispatchQueue.global(qos: .utility).async {
            let result = ProcessUsageService.shared.top(.energy, limit: 15, sampleInterval: interval)
            DispatchQueue.main.async {
                guard expanded, requestID == currentRequest else { return }
                loading = false
                if !result.isEmpty || rows.isEmpty { rows = result }
            }
        }
    }
}
