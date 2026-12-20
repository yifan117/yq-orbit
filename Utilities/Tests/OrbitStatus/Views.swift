// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20 for isolated SwiftUI checks.

enum AppFeature { case mixer, audioPriority, soundOutputSwitcher }
enum AirPlayRouteManager { static let airPlaySentinelUID = "fixture" }

@MainActor
struct Panel {
    enum Metric { case cpu, gpu, memory, network, disk, battery, power, fan, connectedDevices }
    var kind = Metric.cpu, colorScheme = ColorScheme.light
    struct Copy {
        var s: Self { self }
        let language = "en", automationOff = "off", keepAwakeNormalRules = "normal"
        let keepAwakeUntilDisabled = "indefinite", keepAwakeEndsIn = "ends"
        let temperatures = "temps", cpuLabel = "CPU", gpuLabel = "GPU", monitorUnavailable = "none"
        let breakdownMeasuring = "sample"
        func activeStatus(for conditions: Int, waitingForPower: Bool) -> String { waitingForPower ? "wait" : "auto" }
    }
    let l10n = Copy(), automationStrings = Copy()
    final class Session {
        enum Trigger { case automation }
        var isActive = false, waitingForPower = false, activeAutomationConditions = 0
        var sessionTrigger: Trigger?, sessionMinutes: Int?, endDate: Date?
        var changes: [Int] = []
        func toggle() { changes.append(-1) }
        func activate(minutes: Int) { changes.append(minutes) }
    }
    let awake = Session()
    var keepAwakeExternalDisplay = false, keepAwakeConnectedToPower = false
    var keepAwakeRunningApps = false, keepAwakePauseWhenLocked = false
    func automationSystemBadge(_ icon: String) -> EmptyView { EmptyView() }
    static func remainingText(until end: Date) -> String { "remaining" }
    static func countdownText(until end: Date) -> String { "time" }
    enum DurationPicker {
        static func title(for minutes: Int, _ s: Copy) -> String { "title" }
        static func shortTitle(for minutes: Int, _ s: Copy, _ lang: String) -> String { "short" }
    }
    let title = "row", caption = "note", systemImage = "gear", iconColor = Color.blue, captionColor = Color.gray
    var isEditing = false, showsDragHandle = true, isHiddenInEditor = false, showsCaption = true
    var isActive = true, needsAttention = true, badge: String? = "new", activeText: String? = "on"
    var permissionButtonTitle: String?, accessoryTitle: String? = "open"
    var permissionAction: (() -> Void)?, accessoryAction: (() -> Void)?
    var trailingControl: EmptyView { EmptyView() }
    func PanelDragHandle() -> EmptyView { EmptyView() }
    func PanelBetaBadge(text: String) -> EmptyView { EmptyView() }
    func Button<V: View>(action: @escaping () -> Void, @ViewBuilder label: () -> V) -> SwiftUI.Button<V> {
        action()
        return SwiftUI.Button(action: {}, label: label)
    }

    enum BreakdownKind { case cpu, gpu }
    struct Row: Identifiable { let id: Int }
    var expanded: BreakdownKind?, breakdownRows: [Row] = [], breakdownIsLoading = false
    final class Monitor {
        var reads = 0, empties = 0, cells: [String] = []
        var snapshot: (cpuTemperature: Double?, gpuTemperature: Double?) { reads += 1; return (nil, 37) }
    }
    let monitor = Monitor()
    func emptyBreakdownText(for kind: BreakdownKind) -> String { monitor.empties += 1; return "empty" }
    func breakdownValue(_ row: Row, for kind: BreakdownKind) -> String { "value" }
    func ProcessUsageRow(row: Row, value: String, iconSize: CGFloat, leadingPadding: CGFloat) -> EmptyView { EmptyView() }
    @Binding var sysTemps: Bool
    var cpuAvailable = false, gpuAvailable = true
    func PanelHiddenItemRow(title: String, systemImage: String, isVisible: Binding<Bool>) -> EmptyView { EmptyView() }
    func PanelInlineHideButton(isVisible: Binding<Bool>) -> EmptyView { EmptyView() }
    func subsectionLabel(_ title: String) -> Text { Text(title) }
    func temperatureCell(icon: String, label: String, value: Double?) -> EmptyView {
        monitor.cells.append(label)
        return EmptyView()
    }

