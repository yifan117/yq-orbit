// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit

/// A live reading the user can pin next to the menu bar icon.
enum MenuBarMetric: String, CaseIterable, Identifiable {
    case cpu, gpu, memory, cpuTemperature, gpuTemperature, batteryTemperature, network, diskUsage, diskActivity, battery, batteryTime, peripheralBattery, power, fanSpeed, connectedDevices

    var id: String { rawValue }

    var defaultsKey: String {
        switch self {
        case .cpu: return DefaultsKey.menuBarCPU
        case .gpu: return DefaultsKey.menuBarGPU
        case .memory: return DefaultsKey.menuBarMemory
        case .cpuTemperature: return DefaultsKey.menuBarCPUTemperature
        case .gpuTemperature: return DefaultsKey.menuBarGPUTemperature
        case .batteryTemperature: return DefaultsKey.menuBarBatteryTemperature
        case .network: return DefaultsKey.menuBarNetwork
        case .diskUsage: return DefaultsKey.menuBarDiskUsage
        case .diskActivity: return DefaultsKey.menuBarDiskActivity
        case .battery: return DefaultsKey.menuBarBattery
        case .batteryTime: return DefaultsKey.menuBarBatteryTime
        case .peripheralBattery: return DefaultsKey.menuBarPeripheralBattery
        case .power: return DefaultsKey.menuBarPower
        case .connectedDevices: return DefaultsKey.menuBarConnectedDevices
        case .fanSpeed: return DefaultsKey.menuBarFanSpeed
        }
    }

    var symbolName: String {
        switch self {
        case .cpu: return "cpu"
        case .gpu: return "rectangle.connected.to.line.below"
        case .memory: return "memorychip"
        case .cpuTemperature: return "cpu"
        case .gpuTemperature: return "rectangle.connected.to.line.below"
        case .batteryTemperature: return "battery.100"
        case .network: return "network"
        case .diskUsage: return "internaldrive"
        case .diskActivity: return "internaldrive.fill"
        case .battery: return "battery.100"
        case .batteryTime: return "clock"
        case .peripheralBattery: return "keyboard"
        case .connectedDevices: return "cable.connector"
        case .power: return "powerplug.fill"
        case .fanSpeed: return "fanblades"
        }
    }

    func title(_ strings: Strings) -> String {
        switch self {
        case .cpu: return strings.monitorShowCPU
        case .gpu: return strings.monitorShowGPU
        case .memory: return strings.monitorShowMemory
        case .cpuTemperature: return strings.monitorShowCPUTemperature
        case .gpuTemperature: return strings.monitorShowGPUTemperature
        case .batteryTemperature: return strings.monitorShowBatteryTemperature
        case .network: return strings.monitorShowNetwork
        case .diskUsage: return strings.monitorItemDiskUsage
        case .diskActivity: return strings.monitorItemDiskActivity
        case .battery: return strings.batteryLabel
        case .batteryTime: return FeatureStrings.batteryTime(L10n.shared.language).title
        case .peripheralBattery: return strings.monitorShowPeripheralBattery
        case .connectedDevices: return FeatureStrings.connectedDevices(L10n.shared.language).title
        case .power: return strings.monitorShowPowerLabel
        case .fanSpeed: return FeatureStrings.fanControl(L10n.shared.language).menuBarTitle
        }
    }

    static let defaultOrder: [MenuBarMetric] = [
        .cpu, .cpuTemperature,
        .gpu, .gpuTemperature,
        .memory,
        .battery, .batteryTime, .batteryTemperature, .peripheralBattery,
        .network, .diskUsage, .diskActivity, .connectedDevices, .power, .fanSpeed,
    ]

    static func order(in defaults: UserDefaults) -> [MenuBarMetric] {
        let raw = defaults.string(forKey: DefaultsKey.menuBarMetricOrder) ?? ""
        return Defaults.sanitizedMenuBarMetricOrder(raw).compactMap(MenuBarMetric.init(rawValue:))
    }

    static func setOrder(_ order: [MenuBarMetric], in defaults: UserDefaults = .standard) {
        let raw = order.map(\.rawValue).joined(separator: ",")
        defaults.set(raw, forKey: DefaultsKey.menuBarMetricOrder)
    }

    /// The hub feature this metric belongs to; temperatures ride with their
    /// parent metric. A pinned metric whose feature is off in the hub stays
    /// pinned in defaults but stops rendering (and sampling) until it returns.
    var feature: AppFeature {
        switch self {
        case .cpu, .cpuTemperature: return .monitorCPU
        case .gpu, .gpuTemperature: return .monitorGPU
        case .memory: return .monitorMemory
        case .network: return .monitorNetwork
        case .diskUsage, .diskActivity: return .monitorDisk
        case .connectedDevices: return .connectedDevices
        case .battery, .batteryTime, .batteryTemperature, .peripheralBattery, .power: return .monitorPower
        case .fanSpeed: return .fanControl
        }
    }

    var isAvailableOnCurrentHardware: Bool {
        switch self {
        case .battery, .batteryTime, .batteryTemperature:
            return PowerSampler.hasInternalBattery
        case .fanSpeed:
            return SystemMonitor.fanTelemetryAvailable
        default:
            return true
        }
    }

    private func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: defaultsKey)
            && defaults.bool(forKey: feature.availabilityKey)
            && isAvailableOnCurrentHardware
    }

    static func enabled(in defaults: UserDefaults) -> [MenuBarMetric] {
        order(in: defaults).filter { $0.isEnabled(in: defaults) }
    }

    static func anyEnabled(in defaults: UserDefaults) -> Bool {
        allCases.contains { $0.isEnabled(in: defaults) }
    }
}

enum MenuBarPreset: String, CaseIterable {
    case readable, dense

