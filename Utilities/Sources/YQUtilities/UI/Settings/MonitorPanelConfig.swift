// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import SwiftUI

/// Reusable panel configuration: one block per panel section, each with a
/// master "show in panel" toggle plus per-item toggles. The onboarding panel
/// step draws it as expandable rows inside a grouped `Form`; Settings → Monitor
/// draws the same choices as tiles, one per block, with the chosen block's
/// items as tiles under it. Both write the same keys.
struct MonitorPanelConfig: View {
    var tiles = false
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var features = FeatureRuntime.shared
    @State private var expandedBlocks = Set<PanelConfigBlock>()
    @State private var selectedBlock: PanelConfigBlock?

    @AppStorage(DefaultsKey.monitorShowSystem) private var showSystem = true
    @AppStorage(DefaultsKey.monitorSysTemps) private var sysTemps = true
    @AppStorage(DefaultsKey.monitorSysCPU) private var sysCPU = true
    @AppStorage(DefaultsKey.monitorSysCPUCores) private var sysCPUCores = true
    @AppStorage(DefaultsKey.monitorSysGPU) private var sysGPU = true
    @AppStorage(DefaultsKey.monitorPwrTemperature) private var pwrTemperature = true
    @AppStorage(DefaultsKey.monitorSysBattery) private var sysBattery = true
    @AppStorage(DefaultsKey.monitorSysMemory) private var sysMemory = true
    @AppStorage(DefaultsKey.monitorSysUptime) private var sysUptime = true
    @AppStorage(DefaultsKey.monitorSysConnectedDevices) private var sysConnectedDevices = true

    @AppStorage(DefaultsKey.monitorShowNetwork) private var showNetwork = true
    @AppStorage(DefaultsKey.monitorNetSpeed) private var netSpeed = true
    @AppStorage(DefaultsKey.monitorNetApps) private var netApps = true
    @AppStorage(DefaultsKey.monitorNetTotals) private var netTotals = true
    @AppStorage(DefaultsKey.monitorNetTest) private var netTest = true
    @AppStorage(DefaultsKey.monitorNetAddresses) private var netAddresses = true

    @AppStorage(DefaultsKey.monitorShowDisk) private var showDisk = true
    @AppStorage(DefaultsKey.monitorDiskUsage) private var diskUsage = true
    @AppStorage(DefaultsKey.monitorDiskActivity) private var diskActivity = true
    @AppStorage(DefaultsKey.monitorDiskSMART) private var diskSMART = true
    @AppStorage(DefaultsKey.monitorDiskProtection) private var diskProtection = true
    @AppStorage(DefaultsKey.monitorDiskTools) private var diskTools = true

    @AppStorage(DefaultsKey.monitorShowPower) private var showPower = true
    @AppStorage(DefaultsKey.monitorPwrSystem) private var pwrSystem = true
    @AppStorage(DefaultsKey.monitorPwrAdapter) private var pwrAdapter = true
    @AppStorage(DefaultsKey.monitorPwrBattery) private var pwrBattery = true
    @AppStorage(DefaultsKey.monitorPwrTimeRemaining) private var pwrTimeRemaining = true
    @AppStorage(DefaultsKey.monitorPwrHealth) private var pwrHealth = true
    @AppStorage(DefaultsKey.monitorPwrPeripherals) private var pwrPeripherals = false

    @AppStorage(DefaultsKey.monitorShowMixer) private var showMixer = true

    @AppStorage(DefaultsKey.monitorGraphCPU) private var graphCPU = true
    @AppStorage(DefaultsKey.monitorGraphGPU) private var graphGPU = true
    @AppStorage(DefaultsKey.monitorGraphMemory) private var graphMemory = true
    @AppStorage(DefaultsKey.monitorGraphNetwork) private var graphNetwork = true
    @AppStorage(DefaultsKey.monitorGraphDisk) private var graphDisk = true
    @AppStorage(DefaultsKey.monitorGraphPower) private var graphPower = true
    @AppStorage(DefaultsKey.monitorGraphBattery) private var graphBattery = true

    var body: some View {
        if tiles {
            tileLayout
        } else {
            rowLayout
        }
    }

    // MARK: - Tiles

    private var availableBlocks: [PanelConfigBlock] {
        PanelConfigBlock.allCases.filter { $0.section.isAvailable }
    }

    private var currentBlock: PanelConfigBlock? {
        let blocks = availableBlocks
        if let selectedBlock, blocks.contains(selectedBlock) { return selectedBlock }
        return blocks.first
    }