    mutating func check(_ t: TestSuite) {
        for scheme: ColorScheme in [.light, .dark] {
            colorScheme = scheme
            let cyan = PanelMetricColor.cyan(for: scheme)
            for (metric, tint): (Metric, Color) in [
                (.cpu, .accentColor), (.network, .accentColor), (.gpu, cyan), (.fan, cyan), (.connectedDevices, cyan),
                (.memory, PanelMetricColor.mint(for: scheme)), (.disk, PanelMetricColor.yellow(for: scheme)),
                (.battery, PanelMetricColor.green(for: scheme)), (.power, PanelMetricColor.orange(for: scheme))
            ] {
                kind = metric
                t.expect(summaryColor == tint, "summary tint for \(metric) in \(scheme)")
            }
        }
        _ = automationSummaryBadges
        t.expect(automationIcons.isEmpty, "disabled automation has no badges")
        keepAwakeExternalDisplay = true
        keepAwakeRunningApps = true
        keepAwakePauseWhenLocked = true
        _ = automationSummaryBadges
        t.expect(automationIcons == ["display", "app.fill", "lock.fill"], "badge order skips disabled controls")
        let end = Date(timeIntervalSince1970: 15)
        awake.endDate = end
        awake.sessionMinutes = 15
        awake.waitingForPower = true
        func status(_ current: SessionStatus) -> String {
            switch current {
            case .message(let value): return value
            case .countdown(let date): return date == end ? "timer" : "unexpected"
            }
        }
        t.expect(status(sessionStatus) == "normal", "inactive takes precedence over stale flags")
        awake.isActive = true
        t.expect(status(sessionStatus) == "wait", "waiting overrides the timer")
        awake.waitingForPower = false
        awake.sessionTrigger = .automation
        _ = durationChip(15)
        t.expect(status(sessionStatus) == "auto", "automation overrides the timer")
        awake.sessionTrigger = nil
        t.expect(status(sessionStatus) == "timer", "manual countdown carries its deadline")
        _ = durationChip(15)
        _ = durationChip(30)
        awake.endDate = nil
        _ = statusLine
        t.expect(status(sessionStatus) == "indefinite" && awake.changes == [15, -1, 30],
                 "only the selected manual chip stops the session")
        var taps: [String] = []
        permissionAction = { taps.append("permission") }
        accessoryAction = { taps.append("extra") }
        _ = rowContent
        isEditing = true
        _ = rowContent
        needsAttention = false
        _ = rowContent
        t.expect(taps == ["permission", "extra", "permission"], "editing keeps permission but hides accessories")
        _ = temperatureGrid(editing: true)
        t.expect(monitor.reads == 0, "hidden grid skips the sample")
        _sysTemps = .constant(true)
        _ = temperatureGrid(editing: false)
        t.expect(monitor.reads == 1 && monitor.cells == ["GPU"], "visible grid shares one sample and filters cells")
        expanded = .cpu
        _ = breakdownList(for: .gpu)
        breakdownIsLoading = true
        _ = breakdownList(for: .cpu)
        breakdownIsLoading = false
        _ = breakdownList(for: .cpu)
        breakdownRows = [Row(id: 1)]
        _ = breakdownList(for: .cpu)
        t.expect(monitor.empties == 1, "empty hint requires an expanded, idle list without rows")
    }
}

