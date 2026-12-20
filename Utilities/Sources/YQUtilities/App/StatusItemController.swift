// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import Combine

/// Owns the menu bar presence: the black hole glyph, the optional countdown
/// title and the tooltip. Click handling is delegated back to the AppDelegate.
final class StatusItemController {
    var onLeftClick: (() -> Void)?
    /// Receives the button that was clicked, so a menu can open from it
    /// while the main item is out of the bar.
    var onRightClick: ((NSStatusBarButton?) -> Void)?
    /// The rect is the clicked reading's span in the button, or the whole
    /// button for a separate metric item, so the panel opens under it.
    var onMetricClick: ((MenuBarMetric, NSStatusBarButton, NSRect) -> Void)?
    var onClipboardPreviewClick: (() -> Void)?

    private(set) var statusItem: NSStatusItem!
    /// The optional "show latest copy" item: same shape as a metric item —
    /// independent, opt-in and separately clickable — but not itself a
    /// MenuBarMetric, since its content comes from ClipboardHistoryService
    /// rather than a SystemSnapshot reading.
    private var clipboardPreviewStatusItem: NSStatusItem?
    private var metricStatusItems: [String: NSStatusItem] = [:]
    private var metricStatusItemFocus: [String: MenuBarMetric] = [:]
    /// Ranges of the readings combined into the main item's title. Only
    /// populated while the separate-items option is off.
    private var combinedMetricHitRuns: [CombinedMetricHitRun] = []
    private var cancellables = Set<AnyCancellable>()
    private var titleTimer: Timer?
    private var defaultsObserver: NSObjectProtocol?
    /// Last combination applied by updateIconAppearance, so refresh ticks
    /// don't re-render an unchanged icon every 2 seconds.
    private struct IconState: Equatable {
        let hidesGlyph: Bool
        let hidesItem: Bool
        let update: Bool
        let awake: Bool
        let tint: KeepAwakeIconTint
        let style: KeepAwakeActiveIcon
        let symbol: String
        let muted: Bool
    }
    private var appliedIcon: IconState?
    /// Mirrors only the island's fullscreen presentation state. A notification
    /// avoids loading NotchService when its feature was never installed.
    private(set) var islandHiddenInFullscreen = false
    /// True while the app itself keeps the main item out of the bar, for
    /// Dynamic Island or for separate metrics, as opposed to macOS dropping
    /// it. Recovery leaves such an item alone.
    private(set) var mainItemHiddenByChoice = false
    private var heldSignals: (muted: Bool, awake: Bool)?
    /// A settings reply already waiting for the next turn of the run loop.
    private var settingsSyncScheduled = false
    /// How many readings in a row each metric has failed to render, so an
    /// item is kept through a hiccup but not forever.
    private var metricEmptyRenders: [String: Int] = [:]
    /// How many metric items are actually showing a reading. An item kept
    /// through a hiccup shows nothing, so it must not be what makes the main
    /// item step aside: that would leave the menu bar with nothing to click.
    private var renderedMetricItemCount = 0
    /// True while a refresh is running. Anything the menu bar announces back
    /// to us in the middle of one is a consequence of that same work, so it
    /// is answered once afterwards rather than on top of it.
    private enum RefreshState { case idle, drawing, invalidated }
    private var refreshState = RefreshState.idle
    /// True once the clipboard preview's own subscriptions are wired up.
    /// Merely referencing ClipboardHistoryService.shared brings the whole
    /// service to life — its saved history file and image folder included —
    /// so bind() only touches it once the feature is actually available,
    /// rather than for every launch regardless of whether anyone uses it.
    private var clipboardBindingsInstalled = false
    private static let mainAutosaveName = "YQUtilitiesMenuBarItem"
    private static let metricAutosavePrefix = "YQUtilitiesMetric"
    private static let clipboardPreviewAutosaveName = "YQUtilitiesClipboardPreview"
    private static let emptyStatusImage = NSImage()

    /// One separate menu bar item: a metric, or a metric with its temperature
    /// when the two are combined.
    struct MetricStatusGroup {
        let id: String
        let metrics: [MenuBarMetric]
        let focusMetric: MenuBarMetric
        let title: String
    }

    /// One reading drawn inside the combined menu bar item, as a character
    /// range in the main button's title. With reading clicks on, a click
    /// landing in the range opens that reading's detail instead of the panel.
    private struct CombinedMetricHitRun {
        let metric: MenuBarMetric
        var range: NSRange
    }

    /// Cached so the countdown tooltip doesn't allocate a DateFormatter (expensive)
    /// on every refresh while a keep-awake session is active.
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    var button: NSStatusBarButton? { statusItem.button }

    /// The glyph's span in the main item, so the normal panel opens under the
    /// icon instead of the middle of the combined readings. Falls back to the
    /// whole item while the glyph is hidden or not laid out yet.
    func mainItemAnchorRect() -> NSRect? {
        guard let button = statusItem?.button else { return nil }
        guard let image = button.image,
              image !== Self.emptyStatusImage,
              image.size.width > 0,
              let cell = button.cell as? NSButtonCell else { return button.bounds }
        let imageRect = cell.imageRect(forBounds: button.bounds)
        guard imageRect.minX.isFinite, imageRect.maxX.isFinite else { return button.bounds }
        return anchorSpan(imageRect.minX, imageRect.maxX, in: button.bounds) ?? button.bounds
    }

    private func anchorSpan(_ start: CGFloat, _ end: CGFloat, in bounds: NSRect) -> NSRect? {
        let left = max(bounds.minX, start)
        let right = min(bounds.maxX, end)
        guard left < right else { return nil }
        return NSRect(x: left, y: bounds.minY, width: right - left, height: bounds.height)
    }

