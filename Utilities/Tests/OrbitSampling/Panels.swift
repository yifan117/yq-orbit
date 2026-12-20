// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

enum MenuBarRenderer {}
enum MenuBarUsageBarSupport {}
enum PanelMetricColor { static func green(for scheme: ColorScheme) -> Color { .green } }
struct SystemSnapshot {
    var netDownBytesPerSec: Double? = 42
    var netUpBytesPerSec: Double?
    var netDownHistory = [1.0]
    var memoryPressure = MemoryPressure.warning
}
struct DiskDeviceReading: Equatable { let canEject: Bool }

@MainActor final class Panels {
    @dynamicMemberLookup struct Strings {
        subscript(dynamicMember key: String) -> String { key }
    }
    let l10n = (s: Strings(), language: "fixture")
    let colorScheme = ColorScheme.dark
    var monitor: Panels { self }
    var snapshot = SystemSnapshot()
    enum Kind { case memory, cpu }
    var kind = Kind.memory
    var showGraph = true
    @Binding var netSpeed: Bool
    @Binding var diskProtection: Bool
    init() {
        var speed = true, protection = true
        _netSpeed = Binding(get: { speed }, set: { speed = $0 })
        _diskProtection = Binding(get: { protection }, set: { protection = $0 })
    }
    var events: [String] = []
    var actions: [() -> Void] = []

    func mark(_ name: String) -> EmptyView { events.append(name); return EmptyView() }
    func PanelHiddenItemRow(title: String, systemImage: String, isVisible: Binding<Bool>) -> EmptyView { mark(title) }
    func PanelInlineHideButton(isVisible: Binding<Bool>) -> EmptyView { mark("edit") }
    func rateColumn(icon: String, label: String, value: Double?, color: Color) -> EmptyView {
        mark(label + (value.map { String($0) } ?? "-"))
    }
    var speedUnitToggle: EmptyView { mark("unit") }
    var graph: EmptyView { mark("graph") }
    func PressureIndicator(pressure: MemoryPressure) -> EmptyView { mark("pressure") }
    func dotColor(_ pressure: MemoryPressure) -> Color { events.append("dot"); return .yellow }
    func usageBarColor(for level: Double) -> Color { events.append(String(level)); return .green }

    var protection: Panels { self }
    enum State { case idle, ejecting }
    let disks = [DiskDeviceReading(canEject: false), DiskDeviceReading(canEject: true)]
    var ejectableDisks: [DiskDeviceReading] { disks.filter(\.canEject) }
    func state(for disk: DiskDeviceReading) -> State { precondition(disk.canEject); return .idle }
    func eject(_ disk: DiskDeviceReading) { precondition(disk == disks[1]); events.append("single") }
    func ejectAll(_ group: [DiskDeviceReading]) { precondition(group == disks); events.append("all") }
    func ejectCaption(for disk: DiskDeviceReading) -> String { events.append("caption"); return "" }
    func ejectCaptionColor(for disk: DiskDeviceReading) -> Color { .primary }
    func blockHeader(_ text: String, editing: Bool, visible: Binding<Bool>) -> EmptyView { mark("header") }
    func Button<V: View>(action: @escaping () -> Void, @ViewBuilder label: () -> V) -> SwiftUI.Button<V> {
        actions.append(action)
        return SwiftUI.Button(action: action, label: label)
    }

    func check(_ suite: TestSuite) {
        _ = speedBlock(editing: true)
        suite.expect(events == ["edit", "networkDownload42.0", "networkUpload-", "unit"],
                     "a single history point has no graph and preserves a missing upload")
        events = []
        snapshot.netDownHistory.append(2)
        _ = speedBlock(editing: false)
        suite.expect(events == ["networkDownload42.0", "networkUpload-", "unit", "graph"],
                     "a second history point reveals the graph outside editing")
        netSpeed = false
        diskProtection = false
        events = []
        _ = speedBlock(editing: true)
        _ = protectionBlock(disk: disks[1], editing: true)
        suite.expect(events == ["monitorItemNetSpeed", "monitorItemDiskProtection"] && actions.isEmpty,
                     "hidden sections offer only restore controls")

        events = []
        diskProtection = true
        _ = protectionBlock(disk: disks[0], editing: false)
        suite.expect(events == ["header"], "non-removable selection skips ejection state and caption")
        actions = []
        events = []
        _ = protectionBlock(disk: disks[1], editing: true)
        actions.forEach { $0() }
        suite.expect(events == ["header", "caption", "single", "all"], "buttons retain separate ejection targets")
        actions = []

        var row = MetricDetailRow(id: "r", title: "T", value: "V", showsPressure: true, wrapsValue: true)
        events = []
        _ = detailRow(row)
        row.wrapsValue = false
        kind = .cpu
        _ = detailRow(row)
        suite.expect(events.isEmpty, "wrapped and non-memory values use text")
        kind = .memory
        _ = detailRow(row)
        suite.expect(events == ["pressure"], "inline memory pressure uses the indicator")

        events = []
        for value in [nil, 0, -1, Double.infinity, 0.01, 2] {
            _ = usageBarBlock(label: "CPU", fraction: value, style: .dense, pressure: nil)
        }
        _ = usageBarBlock(label: "RAM", fraction: nil, style: .readable, pressure: .warning)
        suite.expect(events == ["0.01", "1.0", "dot"], "only positive clamped fills request a color")
    }
}