@MainActor
struct Settings {
    enum FeatureGroup { case monitor, tools }
    struct AppFeature {
        let isAvailable: Bool
        static func features(in group: FeatureGroup) -> [Self] { [.init(isAvailable: false), .init(isAvailable: true)] }
    }
    enum FeatureVisibilitySupport { static let monitorFeatures: [AppFeature] = [] }
    struct Copy {
        var s: Self { self }
        let settingsSearchPlaceholder = "search", monitorAllOffNote = "off"
    }
    let l10n = Copy(), hub = Copy()
    @Binding var expandedGroups: Set<FeatureGroup>
    @Binding var searchQuery: String
    @Binding var sidebarSearchFocused: Bool
    typealias SearchResultsSnapshot = Int
    final class Records { var counts = [Int](), searches = [Int]() }
    let record = Records()
    func SettingsCard<V: View>(@ViewBuilder _ block: () -> V) -> V { block() }
    func featureRows(_ members: [AppFeature]) -> EmptyView { EmptyView() }
    func groupHeader(_ group: FeatureGroup, installed: Int, total: Int) -> EmptyView {
        record.counts = [installed, total]
        return EmptyView()
    }
    func SidebarSearchField(query: Binding<String>, isFocused: Binding<Bool>) -> EmptyView { EmptyView() }
    func sidebarList(searchResults: Int) -> EmptyView { record.searches.append(searchResults); return EmptyView() }
    static func check(_ t: TestSuite) {
        var groups: Set<FeatureGroup> = [.tools, .monitor]
        let settings = Settings(expandedGroups: Binding(get: { groups }, set: { groups = $0 }),
                                searchQuery: .constant("a"), sidebarSearchFocused: .constant(false))
        let disclosure = settings.groupExpansion(.monitor)
        disclosure.wrappedValue = false
        t.expect(!disclosure.wrappedValue && groups == [.tools], "collapsing one group leaves others open")
        disclosure.wrappedValue = true
        _ = settings.groupCard(.monitor)
        t.expect(groups == [.tools, .monitor] && settings.record.counts == [1, 2], "reopen reports installed and total")
        _ = settings.sidebar(searchResults: 42)
        t.expect(settings.record.searches == [42], "one results snapshot reaches the active sidebar")
    }
}