    func containsStatusItem(at screenPoint: NSPoint) -> Bool {
        let items = [statusItem, clipboardPreviewStatusItem].compactMap { $0 } + Array(metricStatusItems.values)
        // A hidden item keeps its last frame, which another app's item may
        // occupy by now.
        let buttons = items.filter(\.isVisible).compactMap(\.button)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) else { return false }
        return buttons.contains { localPoint(screenPoint, on: screen, in: $0) != nil }
    }

    func localPoint(_ point: NSPoint, on screen: NSScreen, in button: NSStatusBarButton) -> NSPoint? {
        let reported = button.window?.convertToScreen(button.convert(button.bounds, to: nil))
        return StatusItemAnchorSupport.statusItemPoint(point, on: screen.frame,
                                                      accessibilityFrame: button.accessibilityFrame(),
                                                      reportedFrame: reported, bounds: button.bounds,
                                                      flipped: button.isFlipped)
    }

    private func configure(_ button: NSStatusBarButton, action: Selector, singleLine: Bool) {
        button.font = MenuBarRenderer.statusFont(stacked: false)
        button.alignment = .left
        button.cell?.lineBreakMode = .byClipping
        button.cell?.usesSingleLineMode = singleLine
        button.target = self
        button.action = action
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    init() {
        installStatusItem()
        bind()
    }

    /// Creates the status item and configures its button. The menu bar item is the
    /// app's entry point unless the person lets Dynamic Island stand in for it, so
    /// an empty behavior set keeps it from being dragged off the bar (reordering
    /// still works), and forcing isVisible undoes any hidden state macOS may have
    /// persisted. If it ever goes missing, re-opening the app recovers access (see
    /// applicationShouldHandleReopen) and the "Show menu bar icon" button in
    /// Settings rebuilds it.
    private func installStatusItem() {
        // Nothing here may touch the saved placement. 3.3.3 retired a legacy
        // 64pt offset on every launch and took working coordinates with it;
        // giving up a spot is now something only an explicit recovery does.
        //
        // A fresh NSStatusItem starts blank; the memoized icon state belongs
        // to the previous instance and must not suppress the first apply.
        appliedIcon = nil
        // Recovery must place the full content from the start. A square slot
        // can fit while its expanded title is dropped, leaving a stale frame
        // that incorrectly makes the recovery look successful.
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // A stable identity so macOS remembers the item's position across launches
        // and across rebuilds, instead of re-placing it at the crowded default spot.
        statusItem.autosaveName = StatusItemPlacementSupport.mainAutosaveName(in: .standard)
        statusItem.behavior = []
        statusItem.isVisible = true
        if let button = statusItem.button {
            button.image = BlackHoleGlyph.image(active: false)
            configure(button, action: #selector(clicked), singleLine: false)
        }
        refresh()
        syncMonitorMode()
        updateIconAppearance()
    }

    /// Tears the status item down and builds a fresh one, dropping the hidden state
    /// macOS remembered for it so the rebuilt one is not put straight back out of
    /// sight — while keeping the spot the person arranged, which a brand new
    /// identity would throw away.
    func recreateStatusItem() {
        // The item goes away first: AppKit writes its placement and remembered
        // visibility back under its own name as it is removed, which would put
        // back whatever was cleared a moment earlier.
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        StatusItemPlacementSupport.clearRememberedVisibility(in: .standard)
        installStatusItem()
    }

    /// Starts the item over under a brand new identity, giving up the saved
    /// position along with everything else macOS remembered about it. Last
    /// resort: the item lands wherever macOS puts a first-time item, which on
    /// a crowded bar can be a worse place than the one it came from, so this
    /// is only for an icon that stayed away after keeping its spot.
    func resetStatusItemPlacementIdentity() {
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        StatusItemPlacementSupport.bumpPlacementGeneration(in: .standard)
        installStatusItem()
    }

    private func observe<P: Publisher>(_ publisher: P,
                                       perform: @escaping (StatusItemController, P.Output) -> Void)
        where P.Failure == Never {
        publisher.receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                if let self { perform(self, value) }
            }
            .store(in: &cancellables)
    }

    private func bind() {
        let awake = KeepAwakeManager.shared
        observe(awake.$isActive) { controller, _ in
            controller.updateIconAppearance()
            controller.refresh()
        }
        observe(UpdateService.shared.$state) { controller, _ in controller.updateIconAppearance() }
        let mic = MicMuteService.shared
        observe(mic.$isMuted.combineLatest(mic.$warning)) { controller, _ in controller.refresh() }
        let session = awake.$endDate.combineLatest(awake.$activeAutomationConditions, awake.$waitingForPower)
            .removeDuplicates { $0 == $1 }
        observe(session) { controller, _ in controller.refresh() }
        observe(L10n.shared.$language) { controller, _ in controller.refresh() }
        observe(SystemMonitor.shared.$snapshot) { controller, _ in
            if MenuBarMetric.anyEnabled(in: .standard) { controller.refresh() }
        }
        let visibility = NotificationCenter.default.publisher(for: NotchService.fullscreenVisibilityDidChange)
        observe(visibility) { controller, notification in
            guard let hidden = notification.userInfo?["hidden"] as? Bool,
                  hidden != controller.islandHiddenInFullscreen else { return }
            controller.islandHiddenInFullscreen = hidden
            controller.refresh()
        }
        bindClipboardPreviewIfAvailable()

        // A preference written away from the main thread must not wait for
        // it here (see `DefaultsChangeObserver`).
        defaultsObserver = DefaultsChangeObserver.observe { [weak self] in
            // Showing a status item writes its own remembered position into
            // this same domain and announces it right there on the stack, so
            // reacting immediately would call back into the work that is
            // still running. The reply waits for the next turn of the run
            // loop, and a burst of writes collapses into one.
            self?.scheduleSettingsSync()
        }
    }

    private func scheduleSettingsSync() {
        guard !settingsSyncScheduled else { return }
        settingsSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.settingsSyncScheduled = false
            self.syncMonitorMode()
            self.updateIconAppearance()
            self.refresh()
            self.bindClipboardPreviewIfAvailable()
            self.syncClipboardPreviewItem()
        }
    }

    /// Wires up the clipboard preview's own subscriptions the first time the
    /// feature is actually available — at launch if it already is, or the
    /// moment a settings change (installing it from the hub, included) makes
    /// it so. Referencing ClipboardHistoryService.shared any earlier would
    /// bring the service to life for every launch, reading its saved history
    /// file and scanning its image folder even for someone who never turned
    /// the feature on.
    private func bindClipboardPreviewIfAvailable() {
        guard !clipboardBindingsInstalled, AppFeature.clipboardHistory.isAvailable else { return }
        clipboardBindingsInstalled = true
        let history = ClipboardHistoryService.shared
        observe(history.$latestPasteboardEntry) { controller, _ in controller.syncClipboardPreviewItem() }
        observe(history.$isRunning) { controller, _ in controller.syncClipboardPreviewItem() }
    }

    deinit {
        // The controller lives for the whole process today, but tear down cleanly
        // so a future "recreate the status item" path can't leak a firing timer or
        // a block observer that outlives this instance.
        titleTimer?.invalidate()
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        for item in metricStatusItems.values {
            NSStatusBar.system.removeStatusItem(item)
        }
        if let clipboardPreviewStatusItem {
            NSStatusBar.system.removeStatusItem(clipboardPreviewStatusItem)
        }
    }

    /// Keeps the background sampler in step with the menu bar settings: it runs
    /// continuously only while at least one metric is pinned to the menu bar.
    private func syncMonitorMode() {
        let defaults = UserDefaults.standard
        let interval = Defaults.sanitizedMonitorInterval(defaults.integer(forKey: DefaultsKey.monitorInterval))
        SystemMonitor.shared.setInterval(seconds: interval)
        SystemMonitor.shared.setMenuBarActive(MenuBarMetric.anyEnabled(in: defaults))
    }

    private func syncTitleTimer(keepAwakeActive: Bool,
                                showsCountdown: Bool,
                                endDate: Date?) {
        let shouldRun = MenuBarSpacingSupport.needsTitleRefreshTimer(
            keepAwakeActive: keepAwakeActive,
            showsCountdown: showsCountdown,
            hasEndDate: endDate != nil)
        guard shouldRun else {
            titleTimer?.invalidate()
            titleTimer = nil
            return
        }
        guard titleTimer == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        titleTimer = timer
    }

    private var currentMicBadgeActive: Bool {
        MicMuteService.shared.isMuted
            && UserDefaults.standard.bool(forKey: DefaultsKey.micMuteMenuBarIndicator)
    }

    private var renderedMicBadgeActive: Bool {
        heldSignals?.muted ?? currentMicBadgeActive
    }

    private var currentKeepAwakeSignal: Bool {
        MenuBarSpacingSupport.keepAwakeSignals(active: KeepAwakeManager.shared.isActive,
                                               tint: .current, style: .current)
    }

    /// Whether a running Keep Awake session brings back the glyph the
    /// metrics option hides. Held with the mic badge while a panel is open.
    private var keepAwakeSignal: Bool {
        heldSignals?.awake ?? currentKeepAwakeSignal
    }

    /// Keeps the variable-width mic badge, and whether Keep Awake brings the
    /// hidden glyph back, unchanged while any status item is anchoring an
    /// open panel: either one would resize or show an item and move the
    /// panel with it. The current state is rendered after it closes.
    func setMicBadgeHeld(_ held: Bool) {
        guard held != (heldSignals != nil) else { return }
        heldSignals = held ? (currentMicBadgeActive, currentKeepAwakeSignal) : nil
        if !held { refresh() }
    }

    /// Reflects keep-awake state and an available update in the icon. Updates
    /// keep the blue attention glyph; an active session uses the chosen icon.
    /// With the mute indicator option on, a red slashed mic joins the glyph
    /// while Mic Mute is on, whatever the underlying state. The
    /// glyph can also hide entirely while metrics render in the title (user
    /// option); the decision reads the button's actual title, so it must run
    /// AFTER refresh() writes it — refresh() calls this at its end.
    private var orbitBarPlacement: Bool?

    func applyOrbitBarPlacement() {
        guard AppInfo.managedByOrbit else { return }
        let orbit = "com.yifan117.Orbit" as CFString
        let identifier = "com.yqsoftware.utilities"
        CFPreferencesAppSynchronize(orbit)
        let requested = CFPreferencesCopyAppValue("requestedPlacements" as CFString, orbit) as? [String: String]
        let confirmed = CFPreferencesCopyAppValue("placements" as CFString, orbit) as? [String: String]
        let placement = requested?[identifier] ?? confirmed?[identifier]
        orbitBarPlacement = placement.map { $0 == "Bar" }
        updateIconAppearance()
        guard let visible = orbitBarPlacement, statusItem.isVisible == visible else { return }
        let defaults = UserDefaults.standard
        defaults.set(["pid": ProcessInfo.processInfo.processIdentifier, "visible": visible],
                     forKey: "orbitCaretPlacementApplied")
        defaults.synchronize()
    }

    private func updateIconAppearance() {
        guard let button = statusItem?.button else { return }
        let defaults = UserDefaults.standard
        let visibility = automaticVisibility(titleLength: button.attributedTitle.length,
                                             separate: defaults.bool(forKey: DefaultsKey.menuBarSeparateMetrics),
                                             hasMetrics: MenuBarMetric.anyEnabled(in: defaults))
        mainItemHiddenByChoice = orbitBarPlacement.map { !$0 } ?? visibility.item
        let state = IconState(hidesGlyph: visibility.glyph && orbitBarPlacement != true,
                              hidesItem: mainItemHiddenByChoice, update: visibility.update,
                              awake: KeepAwakeManager.shared.isActive, tint: .current, style: .current,
                              symbol: BlackHoleGlyph.chosenSymbolName, muted: visibility.muted)
        guard state != appliedIcon else { return }
        appliedIcon = state
        statusItem.isVisible = !state.hidesItem
        if state.hidesGlyph {
            button.image = Self.emptyStatusImage
        } else {
            let image = state.update ? BlackHoleGlyph.attentionImage() : BlackHoleGlyph.image(active: state.awake)
            button.image = state.muted ? (BlackHoleGlyph.micMutedImage(over: image) ?? image) : image
        }
    }

    // Title padding follows the automatic glyph decision even when Orbit
    // explicitly places the item in the bar.
    private func automaticVisibility(titleLength: Int, separate: Bool, hasMetrics: @autoclosure () -> Bool)
        -> (glyph: Bool, item: Bool, update: Bool, muted: Bool) {
        let defaults = UserDefaults.standard
        let update: Bool
        if case .available = UpdateService.shared.state { update = true } else { update = false }
        let muted = renderedMicBadgeActive
        let signal = update || muted
        if MenuBarSpacingSupport.islandHidesStatusIcon(in: defaults, hiddenInFullscreen: islandHiddenInFullscreen),
           !signal {
            return (true, titleLength == 0, update, muted)
        }
        let enabled = defaults.bool(forKey: DefaultsKey.menuBarHideIconWithMetrics)
        let metrics = hasMetrics()
        let required = signal || keepAwakeSignal
        let glyph = MenuBarSpacingSupport.shouldHideStatusIcon(
            optionEnabled: enabled, separateMetrics: separate, metricsEnabled: metrics,
            renderedTitleLength: titleLength, mustShowForSignal: required)
        let item = MenuBarSpacingSupport.shouldHideMainStatusItem(
            optionEnabled: enabled, separateMetrics: separate, metricItemsShown: renderedMetricItemCount,
            renderedTitleLength: titleLength, mustShowForSignal: required)
        return (glyph, item, update, muted)
    }

    @objc private func clicked() {
        guard let event = NSApp.currentEvent else { onLeftClick?(); return }
        if event.type == .rightMouseUp {
            onRightClick?(statusItem.button)
            return
        }
        guard event.type == .leftMouseUp, !combinedMetricHitRuns.isEmpty,
              UserDefaults.standard.bool(forKey: DefaultsKey.menuBarReadingClicks),
              let button = statusItem.button,
              let location = readingClick(event, button: button),
              let reading = combinedMetric(at: location, in: button) else {
            onLeftClick?()
            return
        }
        onMetricClick?(reading.metric, button, reading.rect)
    }

    private func readingClick(_ event: NSEvent, button: NSStatusBarButton) -> NSPoint? {
        let point = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
           let local = localPoint(point, on: screen, in: button) { return local }
        // On a replicated menu bar only trust the event's local coordinates
        // when its window is known to own this button.
        guard let window = event.window, window === button.window else { return nil }
        return button.convert(event.locationInWindow, from: nil)
    }

    /// Maps a click inside the combined title to the reading drawn under it.
    /// The glyph, the countdown and the gaps between readings are not runs, so
    /// clicking them keeps the item's normal panel behavior. The returned rect
    /// is the reading's span in the button, so the panel can open under it.
    private func combinedMetric(at point: NSPoint,
                                in button: NSStatusBarButton) -> (metric: MenuBarMetric, rect: NSRect)? {
        guard !combinedMetricHitRuns.isEmpty,
              let cell = button.cell as? NSButtonCell else { return nil }
        let title = button.attributedTitle
        let titleRect = cell.titleRect(forBounds: button.bounds)
        guard titleRect.width > 0, titleRect.height > 0,
              point.x >= titleRect.minX, point.x <= titleRect.maxX,
              point.y >= button.bounds.minY, point.y <= button.bounds.maxY else { return nil }

        let storage = NSTextStorage(attributedString: title)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: ceil(title.size().width) + 8,
                                                     height: titleRect.height))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 1
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)

        for run in combinedMetricHitRuns {
            guard NSMaxRange(run.range) <= title.length else { continue }
            let glyphs = layout.glyphRange(forCharacterRange: run.range, actualCharacterRange: nil)
            let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let left = titleRect.minX + box.minX
            let right = titleRect.minX + box.maxX
            guard left <= point.x && point.x <= right else { continue }
            return anchorSpan(left, right, in: button.bounds).map { (run.metric, $0) }
        }
        return nil
    }

    /// The item a right-click menu opens from: the main one while it is in
    /// the bar, otherwise the item that was clicked. A menu set on an item
    /// that is out of the bar has nowhere on screen to open from.
    func menuHost(for button: NSStatusBarButton?) -> NSStatusItem {
        guard !statusItem.isVisible, let button else { return statusItem }
        let others = [clipboardPreviewStatusItem].compactMap { $0 } + Array(metricStatusItems.values)
        return others.first { $0.button === button } ?? statusItem
    }

    /// Updates the countdown title and tooltip from the current session state.
    func refresh() {
        switch refreshState {
        case .drawing, .invalidated:
            refreshState = .invalidated
        case .idle:
            refreshState = .drawing
            performRefresh()
            let repeatOnNextTurn = refreshState == .invalidated
            refreshState = .idle
            if repeatOnNextTurn {
                DispatchQueue.main.async { [weak self] in self?.refresh() }
            }
        }
    }

    private static func countdown(seconds: TimeInterval?) -> String {
        guard let seconds else { return "∞" }
        let minutes = max(1, Int(seconds) / 60)
        if minutes < 60 { return "\(minutes) min" }
        let (hours, remainder) = minutes.quotientAndRemainder(dividingBy: 60)
        return String(format: "%d:%02d", hours, remainder)
    }

    private func applyTitle(_ title: NSMutableAttributedString, stacked: Bool, to button: NSStatusBarButton) {
        let font = MenuBarRenderer.statusFont(stacked: stacked)
        let range = NSRange(location: 0, length: title.length)
        title.addAttribute(.font, value: font, range: range)
        if stacked {
            let style = NSMutableParagraphStyle()
            style.alignment = .left
            style.lineBreakMode = .byClipping
            style.minimumLineHeight = MenuBarRenderer.statusLineHeight(stacked: true)
            style.maximumLineHeight = style.minimumLineHeight
            title.addAttributes([.paragraphStyle: style, .baselineOffset: -0.4], range: range)
        }
        if button.font?.isEqual(font) != true { button.font = font }
        if !MenuBarSpacingSupport.metricTitleMatches(title, current: button.attributedTitle) {
            button.attributedTitle = title
        }
    }

    private func performRefresh() {
        guard let button = statusItem?.button else { return }
        let manager = KeepAwakeManager.shared
        let strings = L10n.shared.s
        let defaults = UserDefaults.standard
        let snapshot = SystemMonitor.shared.snapshot
        let metrics = MenuBarMetric.enabled(in: defaults)
        let separateMetrics = defaults.bool(forKey: DefaultsKey.menuBarSeparateMetrics)

        let countdownEnabled = defaults.bool(forKey: DefaultsKey.showCountdown)
        syncTitleTimer(keepAwakeActive: manager.isActive, showsCountdown: countdownEnabled, endDate: manager.endDate)
        let countdown = manager.isActive && countdownEnabled
            ? Self.countdown(seconds: manager.endDate?.timeIntervalSinceNow) : ""
        let title = NSMutableAttributedString(string: countdown)
        var runs: [CombinedMetricHitRun] = []
        if separateMetrics {
            refreshMetricStatusItems(metrics: metrics, snapshot: snapshot, strings: strings)
        } else {
            removeMetricStatusItems(except: [])
            renderedMetricItemCount = 0
            if !metrics.isEmpty {
                runs = Self.appendMetrics(metrics, snapshot: snapshot, strings: strings, to: title)
            }
        }

        if statusItem.length != NSStatusItem.variableLength { statusItem.length = NSStatusItem.variableLength }
        if title.length == 0 {
            if button.attributedTitle.length > 0 { button.attributedTitle = title }
            if button.imagePosition != .imageOnly { button.imagePosition = .imageOnly }
        } else {
            let visibility = automaticVisibility(titleLength: title.length, separate: separateMetrics,
                                                 hasMetrics: !metrics.isEmpty)
            if !visibility.glyph {
                title.insert(NSAttributedString(string: " "), at: 0)
                for index in runs.indices { runs[index].range.location += 1 }
            }
            applyTitle(title, stacked: title.string.contains("\n"), to: button)
            if button.imagePosition != .imageLeading { button.imagePosition = .imageLeading }
        }
        combinedMetricHitRuns = runs

        var toolTip: String
        if manager.isActive {
            if manager.sessionTrigger == .automation || manager.waitingForPower {
                toolTip = FeatureStrings.keepAwakeAutomation(L10n.shared.language)
                    .activeStatus(for: manager.activeAutomationConditions,
                                  waitingForPower: manager.waitingForPower)
            } else if let end = manager.endDate {
                toolTip = "\(strings.statusActiveUntil) \(Self.timeFormatter.string(from: end))"
            } else {
                toolTip = strings.statusActiveIndefinite
            }
        } else {
            toolTip = strings.statusIdleTooltip
        }
        if UserDefaults.standard.bool(forKey: DefaultsKey.micMuteMenuBarIndicator), let warning = MicMuteService.shared.warning {
            toolTip += "\n" + warning.message
        }
        if button.toolTip != toolTip {
            button.toolTip = toolTip
        }

        // The icon decision depends on the title just written (the glyph may
        // hide only while metrics actually render), so it re-runs here — the
        // one place where title and icon can never get out of step.
        updateIconAppearance()
    }

    private func refreshMetricStatusItems(metrics: [MenuBarMetric],
                                          snapshot: SystemSnapshot,
                                          strings: Strings) {
        let groups = Self.metricStatusGroups(for: metrics, strings: strings)
        removeMetricStatusItems(except: Set(groups.map(\.id)))
        var count = 0
        for group in groups {
            let title = MenuBarRenderer.attributed(for: snapshot, metrics: group.metrics, allowStacked: false)
            let id = group.id
            if title.length == 0 {
                let misses = (metricEmptyRenders[id] ?? 0) + 1
                guard MenuBarSpacingSupport.keepsMetricStatusItem(
                    hasRenderedTitle: false, itemExists: metricStatusItems[id] != nil,
                    consecutiveEmptyRenders: misses) else {
                    removeMetricStatusItem(for: id)
                    continue
                }
                metricEmptyRenders[id] = misses
            } else {
                metricEmptyRenders[id] = 0
                count += 1
            }
            metricStatusItemFocus[id] = group.focusMetric
            let item = metricStatusItems[id] ?? installMetricStatusItem(for: group)
            guard let button = textButton(for: item) else { continue }
            applyTitle(NSMutableAttributedString(attributedString: title), stacked: false, to: button)
            hideImage(on: button)
            if button.toolTip != group.title { button.toolTip = group.title }
        }
        renderedMetricItemCount = count
    }

    private func textButton(for item: NSStatusItem, visible: Bool? = nil) -> NSStatusBarButton? {
        if item.length != NSStatusItem.variableLength { item.length = NSStatusItem.variableLength }
        if let visible, item.isVisible != visible { item.isVisible = visible }
        return item.button
    }

    // A non-nil image keeps AppKit's inactive-display dimming.
    private func hideImage(on button: NSStatusBarButton) {
        if button.image !== Self.emptyStatusImage { button.image = Self.emptyStatusImage }
        if button.imagePosition != .noImage { button.imagePosition = .noImage }
    }

    /// How the enabled metrics split into separate items. Static so the
    /// Settings preview draws the same split the bar does.
    static func metricStatusGroups(for metrics: [MenuBarMetric], strings: Strings) -> [MetricStatusGroup] {
        let combine = MenuBarMetricAppearance.current.allowsCombinedTemperatures
            && UserDefaults.standard.bool(forKey: DefaultsKey.menuBarCombineTemperatures)
        let enabled = Set(metrics)
        var seen: Set<MenuBarMetric> = []
        func pair(for metric: MenuBarMetric) -> [MenuBarMetric] {
            switch metric {
            case .cpu, .cpuTemperature: return [.cpu, .cpuTemperature]
            case .gpu, .gpuTemperature: return [.gpu, .gpuTemperature]
            case .battery, .batteryTemperature: return [.battery, .batteryTemperature]
            default: return [metric]
            }
        }
        return metrics.compactMap { metric in
            let members = combine ? pair(for: metric) : [metric]
            let primary = members[0]
            guard !combine || seen.insert(primary).inserted else { return nil }
            let readings = members.filter(enabled.contains)
            guard let focus = readings.first else { return nil }
            return MetricStatusGroup(id: primary.rawValue, metrics: readings,
                                     focusMetric: focus, title: focus.title(strings))
        }
    }

    /// Builds the combined title one reading group at a time so each run's
    /// character range is known. The title shown by the item comes from the
    /// same groups that produce the runs, so a future renderer or grouping
    /// change cannot hand a click to the wrong reading.
    // Measure runs directly in the countdown-prefixed string. Empty groups
    // contribute neither glue nor a hit area.
    private static func appendMetrics(_ metrics: [MenuBarMetric], snapshot: SystemSnapshot,
                                      strings: Strings, to title: NSMutableAttributedString) -> [CombinedMetricHitRun] {
        let stacked = title.length == 0
        let glue = MenuBarSpacingSupport.blockGlue(readableStyle: false, spacing: .current)
        var runs: [CombinedMetricHitRun] = []
        for group in metricStatusGroups(for: metrics, strings: strings) {
            let part = MenuBarRenderer.attributed(for: snapshot, metrics: group.metrics,
                                                  allowStacked: stacked, linePrefix: " ")
            guard part.length > 0 else { continue }
            if title.length > 0 {
                title.append(NSAttributedString(string: runs.isEmpty ? "  " : glue))
            }
            let range = NSRange(location: title.length, length: part.length)
            title.append(part)
            runs.append(CombinedMetricHitRun(metric: group.focusMetric, range: range))
        }
        return runs
    }

    private func installMetricStatusItem(for group: MetricStatusGroup) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "\(Self.metricAutosavePrefix).\(group.id)"
        item.behavior = []
        // Registered before it is shown: showing it writes its remembered
        // position and announces that write while this call is still on the
        // stack, and an unregistered item would be built all over again by
        // whoever answers that announcement.
        metricStatusItems[group.id] = item
        metricStatusItemFocus[group.id] = group.focusMetric
        item.isVisible = true
        if let button = item.button {
            configure(button, action: #selector(metricClicked(_:)), singleLine: true)
            button.identifier = NSUserInterfaceItemIdentifier("\(Self.metricAutosavePrefix).\(group.id)")
        }
        return item
    }

    @objc private func metricClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            onRightClick?(sender)
            return
        }
        guard let metric = focusMetric(from: sender) else {
            onLeftClick?()
            return
        }
        onMetricClick?(metric, sender, sender.bounds)
    }

    private func focusMetric(from button: NSStatusBarButton) -> MenuBarMetric? {
        let prefix = "\(Self.metricAutosavePrefix)."
        guard let identifier = button.identifier?.rawValue,
              identifier.hasPrefix(prefix) else { return nil }
        return metricStatusItemFocus[String(identifier.dropFirst(prefix.count))]
    }

    private func removeMetricStatusItems(except wanted: Set<String>) {
        let staleMetrics = metricStatusItems.keys.filter { !wanted.contains($0) }
        for id in staleMetrics {
            removeMetricStatusItem(for: id)
        }
    }

    private func removeMetricStatusItem(for id: String) {
        metricStatusItemFocus.removeValue(forKey: id)
        metricEmptyRenders.removeValue(forKey: id)
        guard let item = metricStatusItems.removeValue(forKey: id) else { return }
        NSStatusBar.system.removeStatusItem(item)
    }

    // MARK: - Clipboard preview item

    /// Creates or removes the clipboard preview item for the feature itself
    /// being on or off, and keeps its text current while it exists — hidden
    /// rather than removed when there is simply nothing to show, so it never
    /// sits in the bar as a bare empty gap.
    /// Runs on every entries/isRunning change and on every settings sync, so
    /// toggling the option or the character limit takes effect immediately.
    private func syncClipboardPreviewItem() {
        let defaults = UserDefaults.standard
        // Delay construction until all preference checks have passed.
        guard AppFeature.clipboardHistory.isAvailable,
              defaults.bool(forKey: DefaultsKey.clipboardHistoryEnabled),
              defaults.bool(forKey: DefaultsKey.clipboardHistoryMenuBarPreview),
              ClipboardHistoryService.shared.isRunning else {
            removeClipboardPreviewStatusItem()
            return
        }
        // Keep the existing slot while empty. Only the latest entry can
        // represent the pasteboard after a clear or an excluded copy.
        let entry = ClipboardHistoryService.shared.latestPasteboardEntry
        let limit = Defaults.sanitizedClipboardMenuBarPreviewLength(
            defaults.integer(forKey: DefaultsKey.clipboardHistoryMenuBarPreviewLength))
        let text = entry?.menuBarText(maxCharacters: limit) ?? ""
        let item = clipboardPreviewStatusItem ?? installClipboardPreviewStatusItem()
        guard let button = textButton(for: item, visible: entry != nil) else { return }
        hideImage(on: button)
        let font = MenuBarRenderer.statusFont(stacked: false)
        if button.font?.isEqual(font) != true { button.font = font }
        if button.title != text { button.title = text }
        let tooltip = entry?.menuBarText(maxCharacters: ClipboardHistoryEditing.tooltipCharacters) ?? ""
        if button.toolTip != tooltip { button.toolTip = tooltip }
    }

    private func installClipboardPreviewStatusItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = Self.clipboardPreviewAutosaveName
        item.behavior = []
        // Registered before it is shown, for the same reason as
        // installMetricStatusItem: showing it writes and announces its
        // remembered position while this call is still on the stack.
        clipboardPreviewStatusItem = item
        item.isVisible = true
        if let button = item.button {
            configure(button, action: #selector(clipboardPreviewClicked), singleLine: true)
        }
        return item
    }

    @objc private func clipboardPreviewClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            onRightClick?(clipboardPreviewStatusItem?.button)
            return
        }
        onClipboardPreviewClick?()
    }

    private func removeClipboardPreviewStatusItem() {
        guard let item = clipboardPreviewStatusItem else { return }
        clipboardPreviewStatusItem = nil
        NSStatusBar.system.removeStatusItem(item)
    }
}

