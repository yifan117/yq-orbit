// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share process loading and compute metric headlines from a single snapshot.

import AppKit
import SwiftUI

enum MetricDetailKind: String, Equatable, Identifiable {
    case cpu, gpu, memory, network, disk, battery, power, fan, connectedDevices

    var id: String { rawValue }

    var panelSection: PanelSectionID {
        switch self {
        case .cpu, .gpu, .memory, .connectedDevices:
            return .system
        case .network:
            return .network
        case .disk:
            return .disk
        case .battery, .power:
            return .power
        case .fan:
            return .fanControl
        }
    }

    var symbolName: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "rectangle.connected.to.line.below"
        case .memory: return "memorychip"
        case .network: return "network"
        case .disk: return "internaldrive"
        case .battery: return "battery.100"
        case .power: return "powerplug.fill"
        case .fan: return "fanblades"
        case .connectedDevices: return "cable.connector"
        }
    }

    var monitorNeeds: SystemMonitorPanelNeeds {
        switch self {
        case .cpu:
            return SystemMonitorPanelNeeds(cpu: true, cpuTemperature: true)
        case .gpu:
            return SystemMonitorPanelNeeds(gpu: true, gpuTemperature: true)
        case .memory:
            return SystemMonitorPanelNeeds(memory: true)
        case .network:
            return SystemMonitorPanelNeeds(network: true)
        case .disk:
            return SystemMonitorPanelNeeds(disk: true)
        case .battery:
            if PowerSampler.hasInternalBattery {
                return SystemMonitorPanelNeeds(power: true,
                                               battery: true,
                                               peripheralBattery: true,
                                               batteryTemperature: true)
            }
            return SystemMonitorPanelNeeds(peripheralBattery: true)
        case .power:
            return SystemMonitorPanelNeeds(power: true)
        case .fan:
            return SystemMonitorPanelNeeds(fanSpeed: true)
        case .connectedDevices:
            return SystemMonitorPanelNeeds(connectedDevices: true)
        }
    }

    func title(_ s: Strings) -> String {
        switch self {
        case .cpu: return s.cpuLabel
        case .gpu: return s.gpuLabel
        case .memory: return s.memorySection
        case .network: return s.networkSection
        case .disk: return s.diskSection
        case .battery: return s.batteryLabel
        case .power: return s.powerSection
        case .fan: return FeatureStrings.fanControl(L10n.shared.language).menuBarTitle
        case .connectedDevices: return FeatureStrings.connectedDevices(L10n.shared.language).title
        }
    }

    var processKind: BreakdownKind? {
        switch self {
        case .cpu: return .cpu
        case .gpu: return .gpu
        case .memory: return .memory
        case .power: return .energy
        case .network: return .network
        case .disk, .battery, .fan, .connectedDevices: return nil
        }
    }
}

extension MenuBarMetric {
    var detailKind: MetricDetailKind {
        switch self {
        case .cpu, .cpuTemperature:
            return .cpu
        case .gpu, .gpuTemperature:
            return .gpu
        case .memory:
            return .memory
        case .network:
            return .network
        case .diskUsage, .diskActivity:
            return .disk
        case .battery, .batteryTemperature, .peripheralBattery:
            return .battery
        case .batteryTime, .power:
            return .power
        case .fanSpeed:
            return .fan
        case .connectedDevices:
            return .connectedDevices
        }
    }
}

struct ActivityMonitorButton: View {
    @ObservedObject private var l10n = L10n.shared
    @State private var isHovered = false