@MainActor
struct Mixer {
    struct MixerInputDevice: Identifiable {
        let uid: String
        var id: String { uid }
    }
    struct Copy {
        var s: Self { self }
        let mixerInputTitle = "mic", mixerInputTooltip = "pick", mixerOutputDefault = "default"
        let mixerInputUnavailable = "gone", mixerInputNoDevices = "empty", mixerInputFallback = "fallback"
        let mixerInputErrorFormat = "error %@"
    }
    final class Manager {
        var inputDevices: [MixerInputDevice] = [], inputVolume: Double? = 0.003
        var preferredUnavailable = true, inputPriorityEnabled = false, isMuted = false
        var preferredInputDeviceUID: String? = "offline", lastError: String? = "device"
        struct Warning { let message = "muted" }
        var warning: Warning? = Warning()
        func setInputVolume(_ value: Double) { inputVolume = value }
        var messages: [String] = [], editor: Double?, label: String?
        var allow: ((String, String) -> Bool)?, drop: ((String, String, Bool) -> Void)?
        var apps = ["a", "b", "c"]
        var layout = MixerAppArrangement()
    }
    let inputManager = Manager(), l10n = Copy(), normalSliderTint = Color.blue
    var micMute: Manager { inputManager }
    var audioPriority: Manager { inputManager }
    let inputSelectionBinding = Binding.constant("offline"), inputVolumeBinding = Binding.constant(0.003)
    let accentRevision = 0, glassEnabled = false, inNotch = true
    @Binding var editingVolumeID: String?
    @Binding var draggingAppID: String?
    @Binding var dropTarget: String?
    func inputDeviceTitle(_ device: MixerInputDevice) -> String { device.uid }
    func inputMessage(_ text: String, systemImage: String) -> EmptyView {
        inputManager.messages.append(text)
        return EmptyView()
    }
    func MixerVolumeSlider(value: Binding<Double>, normalTint: Color, boostTint: Color, isBoosting: Bool,
                           accentRevision: Int, glassEnabled: Bool, maximum: Double, accessibilityLabel: String,
                           valueLabel: String) -> EmptyView { inputManager.label = valueLabel; return EmptyView() }
    func EditableVolumePercent<V: View>(currentPercent: Int, maximumPercent: Int, width: CGFloat, editorID: String,
                                        editingID: Binding<String?>, accessibilityLabel: String, valueLabel: String,
                                        inputVolume: Double?, label: () -> V, onCommit: (Double) -> Void) -> V {
        inputManager.editor = inputVolume
        return label()
    }
    struct App { let persistenceID: String?, ownerPid = 1 }
    var arrangement: MixerAppArrangement { inputManager.layout }
    var visibleApps: [App] { inputManager.apps.map { App(persistenceID: $0) } }
    func updateArrangement(_ change: (inout MixerAppArrangement) -> Void) {
        var layout = arrangement
        change(&layout)
        inputManager.layout = layout
    }
    func moveAction(for app: App, offset: Int) -> (() -> Void)? { nil }
    enum ResponsibleProcess { static func icon(for pid: Int, pointSize: Int) -> Int { pid } }
    enum NotchService {
        static let shared = NotchService.self
        static var changes: [Bool] = []
        static func fileDragChanged(_ active: Bool, internalDrag: Bool) { if internalDrag { changes.append(active) } }
    }
    func ForEach<V: View>(_ apps: [App], @ViewBuilder content: (App) -> V) -> EmptyView {
        for app in apps { _ = content(app) }
        return EmptyView()
    }
    func ForEach<V: View>(_ devices: [MixerInputDevice], @ViewBuilder content: (MixerInputDevice) -> V) -> EmptyView {
        for device in devices { _ = content(device) }
        return EmptyView()
    }
    func MixerRow(app: App, normalTint: Color, accentRevision: Int, glassEnabled: Bool, editingVolumeID: Binding<String?>,
                  isPinned: Bool, togglePin: () -> Void, moveUp: (() -> Void)?, moveDown: (() -> Void)?) -> EmptyView {
        EmptyView()
    }
    func MixerAppReorderModifier(id: String?, icon: Int, draggingID: Binding<String?>, target: Binding<String?>,
                                 dragChanged: (Bool) -> Void, canMove: @escaping (String, String) -> Bool,
                                 move: @escaping (String, String, Bool) -> Void) -> EmptyModifier {
        inputManager.allow = canMove
        inputManager.drop = move
        if id == "a" { dragChanged(true); dragChanged(false) }
        return EmptyModifier()
    }
    func check(_ t: TestSuite) {
        _ = microphonePicker
        t.expect(inputManager.label == "<1%" && inputManager.editor == 0.003, "editor keeps exact sub-percent gain")
        inputManager.inputDevices = [MixerInputDevice(uid: "a")]
        _ = microphonePicker
        inputManager.inputPriorityEnabled = true
        inputManager.inputVolume = nil
        _ = microphonePicker
        t.expect(inputManager.messages == ["empty", "muted", "fallback", "muted", "error device", "muted"],
                 "input status priority is independent of mute warnings")
        _ = rowList
        defer { inputManager.allow = nil; inputManager.drop = nil }
        t.expect(NotchService.changes == [true, false] && inputManager.allow?("a", "b") == true, "start internal drag")
        inputManager.layout.togglePin("a")
        t.expect(inputManager.allow?("a", "b") == false, "re-check pins during drag")
        inputManager.apps = ["b", "c"]
        inputManager.layout.togglePin("a")
        t.expect(inputManager.allow?("a", "b") == false, "departed source no longer eligible")
        inputManager.drop?("b", "c", true)
        t.expect(arrangement.order == ["c", "b"], "drop uses current visible order")
    }
}

@main
enum Runner {
    @MainActor static func main() async throws {
        let t = TestSuite()
        OrbitStatusRegressionTests.run(t)
        var desktop = Desktop()
        desktop.check(t)
        try Backup.check(t)
        Gallery().check(t)
        await Notifications.check(t)
        await Feedback().check(t)
        var panel = Panel(sysTemps: .constant(false))
        panel.check(t)
        Settings.check(t)
        Mixer(editingVolumeID: .constant(nil), draggingAppID: .constant(nil), dropTarget: .constant(nil)).check(t)
        t.finish()
    }
}