/// The official mark, bundled as a template image so the idle state adapts to
/// light and dark menu bars. Active states can use real colors for attention.
/// A system symbol named in the menu bar settings can take the mark's place.
enum BlackHoleGlyph {
    /// Canvas shared by the square mark, active indicators and custom symbols.
    static let pointSize = NSSize(width: 26, height: 20)

    /// Match the 16-point Orbit mark.
    private static let symbolHeight: CGFloat = 16

    /// Both scale representations go into one NSImage — loading the 1x file
    /// alone would render blurry on Retina menu bars.
    private static let base: NSImage? = {
        let image = NSImage(size: pointSize)
        for resource in ["MenuBarIcon", "MenuBarIcon@2x"] {
            guard let url = Bundle.main.url(forResource: resource, withExtension: "png"),
                  let data = try? Data(contentsOf: url),
                  let rep = NSBitmapImageRep(data: data)
            else { continue }
            rep.size = pointSize
            image.addRepresentation(rep)
        }
        guard !image.representations.isEmpty else { return nil }
        image.isTemplate = true
        return image
    }()

    /// The symbol named in the menu bar settings, empty for the mark.
    static var chosenSymbolName: String {
        Defaults.sanitizedMenuBarIconSymbol(
            UserDefaults.standard.string(forKey: DefaultsKey.menuBarIconSymbol))
    }

