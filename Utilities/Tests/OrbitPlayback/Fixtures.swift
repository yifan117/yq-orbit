// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import SwiftUI

@main
enum PlaybackChecks {
    @MainActor static func main() {
        let placement = Placement()
        placement.check()
        Pages().check()
        Shelf().check()
        print("Orbit playback placement, page and shelf checks passed")
    }
}

private final class Placement {
    final class DispatchQueue {
        static let main = DispatchQueue()
        var jobs = [() -> Void]()
        func async(_ job: @escaping () -> Void) { jobs.append(job) }
        func drain() { while !jobs.isEmpty { jobs.removeFirst()() } }
    }
    enum NotchNotificationSupport {
        static var enabled = true
        static func dismissesNative() -> Bool { enabled }
    }
    struct Item { let id = UUID() }
    struct Inbox { var pendingItems = [Item]() }
    final class Reader {
        var hidesWindows = true
        var prehideRetryDelay: TimeInterval? = 0.2
        var requests = [(Set<UUID>, Set<UUID>)]()
        func hideNative(_ shown: Set<UUID>, holding: Set<UUID>) -> Set<UUID> {
            requests.append((shown, holding))
            return shown
        }
    }
    let queue = DispatchQueue()
    var reader: Reader? = Reader()
    var monitoring = true, placing = false, hidesNative = false
    var generation = UUID(), inbox = Inbox()
    var shownIDs = Set<UUID>(), closingIDs = Set<UUID>()
    var closed = [UUID](), retries = [TimeInterval?]()
    func scheduleNativeRestore(after delay: TimeInterval?) { retries.append(delay) }
    func closeNative(_ id: UUID) { closed.append(id) }
    // Insert NotificationService

    func check() {
        let main = DispatchQueue.main
        let first = UUID(), second = UUID(), pending = Item()
        placeNative()
        precondition(main.jobs.isEmpty)
        shownIDs.insert(first)
        placeNative()
        shownIDs.insert(second)
        closingIDs.insert(second)
        inbox.pendingItems = [pending]
        placeNative()
        precondition(main.jobs.count == 1)
        main.drain()
        precondition(hidesNative && !placing && queue.jobs.count == 1)
        inbox.pendingItems = []
        queue.drain()
        precondition(reader!.requests[0] == ([first, second], [pending.id]) && closed.isEmpty)
        main.drain()
        precondition(closed == [first] && shownIDs.isEmpty && retries == [0.2])

        shownIDs.insert(first)
        placeNative()
        NotchNotificationSupport.enabled = false
        main.drain()
        reader!.hidesWindows = false
        queue.drain()
        precondition(reader!.requests[1] == ([], []))
        generation = UUID()
        main.drain()
        precondition(hidesNative && retries.count == 1 && shownIDs == [first])
    }
}

// SwiftUI builds the real branches. Each destination records construction
// instead of starting its app service.
@MainActor private struct Pages {
    enum Metric { case fan, cpu }
    enum Module: String, CaseIterable {
        case controls, mixer, music, clipboard, captures, files, system, tools, calendar
        case notifications, timer, camera, downloads, scratchpad, agents, watch
    }
    final class Service {
        var seen = [String]()
        var showingAppPanel = false, selectedMetric: Metric?
        var modules = Module.allCases, selected = Module.controls
        var captureContent: AnyView?, captureActions: AnyView?
        struct Geometry { let musicExtrasHeight: CGFloat = 40 }
        let geometry = Geometry()
        func showMetric(_ metric: Metric) { selectedMetric = metric }
        func updateFanDetailHeight(_ height: CGFloat) {}
        func openSettings() {}
    }
    struct Strings { let empty = "empty", menuSettings = "settings" }
    struct Localization { let s = Strings() }
    let service = Service(), l10n = Localization(), text = Strings()
    let pageSize = CGSize(width: 420, height: 320)
    func record(_ name: String) -> EmptyView { service.seen.append(name); return EmptyView() }
    func MenuPanelView(notchSize: CGSize) -> EmptyView { record("panel") }
    func MetricDetailView(kind: Metric) -> EmptyView { record("detail") }
    func NotchFanControlView() -> EmptyView { record("fan") }
    func NotchEmptyView(symbol: String, message: String, actions: () -> EmptyView) -> EmptyView { actions() }
    func NotchPillButton(title: String, prominent: Bool, action: () -> Void) -> EmptyView { record(title) }
    func NotchControlsView(service: Service, size: CGSize) -> EmptyView { record("controls") }
    func NotchMixerView(size: CGSize) -> EmptyView { record("mixer") }
    func NotchMusicView(size: CGSize, extrasHeight: CGFloat) -> EmptyView {
        precondition(size == pageSize && extrasHeight == 40)
        return record("music")
    }
    func NotchClipboardView(service: Service, size: CGSize) -> EmptyView { record("clipboard") }
    func RecentCapturesView(onClose: (() -> Void)?, notchSize: CGSize) -> EmptyView { record("captures") }
    func NotchClearCapturesButton() -> EmptyView { record("clear") }
    func NotchFilesView(service: Service) -> EmptyView { record("files") }
    func NotchSystemView(size: CGSize, action: (Metric) -> Void) -> EmptyView { record("system") }
    func QuickLauncherView(notchSize: CGSize) -> EmptyView { record("tools") }
    func NotchCalendarView(size: CGSize) -> EmptyView { record("calendar") }
    func NotchNotificationsView(size: CGSize) -> EmptyView { record("notifications") }
    func NotchClearNotificationsButton() -> EmptyView { record("clear") }
    func NotchTimerView(size: CGSize) -> EmptyView { record("timer") }
    func NotchCameraView(size: CGSize) -> EmptyView { record("camera") }
    func NotchCameraChooser() -> EmptyView { record("chooser") }
    func NotchCameraStopButton() -> EmptyView { record("stop") }
    func NotchDownloadsView(size: CGSize) -> EmptyView { record("downloads") }
    func NotchScratchpadView(service: Service) -> EmptyView { record("scratchpad") }
    func NotchAgentsView(size: CGSize) -> EmptyView { record("agents") }
    func NotchWatchView(size: CGSize) -> EmptyView { record("watch") }
    // Insert View