    static var current: MenuBarPreset {
        let raw = UserDefaults.standard.string(forKey: DefaultsKey.menuBarPreset) ?? ""
        let preset = Defaults.sanitizedMenuBarPreset(raw)
        return MenuBarPreset(rawValue: preset) ?? .dense
    }
}

/// How the Memory metric appears in the menu bar: a colored pressure dot, the
/// percentage of RAM in use, or both.
enum MemoryMenuBarStyle: String, CaseIterable {
    case dot, percent, both

    static var current: MemoryMenuBarStyle {
        let raw = UserDefaults.standard.string(forKey: DefaultsKey.menuBarMemoryStyle) ?? ""
        let style = Defaults.sanitizedMenuBarMemoryStyle(raw)
        return MemoryMenuBarStyle(rawValue: style) ?? .percent
    }

    var showsDot: Bool { self == .dot || self == .both }
    var showsPercent: Bool { self == .percent || self == .both }
}

/// Which memory figure the monitor displays across the menu bar and panel.
enum MonitorMemoryMetric: String, CaseIterable {
    case used, app

    static var current: MonitorMemoryMetric {
        let raw = UserDefaults.standard.string(forKey: DefaultsKey.monitorMemoryMetric) ?? ""
        let metric = Defaults.sanitizedMonitorMemoryMetric(raw)
        return MonitorMemoryMetric(rawValue: metric) ?? .used
    }

    func value(in snapshot: SystemSnapshot) -> UInt64? {
        MetricFormat.selectedMemory(used: snapshot.memoryUsed,
                                    app: snapshot.memoryAppUsed,
                                    metric: rawValue)
    }

    func history(in snapshot: SystemSnapshot) -> [Double] {
        self == .app ? snapshot.memoryAppHistory : snapshot.memoryHistory
    }

    func title(in strings: Strings) -> String {
        self == .app ? strings.memoryMetricApp : strings.memoryMetricUsed
    }
}

enum MenuBarLabelStyle: String, CaseIterable {
    case compact, classic

    static var current: MenuBarLabelStyle {
        let raw = UserDefaults.standard.string(forKey: DefaultsKey.menuBarLabelStyle) ?? ""
        let style = Defaults.sanitizedMenuBarLabelStyle(raw)
        return MenuBarLabelStyle(rawValue: style) ?? .compact
    }
}

/// One drawable piece of the menu bar text: plain (adaptive) text, or the memory
/// pressure dot, which carries a green/yellow/red color.
enum MenuBarSegment {
    case text(String)
    case symbol(String)
    case largeSymbol(String)
    case metricBlock(label: String, value: String, minimumValue: String, style: MenuBarBlockStyle,
                     pressure: MemoryPressure?, warning: BatteryWarning = .none)
    case usageBarBlock(label: String, fraction: Double?, style: MenuBarBlockStyle, pressure: MemoryPressure?)
    case networkBlock(down: String, up: String, style: MenuBarBlockStyle)
    case diskActivityBlock(read: String, write: String, style: MenuBarBlockStyle)
    case batteryBlock(percent: Int, isCharging: Bool, externalConnected: Bool,
                      warning: BatteryWarning = .none, style: MenuBarBlockStyle)
    case dot(MemoryPressure)
    case separator
}

enum MenuBarBlockStyle {
    case readable, dense
}

/// Builds the compact content shown next to the icon.
///
/// Output is a list of segments so two consumers stay in sync: the status item
/// turns them into a colored attributed string, and the onboarding preview into
/// SwiftUI views. Labels are intentionally abbreviated because the menu bar is
/// a scarce space, especially on notched MacBooks.
enum MenuBarRenderer {
    private static let stackedFontSize: CGFloat = 9.4
    private static let singleLineFontSize: CGFloat = 11.6
    private static let statusTextGapColumns = 1
    private static let countdownColumns = 7
    private static let glyphAndButtonChrome: CGFloat = 26
    private static let separatorWidth = 3
    private static let rateBlockReservedLines = [
        "↓999Kb", "↑999Kb", "R8888B", "W8888B",
        "↓8888M", "↑8888M", "R8888M", "W8888M",
    ]
    private static let blockImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        // The keys embed live metric values, so continuously changing numbers
        // mint new entries all day; the byte ceiling keeps that harmless.
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    /// Estimated bitmap bytes of a rendered block at 2x backing scale.
    private static func blockImageCost(_ image: NSImage) -> Int {
        max(1, Int(image.size.width * image.size.height) * 16)
    }

    static func lines(for snapshot: SystemSnapshot,
                      metrics: [MenuBarMetric],
                      allowStacked: Bool = true) -> [[MenuBarSegment]] {
        let row = segments(for: snapshot, metrics: metrics, allowStacked: allowStacked)
        return row.isEmpty ? [] : [row]
    }

    static func segments(for snapshot: SystemSnapshot,
                         metrics: [MenuBarMetric],
                         allowStacked: Bool = true) -> [MenuBarSegment] {
        blockSegments(for: snapshot, metrics: metrics, style: .dense)
    }

    static func usesStackedLayout(for snapshot: SystemSnapshot,
                                  metrics: [MenuBarMetric],
                                  allowStacked: Bool = true) -> Bool {
        // Labels and values stack inside an attachment. The title itself
        // always occupies a single row, even with a countdown.
        false
    }