    /// What every state starts from: the chosen symbol, or the bundled mark
    /// when none is chosen or this Mac has no symbol by that name.
    static func mark(symbolName: String = BlackHoleGlyph.chosenSymbolName) -> NSImage? {
        customMark(named: symbolName) ?? base
    }

    /// A system symbol on the canvas the active symbols use, or nil when
    /// this Mac has no symbol by that name: a typo, or a name from a newer
    /// macOS that came with a settings backup.
    static func customMark(named name: String) -> NSImage? {
        guard !name.isEmpty else { return nil }
        return fixedSizeSymbol(named: name)
    }

    static func image(active: Bool) -> NSImage? {
        let tint = KeepAwakeIconTint.current
        guard active else { return mark() ?? fallback(active: false) }
        return activeImage(style: .current, tint: tint)
    }

    static func activeImage(style: KeepAwakeActiveIcon,
                            tint: KeepAwakeIconTint = .orange) -> NSImage? {
        let source: NSImage?
        if let symbolName = style.systemSymbolName {
            source = fixedSizeSymbol(named: symbolName, drop: style.menuBarDrop)
        } else {
            source = mark()
        }
        guard let source else { return fallback(active: tint != .none) }
        guard let color = color(for: tint) else {
            source.isTemplate = true
            return source
        }
        return tintedImage(source, color: color) ?? fallback(active: true)
    }