    private var tileLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: 10)], spacing: 10) {
                ForEach(availableBlocks, id: \.self) { block in
                    MonitorToken(symbol: block.section.symbolName,
                                 title: block.section.title(l10n.s),
                                 included: master(block),
                                 selected: currentBlock == block,
                                 large: true) {
                        selectedBlock = block
                    }
                }
            }
            if let block = currentBlock, block != .mixer {
                Text(block.section.title(l10n.s))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(UtilityStyle.accent)
                LazyVGrid(columns: monitorLargeTokenColumns, spacing: 10) {
                    itemTiles(for: block)
                }
                .monitorTokenGroup()
            }
        }
    }

    private func master(_ block: PanelConfigBlock) -> Binding<Bool> {
        switch block {
        case .system: return $showSystem
        case .network: return $showNetwork
        case .disk: return $showDisk
        case .power: return $showPower
        case .mixer: return $showMixer
        }
    }

    /// The block's items as tiles, greyed while the whole block is hidden.
    @ViewBuilder
    private func itemTiles(for block: PanelConfigBlock) -> some View {
        let enabled = master(block).wrappedValue
        ForEach(panelItems(for: block)) { item in
            let value = self[keyPath: item.id]
            if let graph = item.graph {
                if let cores = item.cores {
                    let perCore = FeatureStrings.cpuCores(l10n.language).perCore
                    let options = VStack(spacing: 10) {
                        chartOption(graph)
                        MonitorTokenOption(symbol: "square.grid.3x2", title: perCore, isOn: cores)
                    }
                    itemTile(item.title, symbol: item.symbol, value: value, available: enabled,
                             options: AnyView(options),
                             summary: summary([(l10n.s.monitorGraphsSection, graph.wrappedValue),
                                               (perCore, cores.wrappedValue)]))
                } else {
                    itemTile(item.title, symbol: item.symbol, value: value, available: enabled,
                             options: AnyView(chartOption(graph)), summary: chartSummary(graph.wrappedValue))
                }
            } else {
                itemTile(item.title, symbol: item.symbol, value: value, available: enabled)
            }
        }
    }

    // A switch keeps its identity across language changes and feature installs.
    private struct PanelItem: Identifiable {
        let id: KeyPath<MonitorPanelConfig, Binding<Bool>>
        let title: String
        let symbol: String
        var graph: Binding<Bool>?
        var cores: Binding<Bool>?
        var inMoreOptions = false
    }

    private func panelItems(for block: PanelConfigBlock) -> [PanelItem] {
        let s = l10n.s
        var items: [PanelItem] = []
        func add(_ key: KeyPath<MonitorPanelConfig, Binding<Bool>>, _ title: String, _ symbol: String,
                 graph: Binding<Bool>? = nil, cores: Binding<Bool>? = nil, more: Bool = false) {
            items.append(PanelItem(id: key, title: title, symbol: symbol, graph: graph,
                                   cores: cores, inMoreOptions: more))
        }

        switch block {
        case .system:
            let cpu = AppFeature.monitorCPU.isAvailable
            let gpu = AppFeature.monitorGPU.isAvailable
            if cpu || gpu { add(\.$sysTemps, s.temperatures, "thermometer.medium") }
            if cpu { add(\.$sysCPU, s.cpuLabel, MenuBarMetric.cpu.symbolName, graph: $graphCPU, cores: $sysCPUCores) }
            if gpu { add(\.$sysGPU, s.gpuLabel, MenuBarMetric.gpu.symbolName, graph: $graphGPU) }
            if AppFeature.monitorMemory.isAvailable {
                add(\.$sysMemory, s.memorySection, MenuBarMetric.memory.symbolName, graph: $graphMemory)
            }
            add(\.$sysUptime, s.monitorItemUptime, "clock")
            if AppFeature.connectedDevices.isAvailable {
                add(\.$sysConnectedDevices, FeatureStrings.connectedDevices(l10n.language).title, "cable.connector")
            }
        case .network:
            add(\.$netSpeed, s.monitorItemNetSpeed, "speedometer", graph: $graphNetwork)
            add(\.$netApps, s.networkApps, "app.badge")
            add(\.$netTotals, s.monitorItemNetTotals, "sum")
            add(\.$netAddresses, s.networkIPAddresses, "network")
            add(\.$netTest, s.monitorItemNetTest, "gauge.with.needle")
        case .disk:
            add(\.$diskUsage, s.monitorItemDiskUsage, "internaldrive")
            add(\.$diskActivity, s.monitorItemDiskActivity, "arrow.up.arrow.down", graph: $graphDisk)
            add(\.$diskSMART, s.monitorItemDiskSMART, "heart.text.square")
            add(\.$diskProtection, s.monitorItemDiskProtection, "shield")
            add(\.$diskTools, s.monitorItemDiskTools, "wrench.and.screwdriver")
        case .power:
            add(\.$pwrSystem, s.powerSystem, "bolt", graph: $graphPower)
            add(\.$pwrAdapter, s.powerAdapter, "powerplug")
            if PowerSampler.hasInternalBattery {
                add(\.$sysBattery, s.batteryCharge, "battery.75percent", graph: $graphBattery)
                add(\.$pwrBattery, s.powerBattery, "battery.100percent.bolt")
                add(\.$pwrTimeRemaining, FeatureStrings.batteryTime(l10n.language).title, "clock")
                add(\.$pwrTemperature, s.monitorShowBatteryTemperature, "thermometer.medium", more: true)
                add(\.$pwrHealth, s.powerHealth, "heart", more: true)
            }
            add(\.$pwrPeripherals, s.monitorShowPeripheralBattery, MenuBarMetric.peripheralBattery.symbolName)
        case .mixer:
            break
        }
        return items
    }

    private func itemTile(_ title: String, symbol: String, value: Binding<Bool>, available: Bool,
                          options: AnyView? = nil, summary: String = "") -> some View {
        MonitorToken(symbol: symbol, title: title, included: value, available: available,
                     options: options, optionsSummary: summary, large: true)
    }

    /// The names of the options that are on, or a plain "options" when none is.
    private func summary(_ options: [(String, Bool)]) -> String {
        let on = options.filter(\.1).map(\.0)
        return on.isEmpty ? FeatureStrings.mouseClickDebounce(l10n.language).moreOptions : on.joined(separator: " · ")
    }

    private func chartSummary(_ isOn: Bool) -> String {
        summary([(l10n.s.monitorGraphsSection, isOn)])
    }

    private func chartOption(_ isOn: Binding<Bool>) -> some View {
        MonitorTokenOption(symbol: "chart.xyaxis.line", title: l10n.s.monitorGraphsSection, isOn: isOn)
    }

    // MARK: - Rows

    @ViewBuilder
    private var rowLayout: some View {
        ForEach(availableBlocks, id: \.self) { id in
            let title = id.section.title(l10n.s)
            let enabled = master(id)
            if id == .mixer {
                // Audio Priority alone can expose the panel section, but it
                // doesn't install the mixer switch in onboarding.
                if AppFeature.mixer.isAvailable {
                    Toggle(title, isOn: enabled)
                }
            } else {
                block(id, title: title, master: enabled) {
                    let items = panelItems(for: id)
                    let details = items.filter(\.inMoreOptions)
                    ForEach(items) { item in
                        if !item.inMoreOptions {
                            Toggle(item.title, isOn: self[keyPath: item.id])
                        } else if item.id == details.first?.id {
                            DisclosureGroup(FeatureStrings.mouseClickDebounce(l10n.language).moreOptions) {
                                ForEach(details) { detail in
                                    Toggle(detail.title, isOn: self[keyPath: detail.id])
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// One expandable section: a master "show in panel" toggle, then the per-item
    /// toggles (disabled while the whole block is hidden).
    @ViewBuilder
    private func block<Content: View>(_ id: PanelConfigBlock,
                                      title: String,
                                      master: Binding<Bool>,
                                      @ViewBuilder _ items: @escaping () -> Content) -> some View {
        DisclosureHeaderRow(isExpanded: expansionBinding(for: id)) {
            Text(title)
            Spacer()
        }
        if expandedBlocks.contains(id) {
            Group {
                Toggle(l10n.s.monitorShowInPanel, isOn: master)
                items()
                    .disabled(!master.wrappedValue)
            }
            .disclosureIndent()
        }
    }

    private func expansionBinding(for id: PanelConfigBlock) -> Binding<Bool> {
        Binding(
            get: { expandedBlocks.contains(id) },
            set: { expanded in
                if expanded {
                    expandedBlocks.insert(id)
                } else {
                    expandedBlocks.remove(id)
                }
            }
        )
    }

}

private enum PanelConfigBlock: CaseIterable, Hashable {
    case system, network, disk, power, mixer

    var section: PanelSectionID {
        switch self {
        case .system: return .system
        case .network: return .network
        case .disk: return .disk
        case .power: return .power
        case .mixer: return .mixer
        }
    }
}