    func check() {
        func expect(_ names: [String]) {
            service.seen = []
            _ = content
            precondition(service.seen == names, "expected \(names), got \(service.seen)")
        }
        let actions: [Module: [String]] = [.camera: ["chooser", "stop"], .notifications: ["clear"], .captures: ["clear"]]
        for module in Module.allCases {
            service.selected = module
            expect([module.rawValue] + (actions[module] ?? []))
        }
        service.selected = .captures
        service.captureContent = AnyView(EmptyView())
        expect([]) // No history or clear-all during a preview.
        service.modules = []
        expect(["settings"])
        service.selectedMetric = .cpu
        expect(["detail"])
        service.selectedMetric = .fan
        expect(["fan"])
        service.showingAppPanel = true
        expect(["panel"])
    }
}

private extension View {
    func notchBand<T: View>(@ViewBuilder trailing: () -> T) -> some View {
        _ = trailing()
        return self
    }
    func notchBand<L: View, T: View>(@ViewBuilder leading: () -> L, @ViewBuilder trailing: () -> T) -> some View {
        _ = leading()
        _ = trailing()
        return self
    }
}

@MainActor private struct Shelf {
    enum ShelfActionPresentation { case mediaTools, shareSheet }
    enum AppFeature { case mediaTools; var isAvailable: Bool { true } }
    enum MediaTool: CaseIterable {
        case accepts, rejects
        func acceptsInputs(_ inputs: [URL]) -> Bool { self == .accepts && !inputs.isEmpty }
    }
    struct Strings { let mediaName = "media", shelfActionShare = "share", shelfRemoveSelected = "remove" }
    struct Localization { let s = Strings() }
    final class Model {
        var inputs = [URL](), tools = [MediaTool]()
        var buttons = [String: () -> Void]()
        var hasFilesForActions = true, canAcceptMediaDrop = true, isRunning = false
        var selection = Set<Int>(), removed = [Int]()
        var origin: Int?, shared = [[URL]]()
        var pending = [ShelfActionPresentation: ([URL]) -> Void]()
        func present(_ urls: [URL]) { shared.append(urls) }
        func resolveActionFiles(_ action: ShelfActionPresentation, from origin: Int, completion: @escaping ([URL]) -> Void) {
            precondition(origin == 17)
            pending[action] = completion
        }
        func removeItems(_ items: [Int]) { removed = items }
    }
    let l10n = Localization(), shelf = Model(), archives = Model(), shareAnchor = Model()
    var actionInputs: [URL] {
        get { shelf.inputs }
        nonmutating set { shelf.inputs = newValue }
    }
    var supportedTools: [MediaTool] {
        get { shelf.tools }
        nonmutating set { shelf.tools = newValue }
    }
    @Binding var showingActions: Bool
    init() {
        var showing = false
        _showingActions = Binding(get: { showing }, set: { showing = $0 })
    }
    var actions: [String: () -> Void] { shelf.buttons }
    var fileActions: some View { EmptyView() }
    var clearMenu: some View { NotchIconButton(symbol: "trash", title: "clear") {} }
    func ShelfSharePickerAnchor(anchor: Model) -> EmptyView { EmptyView() }
    func NotchIconButton(symbol: String, title: String, action: @escaping () -> Void) -> EmptyView {
        shelf.buttons[title] = action
        return EmptyView()
    }
    // Insert FilesView

    func check() {
        _ = shelfActions
        precondition(actions["clear"] != nil && actions["remove"] == nil)
        actions["share"]!()
        precondition(shelf.pending.isEmpty)
        shareAnchor.origin = 17
        actions["share"]!()
        actions["media"]!()
        let inputs = [URL(fileURLWithPath: "/synthetic/item")]
        shelf.pending[.shareSheet]!([])
        precondition(shareAnchor.shared.isEmpty)
        shelf.pending[.shareSheet]!(inputs)
        precondition(shareAnchor.shared == [inputs])
        archives.canAcceptMediaDrop = false
        shelf.pending[.mediaTools]!(inputs)
        precondition(actionInputs.isEmpty && !showingActions)
        archives.canAcceptMediaDrop = true
        actions["media"]!()
        shelf.pending[.mediaTools]!(inputs)
        precondition(actionInputs == inputs && showingActions && supportedTools == [.accepts])
        shelf.selection = [3]
        shelf.buttons = [:]
        _ = shelfActions
        precondition(actions["clear"] == nil)
        shelf.selection = [7]
        actions["remove"]!()
        precondition(shelf.removed == [7])
    }
}