    /// System symbols have different natural widths. Center them inside the
    /// same canvas as the app glyph so activation never shifts nearby items.
    ///
    /// Sized by the symbol's ink rather than its bounding box: SF Symbols pad
    /// their box by different amounts, so fitting the box leaves each style a
    /// different, smaller size than asked for.
    private static func fixedSizeSymbol(named name: String, drop: CGFloat = 0) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold)),
              symbol.size.width > 0,
              symbol.size.height > 0,
              let ink = inkBounds(of: symbol),
              ink.width > 0, ink.height > 0 else { return nil }
        let scale = min(symbolHeight / ink.height, (pointSize.width - 2) / ink.width)
        let drawSize = NSSize(width: symbol.size.width * scale,
                              height: symbol.size.height * scale)
        // Offsets used to center the ink rather than the padded box.
        let inkOrigin = NSPoint(x: ink.minX * scale, y: ink.minY * scale)
        let inkSize = NSSize(width: ink.width * scale, height: ink.height * scale)
        let image = NSImage(size: pointSize, flipped: false) { rect in
            let target = NSRect(x: rect.midX - inkOrigin.x - inkSize.width / 2,
                                y: rect.midY - inkOrigin.y - inkSize.height / 2 - drop,
                                width: drawSize.width,
                                height: drawSize.height)
            symbol.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Bounding box of an image's visible pixels, in its own (bottom-up) point
    /// space. Only runs when the menu bar icon changes, so rasterizing is cheap.
    private static func inkBounds(of image: NSImage) -> NSRect? {
        let sampling = 2
        let wide = Int(ceil(image.size.width)) * sampling
        let high = Int(ceil(image.size.height)) * sampling
        guard wide > 0, high > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // The context comes from the rep's pixel dimensions, so it draws in
        // pixels; fill the whole bitmap and scale the bounds back down. A
        // point-sized rect here would only cover a corner of it.
        image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(wide), height: CGFloat(high)))
        NSGraphicsContext.restoreGraphicsState()

        // Only the first and last painted pixel of each row affect the
        // union. Bitmap coordinates start at the top of the image.
        var bounds = CGRect.null
        for row in 0..<high {
            func painted(_ x: Int) -> Bool {
                (rep.colorAt(x: x, y: row)?.alphaComponent ?? 0) > 0.05
            }
            guard let left = (0..<wide).first(where: painted) else { continue }
            let right = ((left + 1)..<wide).last(where: painted) ?? left
            bounds = bounds.union(CGRect(x: left, y: high - row - 1, width: right - left + 1, height: 1))
        }
        guard !bounds.isNull else { return nil }
        let scale = 1 / CGFloat(sampling)
        return bounds.applying(CGAffineTransform(scaleX: scale, y: scale))
    }

    /// A blue, full-strength glyph used to flag an available update. Non-template
    /// (a real color), drawn by masking blue into the glyph's shape.
    static func attentionImage() -> NSImage? {
        guard let glyph = mark() else { return fallback(active: true) }
        return tintedImage(glyph, color: .systemBlue) ?? fallback(active: true)
    }

    /// The given state image with a red slashed microphone beside it, shown
    /// while the mute indicator option is on and Mic Mute is active. The badge
    /// is a real color, so the composite can't stay a template image; the
    /// drawing handler runs against the destination appearance, which keeps a
    /// template underlying glyph legible on both light and dark menu bars.
    static func micMutedImage(over underlying: NSImage?) -> NSImage? {
        guard let underlying else { return nil }
        guard let badge = NSImage(systemSymbolName: "mic.slash.fill",
                                  accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold)) else { return nil }
        let badgeX = underlying.size.width + 2
        let size = NSSize(width: badgeX + badge.size.width, height: max(underlying.size.height, badge.size.height))
        let composed = NSImage(size: size, flipped: false) { _ in
            func draw(_ image: NSImage, x: CGFloat, tint: NSColor?) {
                let origin = NSPoint(x: x, y: (size.height - image.size.height) / 2)
                let rect = NSRect(origin: origin, size: image.size)
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                if let tint {
                    tint.setFill()
                    rect.fill(using: .sourceAtop)
                }
            }
            draw(underlying, x: 0, tint: underlying.isTemplate ? .labelColor : nil)
            draw(badge, x: badgeX, tint: .systemRed)
            return true
        }
        composed.isTemplate = false
        return composed
    }

    private static func tintedImage(_ source: NSImage, color: NSColor) -> NSImage? {
        let tinted = NSImage(size: source.size, flipped: false) { rect in
            source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        return tinted
    }

    private static func color(for tint: KeepAwakeIconTint) -> NSColor? {
        switch tint {
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        case .none: return nil
        }
    }

    /// Keeps a recognizable presence if the bundled asset is ever missing
    /// (e.g. running the bare binary from build/).
    private static func fallback(active: Bool) -> NSImage? {
        if let symbol = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: AppInfo.name)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: active ? .bold : .regular)) {
            symbol.isTemplate = true
            return symbol
        }
        // Guaranteed last resort: draw a filled circle so the button always has a
        // visible, clickable image and can never become a zero-width, invisible item.
        let drawn = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
        drawn.isTemplate = true
        return drawn
    }
}
