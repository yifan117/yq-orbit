// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions, 20 December 2026.

enum MenuPanelRecoveryTests {
    final class NSWorkspace { static var shared = NSWorkspace() }
    enum DispatchQueue { static var main = Queue() }
    final class NSStatusBarButton {}
    final class Popover {
        var animates = true, isShown = true
        var closedWithoutAnimation = false
        func close() { closedWithoutAnimation = !animates; isShown = false }
    }
    final class Controller {
        var held = false
        func setMicBadgeHeld(_ held: Bool) { self.held = held }
    }
    class Fixture {
        typealias MetricDetailKind = String
        let popover = Popover(), statusController = Controller()
        var popoverIsSwitchingAnchor = false, popoverCloseIsAppRequested = false, popoverIsClosing = false
        var monitors = true, activationTracking = false
        var presentation: (NSStatusBarButton, CGRect, String?)?
        func removePopoverDismissMonitor() { monitors = false }
        func beginPanelActivationTracking() { activationTracking = true }
        func endPanelActivationTracking() { activationTracking = false }
        func showPopover(anchor: NSStatusBarButton, anchorRect: CGRect, animate: Bool, activate: Bool) {
            if !animate && !activate { presentation = (anchor, anchorRect, MenuPanelFocus.shared.request) }
        }
    }

    static func checkPresentation(_ suite: TestSuite) {
        let host = Host(), button = NSStatusBarButton()
        let rect = CGRect(x: 40, y: 2, width: 32, height: 24)
        host.switchMetricPopover(to: "cpu", anchoredTo: button, anchorRect: rect)
        suite.expect(host.popover.closedWithoutAnimation && host.popover.animates && !host.monitors
                     && host.popoverCloseIsAppRequested && host.popoverIsClosing && host.presentation == nil,
                     "close synchronously with dismissal and animation suspended")
        DispatchQueue.main.drainDelayed()
        suite.expect(host.presentation?.0 === button && host.presentation?.1 == rect && host.presentation?.2 == "cpu"
                     && host.popoverIsSwitchingAnchor && MenuPanelFocus.shared.switching,
                     "focus the metric before showing at its button without activation or animation")
        DispatchQueue.main.drain()
        suite.expect(!host.popoverIsSwitchingAnchor && !MenuPanelFocus.shared.switching,
                     "only the following turn releases both switching flags")
    }
}

struct QuickLauncherItem: Identifiable { let id: Int }

@MainActor
struct Launcher {
    var launcher: Launcher { self }
    var notchSize: CGSize? = CGSize(width: 304, height: 72)
    var isEditing = false
    var keyboardIndex: Int?
    var visibleItems: [QuickLauncherItem] { record.reads += 1; return (1...4).map(QuickLauncherItem.init) }
    let columns = [GridItem(.flexible())]
    let itemOrderBinding = Binding<[QuickLauncherItem]>.constant([])
    @Binding var draggingItem: QuickLauncherItem?
    init() { _draggingItem = .constant(nil) }
    final class Record {
        var reads = 0
        var rail: (rows: Int, target: Int?)?
        var inset: CGFloat?
    }
    let record = Record()

    func cell(_ item: QuickLauncherItem, titleInset: CGFloat = 0) -> EmptyView {
        record.inset = titleInset
        return EmptyView()
    }
    func PanelReorderableItem<V: View>(item: QuickLauncherItem, isEnabled: Bool, order: Binding<[QuickLauncherItem]>,
                                       dragging: Binding<QuickLauncherItem?>, content: () -> V) -> V { content() }
    func NotchRail<V: View>(items: [QuickLauncherItem], rows: Int, itemWidth: CGFloat, width: CGFloat,
                            spacing: CGFloat, leastSpacing: CGFloat, rowSpacing: CGFloat, scrollTarget: Int?,
                            content: (QuickLauncherItem) -> V) -> EmptyView {
        record.rail = (rows, scrollTarget)
        items.forEach { _ = content($0) }
        return EmptyView()
    }

    mutating func check(_ suite: TestSuite) {
        keyboardIndex = 3
        _ = grid
        suite.expect(record.reads == 1 && record.rail?.rows == 1 && record.rail?.target == 4 && record.inset == 3,
                     "one snapshot drives a tightly packed row and its final keyboard target")
        notchSize?.height = 150
        for invalid in [-1, 4] {
            keyboardIndex = invalid
            record.rail = nil
            _ = grid
            suite.expect(record.rail?.rows == 2 && record.rail?.target == nil && record.inset == 0,
                         "two rows restore title room and ignore invalid focus")
        }
        record.rail = nil
        isEditing = true
        _ = grid
        suite.expect(record.rail == nil, "editing in the notch uses the reorderable grid")
        isEditing = false
        notchSize = nil
        _ = grid
        suite.expect(record.rail == nil, "the floating launcher always uses the grid")
    }
}

@main enum Checks {
    @MainActor static func main() {
        let suite = TestSuite()
        OrbitAnchorsRegressionTests.run(suite)
        MenuPanelRecoveryTests.checkPresentation(suite)
        var launcher = Launcher()
        launcher.check(suite)
        suite.finish()
    }
}