    var body: some View {
        Button {
            let fallback = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
            let url = NSWorkspace.shared
                .urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") ?? fallback
            NSWorkspace.shared.open(url)
        } label: {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.primary.opacity(isHovered ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPress())
        .onHover { isHovered = $0 }
        .help(l10n.s.monitorOpenActivityMonitor)
        .accessibilityLabel(l10n.s.monitorOpenActivityMonitor)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// Each panel has its own generation. A newer refresh retires both
/// delayed starts and already running reads without cancelling the sampler.
@MainActor
struct PanelProcessFeed: DynamicProperty {
    @State private(set) var rows: [ProcessUsage] = []
    @State private(set) var loading = false
    @State private var generation = 0
    @State private var networkActive = false

    func monitorNetwork(_ enabled: Bool) {
        guard enabled != networkActive else { return }
        networkActive = enabled
        let service = ProcessUsageService.shared
        if enabled { service.startNetworkMonitoring() }
        else { service.stopNetworkMonitoring() }
    }

    func clear() {
        generation &+= 1
        rows = []
        loading = false
        monitorNetwork(false)
    }

    func refresh(_ kind: BreakdownKind, limit: Int, force: Bool, delay: TimeInterval,
                 accepts: @escaping () -> Bool, willRead: @escaping () -> Void = {},
                 sample: @escaping () -> [ProcessUsage], retry: @escaping () -> Void) {
        if force {
            let previous = ProcessUsageService.shared.cachedTop(kind, limit: limit)
            rows = previous ?? []
            loading = previous == nil
        }

        generation &+= 1
        let ticket = generation
        let current = { generation == ticket && accepts() }
        let begin = {
            guard current() else { return }
            willRead()
            loading = rows.isEmpty
            DispatchQueue.global(qos: .utility).async {
                let result = sample()
                let warming = kind == .network && ProcessUsageService.shared.networkMonitoringIsWarmingUp
                DispatchQueue.main.async {
                    guard current() else { return }
                    let needsRetry = result.isEmpty && warming
                    loading = needsRetry
                    if rows.isEmpty || !result.isEmpty { rows = result }
                    if needsRetry { retry() }
                }
            }
        }
        guard delay > 0 else { begin(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { begin() }
    }
}

struct MetricDetailView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var speed = SpeedTest.shared
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(DefaultsKey.temperatureUnit) private var temperatureUnit = TemperatureUnit.celsius.rawValue
    @AppStorage(DefaultsKey.monitorInterval) private var monitorInterval = 2
    @AppStorage(DefaultsKey.networkSpeedUnit) private var speedUnit = NetworkSpeedUnit.bytes
    let kind: MetricDetailKind
    private var processes = PanelProcessFeed()
    @State private var lastProcessRefresh = Date.distantPast
    private let processLimit = 15

    init(kind: MetricDetailKind) {
        self.kind = kind
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summaryCard
            detailCard
            if kind == .network {
                speedTestCard
            }
            if kind.processKind != nil {
                processCard
            }
        }
        .onAppear { startDetail() }
        .onChange(of: kind) { _, _ in startDetail() }
        .onReceive(monitor.$snapshot) { _ in refreshProcessRows(force: false) }
        .onDisappear { processes.clear() }
    }

    private func startDetail() {
        processes.monitorNetwork(kind == .network)
        refreshProcessRows(force: true, delay: 0.2)
    }

    private var summaryCard: some View {
        let headline = summary(monitor.snapshot)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(summaryColor)
                    .frame(width: 30, height: 30)
                    .background(summaryColor.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(headline.value)
                        .contentTransition(.numericText())
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(headline.subtitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            graph
        }
        .panelCard()
    }

    @ViewBuilder
    private var graph: some View {
        switch kind {
        case .cpu:
            historyGraph(monitor.snapshot.cpuHistory, color: summaryColor)
        case .gpu:
            historyGraph(monitor.snapshot.gpuHistory, color: summaryColor)
        case .memory:
            historyGraph(MonitorMemoryMetric.current.history(in: monitor.snapshot),
                         color: summaryColor)
        case .network:
            networkGraph
        case .disk:
            diskGraph
        case .battery:
            if PowerSampler.hasInternalBattery {
                historyGraph(monitor.snapshot.batteryHistory, color: summaryColor)
            }
        case .power:
            let peak = MetricFormat.graphCeiling(monitor.snapshot.systemPowerHistory.max() ?? 0, unitStep: 1000)
            historyGraph(monitor.snapshot.systemPowerHistory, color: summaryColor, maxValue: peak,
                         ceilingLabel: MetricFormat.watts(peak))
        case .fan, .connectedDevices:
            EmptyView()
        }
    }

    @ViewBuilder
    private func historyGraph(_ values: [Double], color: Color, maxValue: Double = 1,
                              ceilingLabel: String = MetricFormat.percent(1)) -> some View {
        if values.count >= 2 {
            Sparkline(values: values,
                      color: color,
                      maxValue: maxValue,
                      showsZeroBaseline: true)
                .frame(height: 38)
                .graphCeilingLabel(ceilingLabel)
        }
    }

    @ViewBuilder
    private var networkGraph: some View {
        let down = monitor.snapshot.netDownHistory
        let up = monitor.snapshot.netUpHistory
        if down.count >= 2 || up.count >= 2 {
            let inBits = speedUnit == .bits
            let peak = MetricFormat.networkGraphCeiling(max(down.max() ?? 0, up.max() ?? 0, 1),
                                                        inBits: inBits)
            ZStack {
                Sparkline(values: down, color: .accentColor, maxValue: peak, showsZeroBaseline: true)
                Sparkline(values: up,
                          color: PanelMetricColor.green(for: colorScheme),
                          maxValue: peak,
                          fillOpacity: 0.08)
            }
            .frame(height: 38)
            .graphCeilingLabel(MetricFormat.networkRate(peak, inBits: inBits))
        }
    }

    @ViewBuilder
    private var diskGraph: some View {
        let read = monitor.snapshot.diskReadHistory
        let write = monitor.snapshot.diskWriteHistory
        if read.count >= 2 || write.count >= 2 {
            let peak = MetricFormat.graphCeiling(max(read.max() ?? 0, write.max() ?? 0, 1), unitStep: 1024)
            ZStack {
                Sparkline(values: read, color: summaryColor, maxValue: peak, showsZeroBaseline: true)
                Sparkline(values: write,
                          color: PanelMetricColor.pink(for: colorScheme),
                          maxValue: peak,
                          fillOpacity: 0.08)
            }
            .frame(height: 38)
            .graphCeilingLabel(MetricFormat.bytesPerSec(peak))
        }
    }

    private var detailCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(detailRows) { row in
                detailRow(row)
            }
        }
        .panelCard()
    }

    private var speedTestCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if speed.isRunning {
                    ProgressView().controlSize(.small)
                    Text(l10n.s.speedTestTesting)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        speed.start()
                    } label: {
                        Label(speed.downloadMbps == nil ? l10n.s.speedTestRun : l10n.s.speedTestAgain,
                              systemImage: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                if let down = speed.downloadMbps, let up = speed.uploadMbps {
                    Text("↓\(mbps(down)) ↑\(mbps(up)) Mbps")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
            }
            if case .failed = speed.phase {
                Text(l10n.s.speedTestFailed)
                    .font(.system(size: 10))
                    .foregroundStyle(PanelMetricColor.orange(for: colorScheme))
            } else if let latency = speed.latencyMs {
                Text("\(l10n.s.speedTestLatency): \(Int(latency.rounded())) ms")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .panelCard()
    }

    private var processCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(processTitle)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                ActivityMonitorButton()
            }
            if processes.rows.isEmpty {
                Text(processes.loading ? l10n.s.breakdownMeasuring : emptyProcessText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(processes.rows) { row in
                    ProcessUsageRow(row: row, value: processValue(row))
                }
            }
        }
        .panelCard()
    }

    private var detailRows: [MetricDetailRow] {
        let snapshot = monitor.snapshot
        switch kind {
        case .cpu, .gpu:
            let cpu = kind == .cpu
            let usage = cpu ? snapshot.cpuUsage : snapshot.gpuUsage
            let degrees = cpu ? snapshot.cpuTemperature : snapshot.gpuTemperature
            var values = [
                row(l10n.s.usageSection, usage.map(MetricFormat.percent) ?? l10n.s.networkMeasuring),
                row(l10n.s.temperatures, degrees.map(formatTemperature) ?? l10n.s.monitorUnavailable)
            ]
            if cpu { values.append(row(l10n.s.systemUptime, SystemSection.uptimeString())) }
            return values
        case .memory:
            let metric = MonitorMemoryMetric.current
            let memoryValue = metric.value(in: snapshot)
            let used = memoryValue.map(formatMemory) ?? l10n.s.networkMeasuring
            let total = snapshot.memoryTotal.map(formatMemory) ?? "-"
            var rows = [
                row(metric.title(in: l10n.s), "\(used) / \(total)"),
                row(l10n.s.memoryPressure, pressureText(snapshot.memoryPressure), showsPressure: true),
            ]
            let extras = [(l10n.s.memoryCompressed, snapshot.memoryCompressed),
                          (l10n.s.memoryCachedFiles, snapshot.memoryCached),
                          (l10n.s.memorySwapUsed, snapshot.memorySwapUsed)]
            for (title, bytes) in extras {
                if let bytes { rows.append(row(title, formatMemory(bytes))) }
            }
            return rows
        case .network:
            return [
                row(l10n.s.networkDownload,
                    snapshot.netDownBytesPerSec.map { MetricFormat.networkRate($0) } ?? l10n.s.networkMeasuring),
                row(l10n.s.networkUpload,
                    snapshot.netUpBytesPerSec.map { MetricFormat.networkRate($0) } ?? l10n.s.networkMeasuring),
                row(l10n.s.networkThisSession, sessionNetworkText(snapshot)),
            ]
        case .disk: return diskRows(snapshot.disk)
        case .battery: return batteryRows(snapshot)
        case .power: return powerRows(snapshot.power)
        case .fan:
            let strings = FeatureStrings.fanControl(l10n.language)
            guard !snapshot.fanSpeeds.isEmpty else {
                return [row(strings.menuBarTitle, l10n.s.monitorUnavailable)]
            }
            return snapshot.fanSpeeds.enumerated().map { index, rpm in
                row(String(format: strings.fanNameFormat, index + 1),
                    String(format: strings.rpmFormat, Int(rpm.rounded())))
            }
        case .connectedDevices:
            let strings = FeatureStrings.connectedDevices(l10n.language)
            guard !snapshot.connectedDevices.isEmpty else {
                return [row(strings.noDevices, "")]
            }
            return snapshot.connectedDevices.map { device in
                row(id: device.id,
                    device.name.isEmpty ? strings.unnamedDevice : device.name,
                    device.vendorName ?? "",
                    symbolName: "cable.connector")
            }
        }
    }

    private func summary(_ snapshot: SystemSnapshot) -> (value: String, subtitle: String) {
        let s = l10n.s
        let power = snapshot.power
        switch kind {
        case .cpu, .gpu:
            let usage = kind == .cpu ? snapshot.cpuUsage : snapshot.gpuUsage
            let degrees = kind == .cpu ? snapshot.cpuTemperature : snapshot.gpuTemperature
            return (usage.map(MetricFormat.percent) ?? "-", degrees.map(formatTemperature) ?? s.temperatures)
        case .memory:
            guard let used = MonitorMemoryMetric.current.value(in: snapshot),
                  let total = snapshot.memoryTotal else { return ("-", s.memoryPressure) }
            let ratio = total > 0 ? MetricFormat.percent(Double(used) / Double(total)) : "-"
            return (ratio, "\(formatMemory(used)) / \(formatMemory(total))")
        case .network:
            func rate(_ bytes: Double?) -> String {
                bytes.map { MetricFormat.networkRateCompact($0) } ?? "-"
            }
            return (rate(snapshot.netDownBytesPerSec), "\(s.networkUpload) \(rate(snapshot.netUpBytesPerSec))")
        case .disk:
            guard let drive = primaryDisk(from: snapshot.disk) else { return ("-", s.diskNoDisks) }
            return (MetricFormat.percent(drive.usedFraction), "\(MetricFormat.diskBytes(drive.freeBytes)) \(s.diskAvailable)")
        case .battery:
            guard PowerSampler.hasInternalBattery else {
                let device = PeripheralBatterySupport.sorted(snapshot.peripheralBatteries).first
                return (device.map { "\($0.percent)%" } ?? "-", device?.name ?? s.peripheralBatteryNoDevices)
            }
            let state = BatteryPowerSupport.state(isCharging: power?.isCharging == true,
                                                   externalConnected: power?.externalConnected == true,
                                                   hasBattery: true)
            return (power?.chargePercent.map { "\($0)%" } ?? "-", powerStateText(state))
        case .power:
            return (power?.systemWatts.map(MetricFormat.wattsCompact) ?? "-", powerSubtitle(power))
        case .fan:
            let labels = FeatureStrings.fanControl(l10n.language)
            guard let speed = snapshot.fanSpeeds.first else { return ("-", labels.menuBarTitle) }
            return (String(format: labels.rpmFormat, Int(speed.rounded())), String(format: labels.fanNameFormat, 1))
        case .connectedDevices:
            let count = snapshot.connectedDevices.count
            return (String(count), FeatureStrings.connectedDevices(l10n.language).formattedCount(count))
        }
    }

    private var summaryColor: Color {
        switch kind {
        case .cpu, .network:
            return .accentColor
        case .gpu:
            return PanelMetricColor.cyan(for: colorScheme)
        case .memory:
            return PanelMetricColor.mint(for: colorScheme)
        case .disk:
            return PanelMetricColor.yellow(for: colorScheme)
        case .battery:
            return PanelMetricColor.green(for: colorScheme)
        case .power:
            return PanelMetricColor.orange(for: colorScheme)
        case .fan, .connectedDevices:
            return PanelMetricColor.cyan(for: colorScheme)
        }
    }

    private var emptyProcessText: String {
        switch kind {
        case .power: return l10n.s.energyAppsIdle
        case .network: return l10n.s.networkAppsIdle
        default: return l10n.s.breakdownMeasuring
        }
    }

    private var processTitle: String {
        switch kind {
        case .power: return l10n.s.energyAppsTitle
        case .network: return l10n.s.networkApps
        default: return l10n.s.usageSection
        }
    }

    @ViewBuilder
    private func detailRow(_ row: MetricDetailRow) -> some View {
        if row.wrapsValue {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(row.value)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(spacing: 8) {
                if let symbolName = row.symbolName {
                    Image(systemName: symbolName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                }
                Text(row.title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if row.showsPressure, case .memory = kind {
                    PressureIndicator(pressure: monitor.snapshot.memoryPressure)
                } else {
                    Text(row.value)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private func row(id: String? = nil,
                     _ title: String,
                     _ value: String,
                     showsPressure: Bool = false,
                     wrapsValue: Bool = false,
                     symbolName: String? = nil) -> MetricDetailRow {
        MetricDetailRow(id: id ?? title,
                        title: title,
                        value: value,
                        showsPressure: showsPressure,
                        wrapsValue: wrapsValue,
                        symbolName: symbolName)
    }

    private func refreshProcessRows(force: Bool, delay: TimeInterval = 0) {
        guard let source = kind.processKind else { return }
        if !force {
            let period = source.processRefreshInterval(configuredMonitorInterval: monitorInterval)
            guard Date().timeIntervalSince(lastProcessRefresh) >= 0.8 * period else { return }
        }
        let interval = TimeInterval(Defaults.sanitizedMonitorInterval(monitorInterval))
        let snapshot = monitor.snapshot
        let cpu = snapshot.cpuUsage.map { $0 * 100 }
        let gpu = snapshot.gpuUsage.map { $0 * 100 }
        let limit = processLimit
        processes.refresh(source, limit: limit, force: force, delay: delay,
                          accepts: { kind.processKind == source },
                          willRead: { lastProcessRefresh = Date() },
                          sample: {
                              ProcessUsageService.shared.top(source, limit: limit, sampleInterval: interval,
                                                             cpuPercentage: cpu, gpuPercentage: gpu)
                          }, retry: { refreshProcessRows(force: true, delay: 1) })
    }

    private func processValue(_ row: ProcessUsage) -> String {
        switch kind {
        case .memory:
            return formatMemory(UInt64(row.value))
        case .network:
            let down = row.networkDownBytesPerSec ?? 0
            let up = row.networkUpBytesPerSec ?? 0
            return "↓\(MetricFormat.networkRateCompact(down)) ↑\(MetricFormat.networkRateCompact(up))"
        default:
            return String(format: "%.1f%%", locale: MetricFormat.locale, row.value)
        }
    }

    private func primaryDisk(from reading: DiskReading?) -> DiskDeviceReading? {
        guard let devices = reading?.devices, !devices.isEmpty else { return nil }
        return devices.first(where: { $0.isInternal }) ?? devices.first
    }

    private func diskActivity(from reading: DiskReading?) -> (read: Double, write: Double)? {
        guard let reading else { return nil }
        var totals: (read: Double, write: Double)?
        for device in reading.uniqueIODevices {
            guard device.readBytesPerSec != nil || device.writeBytesPerSec != nil else { continue }
            let previous = totals ?? (read: 0, write: 0)
            totals = (previous.read + (device.readBytesPerSec ?? 0),
                      previous.write + (device.writeBytesPerSec ?? 0))
        }
        return totals
    }

    private func formatTemperature(_ celsius: Double) -> String {
        MetricFormat.temperature(celsius, unit: displayTemperatureUnit)
    }

    private var displayTemperatureUnit: TemperatureUnit {
        TemperatureUnit(rawValue: temperatureUnit) ?? .celsius
    }

    private func formatMemory(_ bytes: UInt64) -> String {
        Self.memoryFormatter.string(fromByteCount: Int64(bytes))
    }

    private func pressureText(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: return l10n.s.pressureNormal
        case .warning: return l10n.s.pressureWarning
        case .critical: return l10n.s.pressureCritical
        case .unknown: return "-"
        }
    }

    private func sessionNetworkText(_ snapshot: SystemSnapshot) -> String {
        guard let down = snapshot.netTotalDown, let up = snapshot.netTotalUp else { return "-" }
        return "↓\(MetricFormat.bytes(down))  ↑\(MetricFormat.bytes(up))"
    }

    private func adapterText(_ power: PowerReading?) -> String {
        guard let power else { return "-" }
        if power.externalConnected, let adapter = power.adapterWatts {
            return MetricFormat.watts(adapter)
        }
        if power.externalConnected { return l10n.s.powerPluggedIn }
        return "-"
    }

    private func batteryFlowText(_ power: PowerReading?) -> String {
        guard let flow = power?.batteryWatts else { return "-" }
        let label = flow >= 0 ? l10n.s.powerCharging : l10n.s.powerOnBattery
        return "\(MetricFormat.watts(abs(flow))) · \(label)"
    }

    private func powerSubtitle(_ power: PowerReading?) -> String {
        guard let power else { return l10n.s.powerUnavailable }
        if power.externalConnected { return l10n.s.powerPluggedIn }
        if power.hasBattery { return l10n.s.powerOnBattery }
        return l10n.s.powerUnavailable
    }

    private func powerStateText(_ state: BatteryPowerSupport.State) -> String {
        switch state {
        case .charging: return l10n.s.powerCharging
        case .externalPower: return l10n.s.powerPluggedIn
        case .onBattery: return l10n.s.powerOnBattery
        case .unavailable: return l10n.s.powerUnavailable
        }
    }

    private func diskRows(_ reading: DiskReading?) -> [MetricDetailRow] {
        let s = l10n.s
        guard let drive = primaryDisk(from: reading) else { return [row(s.diskSection, s.diskNoDisks)] }
        let usage = MetricFormat.percent(drive.usedFraction)
        var result = [row(drive.name, "\(usage) \(s.diskUsed)"),
                      row(s.diskAvailable, MetricFormat.diskBytes(drive.freeBytes))]
        if let bytes = drive.purgeableBytes, bytes >= 500_000_000 {
            result.append(row(s.diskPurgeable, MetricFormat.diskBytes(bytes)))
        }
        let rates = diskActivity(from: reading)
        for (label, rate) in [(s.diskRead, rates?.read), (s.diskWrite, rates?.write)] {
            result.append(row(label, rate.map { MetricFormat.bytesPerSec($0) } ?? s.networkMeasuring))
        }
        return result
    }

    private func batteryRows(_ snapshot: SystemSnapshot) -> [MetricDetailRow] {
        let s = l10n.s
        let devices = snapshot.peripheralBatteries
        let accessories = devices.isEmpty
            ? [row(s.monitorShowPeripheralBattery, s.peripheralBatteryNoDevices, wrapsValue: true)]
            : PeripheralBatterySupport.sorted(devices).prefix(5).map { row($0.name, "\($0.percent)%") }
        guard PowerSampler.hasInternalBattery else { return accessories }
        let battery = snapshot.power
        let charge = battery?.chargePercent.map { "\($0)%" } ?? s.networkMeasuring
        let health = battery?.healthPercent.map { "\(Int($0.rounded()))%" } ?? "-"
        let temperature = snapshot.batteryTemperature.map(formatTemperature) ?? s.monitorUnavailable
        return [row(s.batteryCharge, charge), row(s.powerBattery, batteryFlowText(battery)),
                row(s.temperatures, temperature), row(s.powerHealth, health),
                row(s.powerCycles, battery?.cycleCount.map(String.init) ?? "-")] + accessories
    }

    private func powerRows(_ power: PowerReading?) -> [MetricDetailRow] {
        let s = l10n.s
        let system = power?.systemWatts.map(MetricFormat.watts) ?? s.networkMeasuring
        var result = [row(s.powerSystem, system), row(s.powerAdapter, adapterText(power))]
        guard PowerSampler.hasInternalBattery else { return result }
        result.append(row(s.powerBattery, batteryFlowText(power)))
        guard let power, power.hasBattery, !power.isCharging, !power.externalConnected else { return result }
        let labels = FeatureStrings.batteryTime(l10n.language)
        let estimate = power.timeRemainingSeconds.flatMap(BatteryTimeSupport.formatted)
        result.append(row(labels.title, estimate ?? labels.calculating))
        return result
    }

    private func mbps(_ value: Double) -> String {
        value >= 100 ? String(format: "%.0f", locale: MetricFormat.locale, value)
                     : String(format: "%.1f", locale: MetricFormat.locale, value)
    }

    private static let memoryFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()
}

private struct MetricDetailRow: Identifiable {
    let id: String
    let title: String
    let value: String
    var showsPressure = false
    var wrapsValue = false
    var symbolName: String?
}