    static func statusFont(stacked: Bool) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: statusFontSize(stacked: stacked),
                                    weight: stacked ? .semibold : .medium)
    }

    static func statusFontSize(stacked: Bool) -> CGFloat {
        stacked ? stackedFontSize : singleLineFontSize
    }

    static func statusLineHeight(stacked: Bool) -> CGFloat {
        stacked ? 10.2 : 14
    }

    static func networkBlockFontSize(style: MenuBarBlockStyle) -> CGFloat {
        style == .readable ? 9.8 : 9.2
    }

    static func networkBlockLineHeight(style: MenuBarBlockStyle) -> CGFloat {
        style == .readable ? 11.0 : 10.0
    }

    static func rateBlockWidth(style: MenuBarBlockStyle) -> CGFloat {
        rateBlockWidth(candidates: rateBlockReservedLines, style: style)
    }

    static func usageBarSize(style: MenuBarBlockStyle, showsPressure: Bool) -> CGSize {
        let baseWidth: CGFloat = style == .readable ? 21 : 19
        return CGSize(width: baseWidth + (showsPressure ? 7 : 0),
                      height: style == .readable ? 22 : 20)
    }

    static func reservedStatusItemLength(for metrics: [MenuBarMetric],
                                         includesCountdown: Bool,
                                         allowStacked: Bool = true) -> CGFloat {
        let font = statusFont(stacked: false)
        let estimated = NSMutableAttributedString()
        if includesCountdown {
            estimated.append(NSAttributedString(string: "888 min  "))
        }
        let fanCount = metrics.contains(.fanSpeed) ? SystemMonitor.fanTelemetryCount : 0
        estimated.append(attributed(for: estimatedSnapshot(fanCount: fanCount),
                                    metrics: metrics,
                                    allowStacked: allowStacked && !includesCountdown,
                                    linePrefix: includesCountdown ? " " : ""))
        guard estimated.length > 0 else { return NSStatusItem.variableLength }

        estimated.addAttribute(.font, value: font, range: NSRange(location: 0, length: estimated.length))
        let rect = estimated.boundingRect(with: NSSize(width: 2000, height: 80),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(glyphAndButtonChrome + rect.width + 8)
    }

    static func reservedContentColumns(for metrics: [MenuBarMetric],
                                       includesCountdown: Bool,
                                       allowStacked: Bool = true) -> Int {
        guard !metrics.isEmpty || includesCountdown else { return 0 }
        let spacing = includesCountdown || MenuBarPreset.current == .readable ? separatorWidth : 1
        var columns = includesCountdown ? countdownColumns : 0
        for (position, metric) in metrics.enumerated() {
            if position > 0 { columns += spacing }
            else if includesCountdown { columns += 2 }
            columns += reservedWidth(for: metric)
        }
        return columns + statusTextGapColumns
    }

    private static func blockSegments(for snapshot: SystemSnapshot,
                                      metrics: [MenuBarMetric],
                                      style: MenuBarBlockStyle) -> [MenuBarSegment] {
        var groups: [[MenuBarSegment]] = []
        let appearance = MenuBarMetricAppearance.current
        let usesBars = appearance == .bars
        let combineTemperatures = appearance.allowsCombinedTemperatures
            && UserDefaults.standard.bool(forKey: DefaultsKey.menuBarCombineTemperatures)
        let enabled = Set(metrics)
        var renderedCPU = false
        var renderedGPU = false
        var renderedBattery = false

        for metric in metrics {
            switch metric {
            case .cpu, .cpuTemperature, .gpu, .gpuTemperature:
                let cpu = metric == .cpu || metric == .cpuTemperature
                if combineTemperatures {
                    guard !(cpu ? renderedCPU : renderedGPU) else { continue }
                    if cpu { renderedCPU = true } else { renderedGPU = true }
                }
                let usageKey: MenuBarMetric = cpu ? .cpu : .gpu
                let thermalKey: MenuBarMetric = cpu ? .cpuTemperature : .gpuTemperature
                let showUsage = combineTemperatures ? enabled.contains(usageKey) : metric == usageKey
                let showHeat = combineTemperatures ? enabled.contains(thermalKey) : metric == thermalKey
                let usage = cpu ? snapshot.cpuUsage : snapshot.gpuUsage
                let heat = cpu ? snapshot.cpuTemperature : snapshot.gpuTemperature
                if let reading = processor(cpu ? "CPU" : "GPU",
                                           usage: showUsage ? usage : nil,
                                           heat: showHeat ? heat : nil,
                                           bars: usesBars, style: style) {
                    groups.append([reading])
                }
            case .battery, .batteryTemperature:
                if combineTemperatures && renderedBattery { continue }
                renderedBattery = combineTemperatures
                let showCharge = combineTemperatures ? enabled.contains(.battery) : metric == .battery
                let showHeat = combineTemperatures ? enabled.contains(.batteryTemperature) : metric == .batteryTemperature
                let power = snapshot.power
                let percent = showCharge ? power?.chargePercent : nil
                let heat = showHeat ? snapshot.batteryTemperature.map(temperatureCompact) : nil
                switch (percent, heat) {
                case let (charge?, temperature?):
                    let value = "\(min(100, max(0, charge)))% \(temperature)"
                    groups.append([.metricBlock(label: "BAT", value: value, minimumValue: "100% 999°",
                                                style: style, pressure: nil, warning: batteryWarning(for: power))])
                case let (charge?, nil):
                    groups.append([.batteryBlock(percent: charge, isCharging: power?.isCharging ?? false,
                                                 externalConnected: power?.externalConnected ?? false,
                                                 warning: batteryWarning(for: power), style: style)])
                case let (nil, temperature?):
                    groups.append([.metricBlock(label: temperatureLabel("BAT"), value: temperature,
                                                minimumValue: "999°", style: style, pressure: nil)])
                case (nil, nil): break
                }
            case .batteryTime:
                guard let power = snapshot.power else { continue }
                let pending = power.hasBattery && !power.externalConnected && !power.isCharging
                let time = power.timeRemainingSeconds.flatMap { BatteryTimeSupport.formatted(seconds: $0) }
                if let value = time ?? (pending ? "..." : nil) {
                    groups.append([.metricBlock(label: "BAT", value: value, minimumValue: "99h 59m",
                                                style: style, pressure: nil)])
                }
            default:
                if let block = singleBlock(metric, snapshot, bars: usesBars, style: style) {
                    groups.append([block])
                }
            }
        }
        return blockJoined(groups, style: style)
    }

    private static func processor(_ label: String, usage: Double?, heat: Double?,
                                  bars: Bool, style: MenuBarBlockStyle) -> MenuBarSegment? {
        // Bar mode disables pairing, so temperature remains a separate block.
        if bars, let usage {
            return .usageBarBlock(label: label, fraction: usage, style: style, pressure: nil)
        }
        let load = usage.map(percent)
        let temperature = heat.map(temperatureCompact)
        guard let value = combinedComponentValue(primary: load, temperature: temperature) else { return nil }
        let reserve = load == nil ? "999°" : (temperature == nil ? "100%" : "100% 999°")
        return .metricBlock(label: load == nil ? temperatureLabel(label) : label, value: value,
                            minimumValue: reserve, style: style, pressure: nil)
    }

    private static func singleBlock(_ metric: MenuBarMetric, _ snapshot: SystemSnapshot,
                                    bars: Bool, style: MenuBarBlockStyle) -> MenuBarSegment? {
        func number(_ label: String, _ value: String, _ reserve: String,
                    pressure: MemoryPressure? = nil) -> MenuBarSegment {
            .metricBlock(label: label, value: value, minimumValue: reserve, style: style, pressure: pressure)
        }
        switch metric {
        case .memory:
            let display = MemoryMenuBarStyle.current
            let pressure = display.showsDot ? snapshot.memoryPressure : nil
            let used = MonitorMemoryMetric.current.value(in: snapshot)
            if bars {
                let fraction = MenuBarUsageBarSupport.memoryFraction(used: used, total: snapshot.memoryTotal)
                return .usageBarBlock(label: "RAM", fraction: fraction, style: style, pressure: pressure)
            }
            guard display.showsPercent else { return number("RAM", "", "", pressure: pressure) }
            let text = MetricFormat.menuBarMemoryPercent(used: used, total: snapshot.memoryTotal)
            return number("RAM", text, "100%", pressure: pressure)
        case .network:
            guard let down = snapshot.netDownBytesPerSec, let up = snapshot.netUpBytesPerSec else { return nil }
            return .networkBlock(down: MetricFormat.networkRateCompact(down),
                                 up: MetricFormat.networkRateCompact(up), style: style)
        case .diskUsage:
            guard let disk = primaryDisk(from: snapshot.disk) else { return nil }
            let display = DiskMenuBarStyle.current
            if bars && display.showsPercentage {
                return .usageBarBlock(label: "DSK", fraction: disk.usedFraction, style: style, pressure: nil)
            }
            return number("DSK", display.value(for: disk), display.minimumValue)
        case .diskActivity:
            guard let rates = diskActivity(from: snapshot.disk) else { return nil }
            return .diskActivityBlock(read: MetricFormat.bytesPerSecCompact(rates.read),
                                      write: MetricFormat.bytesPerSecCompact(rates.write), style: style)
        case .peripheralBattery:
            guard let device = PeripheralBatterySupport.menuBarMetric(for: snapshot.peripheralBatteries) else { return nil }
            return number(device.label, device.value, "100%+9")
        case .connectedDevices:
            let label = FeatureStrings.connectedDevices(L10n.shared.language).menuBarLabel
            return number(label, String(snapshot.connectedDevices.count), "99")
        case .power:
            return snapshot.power?.systemWatts.map { number("PWR", MetricFormat.wattsCompact($0), "99W") }
        case .fanSpeed:
            guard let speed = FanControlPolicy.menuBarValue(for: snapshot.fanSpeeds) else { return nil }
            let reserve = snapshot.fanSpeeds.map { _ in "20000" }.joined(separator: "/")
            return number("RPM", speed, reserve)
        case .cpu, .cpuTemperature, .gpu, .gpuTemperature, .battery, .batteryTemperature, .batteryTime:
            return nil
        }
    }

    private static func reservedWidth(for metric: MenuBarMetric) -> Int {
        switch metric {
        case .connectedDevices: return 6
        case .batteryTime, .peripheralBattery: return 12
        case .network, .diskActivity: return 15
        case .memory: return MemoryMenuBarStyle.current.showsDot ? 13 : 11
        case .diskUsage: return DiskMenuBarStyle.current.showsPercentage ? 11 : 14
        case .fanSpeed: return FanControlPolicy.menuBarWidthUnits(fanCount: max(1, SystemMonitor.fanTelemetryCount))
        case .cpu, .gpu, .cpuTemperature, .gpuTemperature, .batteryTemperature, .battery, .power: return 11
        }
    }

    private static func blockJoined(_ groups: [[MenuBarSegment]], style: MenuBarBlockStyle) -> [MenuBarSegment] {
        let glue = MenuBarSpacingSupport.blockGlue(readableStyle: style == .readable,
                                                   spacing: MenuBarMetricSpacing.current)
        return Array(groups.joined(separator: [MenuBarSegment.text(glue)]))
    }

    /// The colored attributed string for the status item. Only alert/status dots
    /// get fixed colors; text and image-backed metric blocks use dynamic system
    /// colors so they follow the menu bar appearance over each wallpaper.
    static func attributed(for snapshot: SystemSnapshot,
                           metrics: [MenuBarMetric],
                           allowStacked: Bool = true,
                           linePrefix: String = "") -> NSAttributedString {
        let result = NSMutableAttributedString()
        let stacked = usesStackedLayout(for: snapshot, metrics: metrics, allowStacked: allowStacked)
        for segment in segments(for: snapshot, metrics: metrics, allowStacked: allowStacked) {
            switch segment {
            case let .text(string):
                let rendered = string == "\n" && !linePrefix.isEmpty ? "\n" + linePrefix : string
                result.append(NSAttributedString(string: rendered))
            case let .symbol(name):
                result.append(symbolAttachment(named: name, stacked: stacked))
            case let .largeSymbol(name):
                result.append(symbolAttachment(named: name, stacked: stacked, enlarged: true))
            case let .metricBlock(label, value, minimumValue, style, pressure, warning):
                result.append(metricBlockAttachment(label: label,
                                                    value: value,
                                                    minimumValue: minimumValue,
                                                    style: style,
                                                    pressure: pressure,
                                                    warning: warning))
            case let .usageBarBlock(label, fraction, style, pressure):
                result.append(usageBarBlockAttachment(label: label,
                                                      fraction: fraction,
                                                      style: style,
                                                      pressure: pressure))
            case let .networkBlock(down, up, style):
                result.append(networkBlockAttachment(down: down, up: up, style: style))
            case let .diskActivityBlock(read, write, style):
                result.append(diskActivityBlockAttachment(read: read, write: write, style: style))
            case let .batteryBlock(percent, isCharging, externalConnected, warning, style):
                result.append(batteryBlockAttachment(percent: percent,
                                                     isCharging: isCharging,
                                                     externalConnected: externalConnected,
                                                     warning: warning,
                                                     style: style))
            case let .dot(pressure):
                result.append(NSAttributedString(string: "●", attributes: [.foregroundColor: nsColor(for: pressure)]))
            case .separator:
                result.append(NSAttributedString(string: " │ ",
                                                 attributes: [.foregroundColor: NSColor.tertiaryLabelColor]))
            }
        }
        return result
    }

    /// macOS 26 lays out button titles dominated by tall attachments about
    /// 0.25pt higher than macOS 27, where every block offset below was
    /// calibrated; older systems get a downward nudge so the blocks center
    /// on the menu bar like the system's own icons.
    private static let legacyBlockAttachmentNudge: CGFloat = {
        if #unavailable(macOS 27) { return -0.25 }
        return 0
    }()

    private static func symbolAttachment(named name: String,
                                         stacked: Bool,
                                         enlarged: Bool = false) -> NSAttributedString {
        let configuration = NSImage.SymbolConfiguration(pointSize: enlarged ? 13.6 : (stacked ? 8.8 : 10.8),
                                                        weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.labelColor]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else {
            return NSAttributedString(string: "")
        }
        image.isTemplate = false
        let attachment = NSTextAttachment()
        attachment.image = image
        let side: CGFloat = enlarged ? 14.2 : (stacked ? 9.2 : 11.4)
        attachment.bounds = NSRect(x: 0, y: enlarged ? -3.0 : (stacked ? -1.0 : -1.8), width: side, height: side)
        return NSAttributedString(attachment: attachment)
    }

    private static func metricBlockAttachment(label: String,
                                              value: String,
                                              minimumValue: String,
                                              style: MenuBarBlockStyle,
                                              pressure: MemoryPressure?,
                                              warning: BatteryWarning) -> NSAttributedString {
        let image = metricBlockImage(label: label,
                                     value: value,
                                     minimumValue: minimumValue,
                                     style: style,
                                     pressure: pressure,
                                     warning: warning)
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0,
                                   y: (style == .readable ? -5.9 : -5.7) + legacyBlockAttachmentNudge,
                                   width: image.size.width,
                                   height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    private static func usageBarBlockAttachment(label: String,
                                                fraction: Double?,
                                                style: MenuBarBlockStyle,
                                                pressure: MemoryPressure?) -> NSAttributedString {
        let image = usageBarBlockImage(label: label, fraction: fraction, style: style, pressure: pressure)
        // The outline is symmetric about the status font's centre.
        return attachment(image, offset: style == .readable ? -6.6 : -5.6)
    }

    private static func attachment(_ image: NSImage, offset: CGFloat) -> NSAttributedString {
        let item = NSTextAttachment()
        item.image = image
        let origin = NSPoint(x: 0, y: offset + legacyBlockAttachmentNudge)
        item.bounds = NSRect(origin: origin, size: image.size)
        return NSAttributedString(attachment: item)
    }

    private static func networkBlockAttachment(down: String, up: String, style: MenuBarBlockStyle) -> NSAttributedString {
        let uploadFirst = UserDefaults.standard.bool(forKey: DefaultsKey.menuBarNetworkUploadFirst)
        let key = "network|\(down)|\(up)|\(style)|\(uploadFirst)"
        return rates(key: key, style: style, sample: "↓000B") {
            let download = "↓" + down
            let upload = "↑" + up
            return uploadFirst ? (upload, download) : (download, upload)
        }
    }

    private static func diskActivityBlockAttachment(read: String,
                                                    write: String,
                                                    style: MenuBarBlockStyle) -> NSAttributedString {
        rates(key: "diskActivity|\(read)|\(write)|\(style)", style: style, sample: "R000B") {
            ("R" + read, "W" + write)
        }
    }

    private static func batteryBlockAttachment(percent: Int,
                                               isCharging: Bool,
                                               externalConnected: Bool,
                                               warning: BatteryWarning,
                                               style: MenuBarBlockStyle) -> NSAttributedString {
        let image = batteryBlockImage(percent: percent,
                                      isCharging: isCharging,
                                      externalConnected: externalConnected,
                                      warning: warning,
                                      style: style)
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = NSRect(x: 0,
                                   y: (style == .readable ? -5.7 : -5.5) + legacyBlockAttachmentNudge,
                                   width: image.size.width,
                                   height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    private static func metricBlockImage(label: String,
                                         value: String,
                                         minimumValue reservedValue: String,
                                         style: MenuBarBlockStyle,
                                         pressure: MemoryPressure?,
                                         warning: BatteryWarning) -> NSImage {
        // Compact spacing hugs the value's digit count (with a stability
        // floor, see MenuBarSpacingSupport) instead of the metric's absolute
        // maximum; the reserve participates in the cache key, so both modes
        // cache correctly side by side.
        let minimumValue = MenuBarMetricSpacing.current == .compact
            ? MenuBarSpacingSupport.compactReserve(label: label, value: value)
            : reservedValue
        let pressureKey = pressure.map(String.init(describing:)) ?? "none"
        let cacheKey = "metric|\(label)|\(value)|\(minimumValue)|\(style)|\(pressureKey)|\(warning)" as NSString
        if let cached = blockImageCache.object(forKey: cacheKey) { return cached }

        let labelFont = NSFont.systemFont(ofSize: style == .readable ? 7.2 : 6.6, weight: .medium)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: style == .readable ? 13.0 : 12.0,
                                                         weight: .semibold)
        let sizingLabelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont]
        let sizingValueAttrs: [NSAttributedString.Key: Any] = [.font: valueFont]
        let labelSize = (label as NSString).size(withAttributes: sizingLabelAttrs)
        let valueSize = (value as NSString).size(withAttributes: sizingValueAttrs)
        let minimumValueSize = (minimumValue as NSString).size(withAttributes: sizingValueAttrs)
        let dotDiameter: CGFloat = pressure == nil ? 0 : (style == .readable ? 5.2 : 4.8)
        let dotGap: CGFloat = pressure == nil || value.isEmpty ? 0 : 4
        let reservedValueWidth = max(valueSize.width, minimumValueSize.width)
        let reservedGroupWidth = dotDiameter + dotGap + reservedValueWidth
        let drawnGroupWidth = dotDiameter + dotGap + valueSize.width
        let width = ceil(max(labelSize.width, reservedGroupWidth) + (style == .readable ? 2 : 0.5))
        let height: CGFloat = style == .readable ? 23 : 21
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill()
            let labelAttrs = dynamicTextAttributes(font: labelFont)
            var valueAttrs = dynamicTextAttributes(font: valueFont)
            if let warningColor = nsColor(for: warning) { valueAttrs[.foregroundColor] = warningColor }
            (label as NSString).draw(at: NSPoint(x: (width - labelSize.width) / 2,
                                     y: style == .readable ? 12.9 : 12.0),
                                     withAttributes: labelAttrs)
            var valueX = (width - drawnGroupWidth) / 2
            if let pressure {
                let dotRect = NSRect(x: valueX,
                                     y: style == .readable ? 4.1 : 3.5,
                                     width: dotDiameter,
                                     height: dotDiameter)
                nsColor(for: pressure).setFill()
                NSBezierPath(ovalIn: dotRect).fill()
                valueX += dotDiameter + dotGap
            }
            (value as NSString).draw(at: NSPoint(x: valueX, y: style == .readable ? -0.4 : -0.8),
                                     withAttributes: valueAttrs)
            return true
        }
        image.isTemplate = false
        blockImageCache.setObject(image, forKey: cacheKey, cost: blockImageCost(image))
        return image
    }

    private static func usageBarBlockImage(label: String,
                                           fraction: Double?,
                                           style: MenuBarBlockStyle,
                                           pressure: MemoryPressure?) -> NSImage {
        let innerSteps = style == .readable ? 17 : 15
        let fillLevel = fraction.map { MenuBarUsageBarSupport.fillLevel(for: $0, steps: innerSteps) }
        let fillColorHex = fraction.map {
            MenuBarUsageBarSupport.currentColorHex(for: MenuBarUsageBarSupport.currentLevel(for: $0))
        } ?? "missing"
        let pressureKey = pressure.map(String.init(describing:)) ?? "none"
        let levelKey = fillLevel.map(String.init) ?? "missing"
        let cacheKey = "usageBar|\(label)|\(levelKey)|\(fillColorHex)|\(style)|\(pressureKey)" as NSString
        if let cached = blockImageCache.object(forKey: cacheKey) { return cached }

        let size = usageBarSize(style: style, showsPressure: pressure != nil)
        let labelFont = NSFont.systemFont(ofSize: style == .readable ? 6.5 : 6.1, weight: .semibold)
        let labelAttributes = dynamicTextAttributes(font: labelFont)
        let labelWidth: CGFloat = style == .readable ? 6.5 : 6
        let labelGap: CGFloat = 2
        let dotDiameter: CGFloat = pressure == nil ? 0 : (style == .readable ? 4.8 : 4.4)
        let dotGap: CGFloat = pressure == nil ? 0 : 2.2
        let barWidth: CGFloat = style == .readable ? 10 : 9
        let barHeight: CGFloat = style == .readable ? 20 : 18
        let barX = labelWidth + labelGap + dotDiameter + dotGap
        let barY = (size.height - barHeight) / 2

        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill()

            let characters = Array(label.prefix(3)).map(String.init)
            let rowHeight = (size.height - 2) / 3
            for (index, character) in characters.enumerated() {
                let characterSize = (character as NSString).size(withAttributes: labelAttributes)
                let x = (labelWidth - characterSize.width) / 2
                let y = size.height - 1 - rowHeight * CGFloat(index + 1)
                    + (rowHeight - characterSize.height) / 2
                (character as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: labelAttributes)
            }

            if let pressure {
                let dotRect = NSRect(x: labelWidth + labelGap,
                                     y: (size.height - dotDiameter) / 2,
                                     width: dotDiameter,
                                     height: dotDiameter)
                nsColor(for: pressure).setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }

            let outlineRect = NSRect(x: barX + 0.5,
                                     y: barY + 0.5,
                                     width: barWidth - 1,
                                     height: barHeight - 1)
            let outline = NSBezierPath(roundedRect: outlineRect, xRadius: 2.2, yRadius: 2.2)
            NSColor.labelColor.setStroke()
            outline.lineWidth = 1.15
            outline.stroke()

            let innerRect = outlineRect.insetBy(dx: 1.6, dy: 1.6)
            if let fillLevel, fillLevel > 0 {
                let fillHeight = max(1, min(innerRect.height,
                                            innerRect.height * CGFloat(fillLevel) / CGFloat(innerSteps)))
                let fillRect = NSRect(x: innerRect.minX,
                                      y: innerRect.minY,
                                      width: innerRect.width,
                                      height: fillHeight)
                usageBarColor(hex: fillColorHex).setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 1.2, yRadius: 1.2).fill()
            } else if fillLevel == nil {
                NSColor.secondaryLabelColor.setStroke()
                let dash = NSBezierPath()
                dash.move(to: NSPoint(x: innerRect.minX + 0.3, y: innerRect.midY))
                dash.line(to: NSPoint(x: innerRect.maxX - 0.3, y: innerRect.midY))
                dash.lineWidth = 1
                dash.stroke()
            }
            return true
        }
        image.isTemplate = false
        blockImageCache.setObject(image, forKey: cacheKey, cost: blockImageCost(image))
        return image
    }

    private static func usageBarColor(hex: String) -> NSColor {
        let rgb = MenuBarUsageBarSupport.rgb(for: hex,
                                             fallback: MenuBarUsageBarSupport.defaultNormalColor)
        return NSColor(srgbRed: CGFloat(rgb.red),
                       green: CGFloat(rgb.green),
                       blue: CGFloat(rgb.blue),
                       alpha: 1)
    }

    // Network and disk share a right-aligned pair of rates. Cache the
    // drawing, while each title gets a fresh text attachment.
    private static func rates(key: String, style: MenuBarBlockStyle, sample: String,
                              rows: () -> (String, String)) -> NSAttributedString {
        let offset: CGFloat = style == .readable ? -6.1 : -5.5
        let identifier = key as NSString
        if let existing = blockImageCache.object(forKey: identifier) {
            return attachment(existing, offset: offset)
        }
        let (top, bottom) = rows()
        let font = NSFont.monospacedSystemFont(ofSize: networkBlockFontSize(style: style), weight: .semibold)
        let step = networkBlockLineHeight(style: style)
        let size = NSSize(width: rateBlockWidth(style: style), height: style == .readable ? 22 : 20)
        let drawing = NSImage(size: size, flipped: false) { bounds in
            NSColor.clear.setFill()
            bounds.fill()
            let attributes = dynamicTextAttributes(font: font)
            let lineHeight = (sample as NSString).size(withAttributes: attributes).height
            let baseline = (size.height - (step + lineHeight)) / 2
            func draw(_ text: String, y: CGFloat) {
                let row = text as NSString
                let right = size.width - row.size(withAttributes: attributes).width
                row.draw(at: NSPoint(x: max(0.5, right - 0.5), y: y), withAttributes: attributes)
            }
            draw(top, y: baseline + step)
            draw(bottom, y: baseline)
            return true
        }
        drawing.isTemplate = false
        blockImageCache.setObject(drawing, forKey: identifier, cost: blockImageCost(drawing))
        return attachment(drawing, offset: offset)
    }

    private static func rateBlockWidth(candidates: [String], style: MenuBarBlockStyle) -> CGFloat {
        let font = NSFont.monospacedSystemFont(ofSize: networkBlockFontSize(style: style),
                                               weight: .semibold)
        let sizingAttrs: [NSAttributedString.Key: Any] = [.font: font]
        let contentWidth = candidates.map { ($0 as NSString).size(withAttributes: sizingAttrs).width }.max() ?? 22
        return ceil(contentWidth + (style == .readable ? 1.5 : 1.0))
    }

    private static func batteryBlockImage(percent: Int,
                                          isCharging: Bool,
                                          externalConnected: Bool,
                                          warning: BatteryWarning,
                                          style: MenuBarBlockStyle) -> NSImage {
        let clampedPercent = max(0, min(100, percent))
        let cacheKey = "battery|\(clampedPercent)|\(isCharging)|\(externalConnected)|\(warning)|\(style)" as NSString
        if let cached = blockImageCache.object(forKey: cacheKey) { return cached }

        let symbolName = BatteryPowerSupport.menuBarSymbol(percent: percent,
                                                           isCharging: isCharging,
                                                           externalConnected: externalConnected)
        let warningColor = nsColor(for: warning)
        let symbolPointSize: CGFloat = style == .readable ? 17.0 : 15.5
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: style == .readable ? 13.0 : 12.0,
                                                         weight: .semibold)
        let value = "\(clampedPercent)%"
        let sizingValueAttrs: [NSAttributedString.Key: Any] = [.font: valueFont]
        let valueSize = (value as NSString).size(withAttributes: sizingValueAttrs)
        let reservedValueSize = max(valueSize.width, ("100%" as NSString).size(withAttributes: sizingValueAttrs).width)
        let symbolWidth: CGFloat = style == .readable ? 20 : 18
        let gap: CGFloat = style == .readable ? 5 : 4
        let height: CGFloat = style == .readable ? 22 : 20
        let imageSize = NSSize(width: ceil(symbolWidth + gap + reservedValueSize), height: height)
        let image = NSImage(size: imageSize, flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill()
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: symbolPointSize, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [warningColor ?? .labelColor]))
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(symbolConfig) {
                let symbolSize = symbol.size
                // draw(in:) stretches the image to exactly fill the rect, so
                // clamping only the width while leaving height at
                // the symbol's full natural size squished wide glyphs like
                // the battery icon. Scale both dimensions together to keep
                // the glyph's own proportions.
                let scale = min(symbolWidth / symbolSize.width, 1)
                let drawSize = NSSize(width: symbolSize.width * scale, height: symbolSize.height * scale)
                let symbolRect = NSRect(x: 0,
                                        y: (height - drawSize.height) / 2,
                                        width: drawSize.width,
                                        height: drawSize.height)
                symbol.draw(in: symbolRect)
            }
            var valueAttrs = dynamicTextAttributes(font: valueFont)
            if let warningColor { valueAttrs[.foregroundColor] = warningColor }
            let valueY = (height - valueSize.height) / 2
            (value as NSString).draw(at: NSPoint(x: symbolWidth + gap, y: valueY),
                                     withAttributes: valueAttrs)
            return true
        }
        image.isTemplate = false
        blockImageCache.setObject(image, forKey: cacheKey, cost: blockImageCost(image))
        return image
    }

    private static func dynamicTextAttributes(font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.labelColor]
    }

    /// The island's low battery warning, which the menu bar reading shares.
    private static func batteryWarning(for power: PowerReading?) -> BatteryWarning {
        NotchSupport.menuBarBatteryWarning(percent: power?.chargePercent,
                                           externalConnected: power?.externalConnected ?? false)
    }

    static func nsColor(for warning: BatteryWarning) -> NSColor? {
        switch warning {
        case .low: return .systemRed
        case .early: return .systemOrange
        case .none: return nil
        }
    }

    private static func estimatedSnapshot(fanCount: Int) -> SystemSnapshot {
        var snapshot = SystemSnapshot()
        snapshot.cpuUsage = 1
        snapshot.gpuUsage = 1
        snapshot.memoryUsed = 100
        snapshot.memoryAppUsed = 100
        snapshot.memoryTotal = 100
        snapshot.memoryPressure = .normal
        snapshot.cpuTemperature = 125
        snapshot.gpuTemperature = 125
        snapshot.batteryTemperature = 125
        snapshot.fanSpeeds = Array(repeating: 20_000, count: fanCount)
        snapshot.netDownBytesPerSec = 1_000_000_000
        snapshot.netUpBytesPerSec = 1_000_000_000
        snapshot.disk = DiskReading(devices: [
            DiskDeviceReading(id: "main",
                              name: "Macintosh HD",
                              mountPath: "/",
                              bsdName: "disk3s1",
                              wholeDisk: "disk3",
                              ioCounterID: "disk3",
                              fileSystem: "APFS",
                              totalBytes: 1_000_000_000_000,
                              freeBytes: 0,
                              purgeableBytes: nil,
                              usedBytes: 1_000_000_000_000,
                              isInternal: true,
                              isRemovable: false,
                              isEjectable: false,
                              smart: nil,
                              readBytesPerSec: 1_000_000_000,
                              writeBytesPerSec: 1_000_000_000,
                              totalReadBytes: nil,
                              totalWrittenBytes: nil),
        ])
        var power = PowerReading()
        power.systemWatts = 99
        power.chargePercent = 100
        power.timeRemainingSeconds = 359_940
        power.isCharging = true
        snapshot.power = power
        snapshot.peripheralBatteries = [
            PeripheralBatteryDevice(id: "mouse", name: "Magic Mouse", percent: 100, kind: .mouse),
        ]
        return snapshot
    }

    private static func primaryDisk(from reading: DiskReading?) -> DiskDeviceReading? {
        guard let devices = reading?.devices, !devices.isEmpty else { return nil }
        return devices.first(where: { $0.isInternal }) ?? devices.first
    }

    private static func diskActivity(from reading: DiskReading?) -> (read: Double, write: Double)? {
        guard let reading else { return nil }
        var total: (read: Double, write: Double)?
        for disk in reading.uniqueIODevices {
            guard disk.readBytesPerSec != nil || disk.writeBytesPerSec != nil else { continue }
            let read = (total?.read ?? 0) + (disk.readBytesPerSec ?? 0)
            let write = (total?.write ?? 0) + (disk.writeBytesPerSec ?? 0)
            total = (read, write)
        }
        return total
    }

    static func nsColor(for pressure: MemoryPressure) -> NSColor {
        switch pressure {
        case .normal: return .systemGreen
        case .warning: return .systemYellow
        case .critical: return .systemRed
        case .unknown: return .secondaryLabelColor
        }
    }

    /// A compact 0...1 fraction: "5%", "47%", "100%".
    private static func percent(_ fraction: Double) -> String {
        let value = Int((max(0, min(1, fraction)) * 100).rounded())
        return "\(value)%"
    }

    private static func temperatureCompact(_ celsius: Double) -> String {
        let unit = TemperatureUnit(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.temperatureUnit) ?? "")
            ?? .celsius
        return MetricFormat.temperatureCompact(celsius, unit: unit)
    }

    private static func temperatureLabel(_ component: String) -> String {
        let unit = TemperatureUnit(rawValue: UserDefaults.standard.string(forKey: DefaultsKey.temperatureUnit) ?? "")
            ?? .celsius
        return component + MetricFormat.temperatureUnitSuffix(unit)
    }

    private static func combinedComponentValue(primary: String?, temperature: String?) -> String? {
        guard let primary else { return temperature }
        guard let temperature else { return primary }
        return primary + " " + temperature
    }
}
