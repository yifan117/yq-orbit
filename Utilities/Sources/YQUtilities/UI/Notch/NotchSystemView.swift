// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: derive ordered metric cards from one snapshot and the available features.

import SwiftUI

struct NotchSystemView: View {
    let size: CGSize
    let select: (MetricDetailKind) -> Void
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.networkSpeedUnit) private var networkSpeedUnit = NetworkSpeedUnit.bytes
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Card: Identifiable {
        let kind: MetricDetailKind
        let title: String
        let symbol: String
        let value: String?
        var detail: String? = nil
        var level: Double? = nil
        /// Set when the reading itself is the news, so the meter says so
        /// without the person having to read the number.
        var wantsAttention = false
        var id: String { kind.rawValue }
    }

    private var cards: [Card] {
        let snapshot = monitor.snapshot
        let order: [(AppFeature, MetricDetailKind)] = [
            (.monitorCPU, .cpu), (.monitorGPU, .gpu), (.monitorMemory, .memory),
            (.monitorPower, .battery), (.monitorNetwork, .network), (.monitorDisk, .disk),
            (.monitorPower, .power), (.fanControl, .fan), (.connectedDevices, .connectedDevices)
        ]
        return order.compactMap { feature, kind in
            guard feature.isAvailable else { return nil }
            return card(kind, from: snapshot)
        }
    }

    private func card(_ kind: MetricDetailKind, from sample: SystemSnapshot) -> Card? {
        let labels = l10n.s
        func usage(_ title: String, _ level: Double?) -> Card {
            Card(kind: kind, title: title, symbol: kind.symbolName, value: percent(level),
                 level: level, wantsAttention: isBusy(level))
        }
        switch kind {
        case .cpu: return usage(labels.cpuLabel, sample.cpuUsage)
        case .gpu: return usage(labels.gpuLabel, sample.gpuUsage)
        case .memory:
            guard let used = sample.memoryUsed, let total = sample.memoryTotal, total > 0 else {
                return usage(labels.memorySection, nil)
            }
            return usage(labels.memorySection, Double(used) / Double(total))
        case .battery:
            guard let power = sample.power, power.hasBattery else { return nil }
            let charge = power.chargePercent
            let icon = power.externalConnected ? "battery.100percent.bolt" : "battery.100percent"
            return Card(kind: kind, title: labels.batteryLabel, symbol: icon, value: charge.map { "\($0)%" },
                        level: charge.map { Double($0) / 100 },
                        wantsAttention: !power.externalConnected && (charge ?? 100) <= 20)
        case .network:
            let bits = networkSpeedUnit == .bits
            let down = sample.netDownBytesPerSec.map { "↓ " + MetricFormat.networkRate($0, inBits: bits) }
            let up = sample.netUpBytesPerSec.map { "↑ " + MetricFormat.networkRate($0, inBits: bits) }
            return Card(kind: kind, title: labels.networkSection, symbol: kind.symbolName, value: down, detail: up)
        case .disk:
            let devices = sample.disk?.devices
            let disk = devices?.first { $0.mountPath == "/" } ?? devices?.first(where: \.isInternal)
            let free = disk.map { 1 - $0.usedFraction }
            return Card(kind: kind, title: labels.diskAvailable.localizedCapitalized, symbol: kind.symbolName,
                        value: disk.map { MetricFormat.diskBytes($0.freeBytes) }, level: free,
                        wantsAttention: free.map { $0 < 0.1 } ?? false)
        case .power:
            let power = sample.power
            let adapter = power?.externalConnected == true ? power?.adapterWatts : nil
            return Card(kind: kind, title: labels.powerSection, symbol: kind.symbolName,
                        value: power?.systemWatts.map(MetricFormat.wattsCompact), detail: adapter.map(MetricFormat.watts))
        case .fan:
            guard let rpm = sample.fanSpeeds.first else { return nil }
            let strings = FeatureStrings.fanControl(l10n.language)
            return Card(kind: kind, title: strings.title, symbol: kind.symbolName,
                        value: String(format: strings.rpmFormat, Int(rpm.rounded())))
        case .connectedDevices:
            let title = FeatureStrings.connectedDevices(l10n.language).title
            return Card(kind: kind, title: title, symbol: kind.symbolName, value: String(sample.connectedDevices.count))
        }
    }

    private func isBusy(_ level: Double?) -> Bool {
        guard let level, level.isFinite else { return false }
        return level >= 0.85
    }

    var body: some View {
        let cards = cards
        if cards.isEmpty {
            NotchEmptyView(symbol: "gauge.with.dots.needle.50percent", message: l10n.s.monitorUnavailable)
        } else {
            let inset = NotchLayout.systemHoverInset(width: size.width)
            let rows = NotchLayout.systemRowRanges(count: cards.count, width: size.width - inset * 2)
            let height = NotchLayout.railHeight(rows: rows.count, rowHeight: NotchLayout.systemCardHeight,
                                               spacing: NotchLayout.rowSpacing) + inset * 2
            Group {
                if height > size.height {
                    ScrollView {
                        grid(cards: cards, rows: rows).padding(inset)
                            .contentShape(Rectangle())
                    }
                } else {
                    grid(cards: cards, rows: rows).padding(inset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func grid(cards: [Card], rows: [Range<Int>]) -> some View {
        VStack(spacing: NotchLayout.rowSpacing) {
            ForEach(rows, id: \.lowerBound) { row in
                HStack(spacing: NotchLayout.rowSpacing) {
                    ForEach(Array(cards[row])) { card in
                        cardButton(card)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private func cardButton(_ card: Card) -> some View {
        Button { select(card.kind) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(card.title, systemImage: card.symbol)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary).lineLimit(1)
                Text(card.value ?? "…")
                    .font(.system(size: card.detail == nil ? 22 : 15, weight: .medium, design: .rounded))
                    .monospacedDigit().contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.75)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: card.value)
                if let detail = card.detail {
                    Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                } else if let level = card.level {
                    NotchMeter(value: level, tint: card.wantsAttention ? .orange : UtilityStyle.peach)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: NotchLayout.systemCardHeight)
            .modifier(NotchControlSurface(cornerRadius: 18))
        }
        .buttonStyle(NotchButtonStyle(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { select(card.kind) }
        .accessibilityLabel(card.title)
        .accessibilityValue([card.value, card.detail].compactMap { $0 }.joined(separator: ", "))
    }

    private func percent(_ value: Double?) -> String? {
        value.flatMap { $0.isFinite ? "\(Int((min(1, max(0, $0)) * 100).rounded()))%" : nil }
    }
}
