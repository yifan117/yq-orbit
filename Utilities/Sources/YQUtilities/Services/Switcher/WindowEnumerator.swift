// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Index window metadata and consolidate AX evidence and session ordering.

import AppKit
import ApplicationServices
import CoreGraphics

/// One session's window list. Capture IDs before asking Accessibility, then
/// fetch their metadata beside the AX batch. Both answers can be read again.
final class WindowServerWindowList {
    private let lock = NSLock()
    private var windowInfo: [[String: Any]] = []
    private let identifiersCaptured = DispatchGroup()
    private let captured = DispatchGroup()
    /// Focus-history revision sampled before this capture's window-server query.
    /// Nil when the caller did not pair one; the walk then reads its own.
    let historyRevision: UUID?

    // Two in-flight calls allow a fresh session past one cancelled system
    // call. Queued cancelled sessions do no work; threads cannot grow unbounded.
    private static let captureQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.yqsoftware.utilities.switcher.window-server-metadata"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    private init(historyRevision: UUID?) {
        self.historyRevision = historyRevision
        identifiersCaptured.enter()
        captured.enter()
    }

    static func begin(isCancelled: @escaping () -> Bool = { false },
                      historyRevision: UUID? = nil) -> WindowServerWindowList {
        let list = WindowServerWindowList(historyRevision: historyRevision)
        captureQueue.addOperation {
            list.capture(isCancelled)
        }
        return list
    }

    private func capture(_ cancelled: () -> Bool) {
        defer { captured.leave() }
        func identifiers() -> CFArray? {
            defer { identifiersCaptured.leave() }
            guard !cancelled() else { return nil }
            if let ids = SpaceWindowBridge.windowIDList() { return ids }
            // Systems without a separate ID query still require metadata
            // before the first AX read.
            let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
            lock.withLock { windowInfo = rows ?? [] }
            return nil
        }
        guard let ids = identifiers(), !cancelled() else { return }
        let rows = CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]]
        lock.withLock { windowInfo = rows ?? [] }
    }

    func waitForWindowIDs(isCancelled: () -> Bool) -> Bool {
        wait(for: identifiersCaptured, isCancelled: isCancelled)
    }

    func take(isCancelled: () -> Bool = { false }) -> [[String: Any]]? {
        guard wait(for: captured, isCancelled: isCancelled) else { return nil }
        return lock.withLock { windowInfo }
    }

    private func wait(for group: DispatchGroup, isCancelled: () -> Bool) -> Bool {
        while !isCancelled() {
            if group.wait(timeout: .now() + .milliseconds(10)) == .success {
                return !isCancelled()
            }
        }
        return false
    }
}

/// Builds the list of switchable windows from the window server and
/// Accessibility.
///
/// `CGWindowListCopyWindowInfo` is queried with `.optionAll` so windows that
/// are minimized or parked on other Spaces are included when WindowServer
/// exposes them. Fullscreen windows on other Spaces can be missing from that
/// list, so Accessibility supplies a second pass for real app windows by id.
/// The result is then ordered by how recently each window was used (see
/// `WindowUseTracker`), so the switcher matches the system ⌘Tab toggle.
/// Window titles require Screen Recording on modern macOS; YQUtilities's own
/// titled windows use NSWindow metadata so Settings remains reachable even
/// though the app is a menu-bar accessory.
enum WindowEnumerator {
    struct DisplayScope: Sendable {
        let bounds: [CGRect]
        let targetIndex: Int
    }

    struct WindowList {
        var items: [SwitcherItem]
        /// Unfiltered source context keeps activation and panel placement tied
        /// to the foreground window even when it belongs to another display.
        let sourceItems: [SwitcherItem]
        var activationSnapshot: SwitcherWindowServerSnapshot? = nil
        var capturedVisibleSpaces: Set<UInt64>? = nil
        var bundleIdentifiers: [pid_t: String] = [:]
        var nativeFullscreenWindowIDs: Set<CGWindowID> = []
        var observedWindowIDs: Set<CGWindowID> = []
        var rejectedWindowIDs: Set<CGWindowID> = []
        var focusedWindowIDsByOwner: [pid_t: CGWindowID] = [:]
        var accessibilityElements: [CGWindowID: AXUIElement] = [:]
    }

    struct AppSnapshot: Sendable {
        let pid: pid_t
        let bundleIdentifier: String?
        let localizedName: String?
        let activationPolicy: NSApplication.ActivationPolicy
        let isHidden: Bool
        let bundlePath: String?
        let executablePath: String?

        var isRegular: Bool { activationPolicy == .regular }
    }

    struct Snapshot: Sendable {
        let accessibilityGranted: Bool
        var runningApps: [AppSnapshot]
        let ownWindowTitles: [CGWindowID: String]
        let screenFrames: [CGRect]
        let displayIDsByUUID: [String: CGDirectDisplayID]
    }

    /// Window surfaces larger than this are considered real, switchable windows.
    private static let minimumSize = CGSize(width: 80, height: 60)
    /// Hard cap to keep the switcher readable and captures cheap. Sized to the
    /// thumbnail cache in `WindowPreviewProvider`, which already budgets for
    /// this many previews. `visibleSelectionIndices` spends the budget so every
    /// app keeps an entry before any app gets a second one.
    private static let maximumCount = 48
    /// AX calls normally return in a few milliseconds. A process that cannot
    /// answer within this ceiling must not hold the switcher behind it.
    private static let messagingTimeout: Float = 0.1
    /// Aggregate worker cap across every concurrent Dock, preview, Command Bar,
    /// and Switcher Accessibility batch.
    private static let maximumConcurrentQueries = 24
    private static let accessibilityQueryQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = maximumConcurrentQueries
        return queue
    }()
    /// Ceiling on the whole batch. The Switcher waits on its serial session
    /// queue, which must stay bounded for later shortcuts. The five synchronous
    /// `listWindows(for:)` Dock and switcher callers still run on main, so this
    /// bound also prevents their walks from stalling main and the event taps
    /// (issues #971 and #189).
    private static let accessibilityBatchBudget: TimeInterval = 5.0

    /// The apps one walk works with, after window-server owners have been
    /// merged into the running-apps snapshot. Accessibility is asked once,
    /// for this set, and a source prefetch never adds a process to it.
    private struct WalkApps {
        let runningApps: [AppSnapshot]
        let regularApps: [pid_t: String]
        let compatibilityLayerPids: Set<pid_t>
        let bundleIdentifiers: [pid_t: String]
        let embeddedHostPIDs: [pid_t: pid_t]
        let prohibitedHelperPIDs: Set<pid_t>
        let accessibilityPIDs: Set<pid_t>
    }

    private static func regularBundlePaths(in apps: [AppSnapshot]) -> [pid_t: String] {
        var paths: [pid_t: String] = [:]
        for app in apps where app.isRegular && app.pid > 0 {
            if let path = app.bundlePath { paths[app.pid] = path }
        }
        return paths
    }

    /// The first window of an embedded process has no remembered item identifying its host yet.
    static func appPID(forWindowOwner owner: pid_t, runningApps: [AppSnapshot]) -> pid_t? {
        let known = runningApps.first { $0.pid == owner }
        let live = known == nil ? NSRunningApplication(processIdentifier: owner) : nil
        guard live?.isTerminated != true else { return nil }
        if known?.isRegular == true || live?.activationPolicy == .regular { return owner }
        guard let path = known?.bundlePath ?? live?.bundleURL?.path else { return nil }
        return SwitcherSupport.embeddedHostPID(helperBundlePath: path,
                                              regularBundlePaths: regularBundlePaths(in: runningApps))
    }

    /// The apps of one walk, and the ones it asks through Accessibility.
    ///
    /// The regular process owns the app identity, but an embedded accessory
    /// process can own its real windows. Keep all WindowServer mappings even
    /// when a helper's activation policy rules out an Accessibility query.
    private static func walkApps(runningApps: [AppSnapshot],
                                 ownPID: pid_t,
                                 filterPID: pid_t?) -> WalkApps {
        let paths = regularBundlePaths(in: runningApps)
        var names = [ownPID: AppInfo.name]
        // Compatibility-layer processes can own ordinary windows (#274).
        var compatibility = Set<pid_t>()
        var hosts: [pid_t: pid_t] = [:]
        var bundles: [pid_t: String] = [:]
        var counts: [pid_t: Int] = [:]
        var prohibited = Set<pid_t>()
        for app in runningApps {
            let id = app.pid
            counts[id, default: 0] += 1
            if app.activationPolicy == .prohibited { prohibited.insert(id) }
            if bundles[id] == nil { bundles[id] = app.bundleIdentifier }
            if app.isRegular {
                if id != ownPID { names[id] = app.localizedName ?? "" }
            } else if hosts[id] == nil, let path = app.bundlePath {
                hosts[id] = SwitcherSupport.embeddedHostPID(helperBundlePath: path, regularBundlePaths: paths)
            }
            if SwitcherSupport.isCompatibilityLayerApp(bundleIdentifier: app.bundleIdentifier,
                                                        executablePath: app.executablePath,
                                                        localizedName: app.localizedName) {
                compatibility.insert(id)
                if names[id] == nil { names[id] = app.localizedName ?? "" }
            }
        }
        // During a relaunch multiple snapshots can describe a PID. Suppress
        // AX only for a single, unambiguously prohibited helper.
        let blocked = prohibited.filter { counts[$0] == 1 && hosts[$0] != nil && names[$0] == nil }
        let readers = SwitcherSupport.accessibilityPIDs(regularAppPIDs: Set(names.keys),
                                                        embeddedHostPIDs: hosts, ownPID: ownPID,
                                                        filterPID: filterPID)
        return WalkApps(runningApps: runningApps, regularApps: names, compatibilityLayerPids: compatibility,
                        bundleIdentifiers: bundles, embeddedHostPIDs: hosts, prohibitedHelperPIDs: blocked,
                        accessibilityPIDs: readers.subtracting(blocked))
    }

    /// Start collecting the WindowServer list with the current history revision.
    static func beginWindowServerCapture(isCancelled: @escaping () -> Bool) -> WindowServerWindowList {
        // Sample before the query is queued. A window focused while the query
        // runs then changes this revision, and reconcile keeps that focus.
        let historyRevision = WindowUseTracker.shared.historyRevision
        return WindowServerWindowList.begin(isCancelled: isCancelled,
                                            historyRevision: historyRevision)
    }

    /// Queues the source app's Accessibility window list on the shared worker
    /// cap. The worker waits for this capture's window ids before the read, so
    /// the caller does not block and the list cannot precede the CG candidates
    /// it will be checked against. Nil when this source would not have been
    /// asked: no permission, not a regular app, this process, or a walk that
    /// is already gone.
    static func beginSourcePrefetch(for pid: pid_t,
                                    isRegular: Bool,
                                    accessibilityGranted: Bool,
                                    windowServerCapture: WindowServerWindowList,
                                    isCancelled: @escaping () -> Bool) -> WindowEnumeratorAccessibilityPrefetch<AXUIElement>? {
        guard accessibilityGranted,
              isRegular,
              pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier,
              !isCancelled() else { return nil }
        return WindowEnumeratorAccessibilityPrefetch.start(
            for: pid,
            timeout: messagingTimeout,
            queue: accessibilityQueryQueue,
            isCancelled: isCancelled,
            beforeRead: { windowServerCapture.waitForWindowIDs(isCancelled: isCancelled) })
    }

    static func runningApplications() -> [AppSnapshot] {
        NSWorkspace.shared.runningApplications.compactMap { app -> AppSnapshot? in
            guard !app.isTerminated else { return nil }
            return AppSnapshot(pid: app.processIdentifier,
                               bundleIdentifier: app.bundleIdentifier,
                               localizedName: app.localizedName,
                               activationPolicy: app.activationPolicy,
                               isHidden: app.isHidden,
                               bundlePath: app.bundleURL?.path,
                               executablePath: app.executableURL?.path)
        }
    }

    static func ownWindowID(for window: NSWindow) -> CGWindowID? {
        guard window.styleMask.contains(.titled), window.canBecomeKey,
              window.isVisible || window.isMiniaturized else { return nil }
        let number = window.windowNumber
        return number > 0 ? CGWindowID(exactly: number) : nil
    }

    /// Copies all AppKit-owned enumeration inputs into values that can safely
    /// cross to the serial enumeration queue.
    static func snapshot(includingRunningApps: Bool = true) -> Snapshot {
        dispatchPrecondition(condition: .onQueue(.main))
        var ownWindowTitles: [CGWindowID: String] = [:]
        for window in NSApp.windows {
            guard let windowID = ownWindowID(for: window), ownWindowTitles[windowID] == nil else { continue }
            ownWindowTitles[windowID] = window.title.isEmpty ? AppInfo.name : window.title
        }
        return Snapshot(accessibilityGranted: Permissions.shared.accessibility,
                        runningApps: includingRunningApps ? runningApplications() : [],
                        ownWindowTitles: ownWindowTitles,
                        screenFrames: NSScreen.screens.map(\.frame),
                        displayIDsByUUID: SpaceWindowBridge.displayIDsByUUID())
    }

    /// `scopedToFrontmostPID` is set for a session that shows only the front
    /// app's windows; the cap then spends its slots on that app alone.
    ///
    /// `sourcePID` names the session source. `sourcePrefetch` is that app's
    /// window list when the caller already queued it; otherwise a qualifying
    /// source is read after the window-server metadata, on the same worker
    /// cap. The read never adds an app to the candidate set.
    ///
    /// `windowServerCapture` is a window server list the caller already
    /// started. The source read may overlap its metadata fetch. A walk without
    /// one starts its own.
    static func enumerateSwitcherWindows(groupByApp: Bool,
                                         preservingGroupedWindows: Bool,
                                         snapshot: Snapshot,
                                         windowsOnly: Bool = false,
                                         displayScope: DisplayScope? = nil,
                                         scopedToFrontmostPID: pid_t? = nil,
                                         sourcePID: pid_t? = nil,
                                         sourcePrefetch: WindowEnumeratorAccessibilityPrefetch<AXUIElement>? = nil,
                                         windowServerCapture: WindowServerWindowList? = nil,
                                         resolveSource: (([SwitcherItem]) -> SwitcherItem?)? = nil,
                                         isCancelled: @escaping () -> Bool = { false }) -> WindowList {
        let appRules = SwitcherAppRule.rules(
            storedValue: UserDefaults.standard.dictionary(forKey: DefaultsKey.switcherAppRules))
        let result = listWindows(
            appRules: appRules,
            groupByApp: groupByApp,
            preservingGroupedWindows: preservingGroupedWindows,
            marksHiddenSpaces: true,
            includesFullscreenAcrossSpaces: true,
            snapshot: snapshot,
            windowsOnly: windowsOnly,
            displayScope: displayScope,
            scopedToFrontmostPID: scopedToFrontmostPID,
            sourcePID: sourcePID,
            sourcePrefetch: sourcePrefetch,
            windowServerCapture: windowServerCapture,
            resolveSource: resolveSource,
            isCancelled: isCancelled
        )
        return result
    }

    static func rememberSwitcherWindows(
        snapshot: Snapshot,
        filterPID: pid_t? = nil,
        forFrontAppSession: Bool = false,
        isCancelled: @escaping () -> Bool
    ) -> WindowList {
        listWindows(filterPID: filterPID,
                    maximumCount: .max,
                    windowlessApps: .all,
                    appRules: [:],
                    groupByApp: false,
                    minimizedPlacement: .normal,
                    treatHiddenAppsLikeMinimized: false,
                    showFullscreenWindows: true,
                    preservingGroupedWindows: false,
                    currentSpaceOnly: false,
                    includesFullscreenAcrossSpaces: true,
                    marksHiddenSpaces: true,
                    snapshot: snapshot,
                    remembersWindows: true,
                    forFrontAppSession: forFrontAppSession,
                    isCancelled: isCancelled)
    }

    /// A front-app shortcut reads its own candidates and z-order. Background discovery can
    /// still be catching up with windows the user just opened.
    static func readFrontAppSelection(
        snapshot: Snapshot, frontmostPID: pid_t, displayScope: DisplayScope?, knownWindowIDs: Set<CGWindowID>,
        isRetry: Bool = false, confirmsFocusBehindFront: (CGWindowID, CGWindowID) -> Bool = { _, _ in false },
        isCancelled: @escaping () -> Bool
    ) -> (list: WindowList, focusedWindowID: CGWindowID?, focusStillCurrent: () -> Bool) {
        let empty = (WindowList(items: [], sourceItems: []), nil as CGWindowID?, { false })
        guard !isCancelled() else { return empty }
        let appPID = Self.appPID(forWindowOwner: frontmostPID, runningApps: snapshot.runningApps) ?? frontmostPID
        let tracker = WindowUseTracker.shared
        let observed = tracker.frontAppFocus(for: frontmostPID, appPID: appPID)
        let captured = rememberSwitcherWindows(snapshot: snapshot, filterPID: appPID, forFrontAppSession: true,
                                               isCancelled: isCancelled)
        guard !isCancelled() else { return empty }
        var visible: [SwitcherItem] = []
        var capturedIDs = Set<CGWindowID>()
        var visibleIDs = Set<CGWindowID>()
        for item in captured.items where item.pid == appPID {
            guard let id = item.windowID else { continue }
            capturedIDs.insert(id)
            if item.isOnScreen && !item.isMinimized {
                visibleIDs.insert(id)
                visible.append(item)
            }
        }
        let rejectedIDs = captured.rejectedWindowIDs.subtracting(capturedIDs)
        func nonRejectedID(_ id: CGWindowID?) -> CGWindowID? {
            guard let id, !rejectedIDs.contains(id) else { return nil }
            return id
        }
        let stack = frontAppWindowStack(appPID: appPID, snapshot: snapshot, captured: captured)
        let top = stack.first
        // The candidate capture can predate the new window while AX still names its predecessor.
        if let top, !visibleIDs.contains(top) { return empty }
        let axFocus = snapshot.accessibilityGranted ? WindowActivator.focusedWindowID(for: frontmostPID) : nil
        let ax = nonRejectedID(axFocus)
        let inspectorFocused = axFocus != nil && ax == nil
        let hint = nonRejectedID(observed.windowID)
        let observedDocument = nonRejectedID(observed.latest?.windowID)
        // On an immediate repeat, AX and z-order can be at different stages of our own switch.
        // During a confirmed switch both reporters may still name the
        // predecessor. A third window is evidence of a different change.
        let laggingSwitch = observed.recentSwitch.flatMap { pair -> CGWindowID? in
            guard visibleIDs.contains(pair.windowID), visibleIDs.contains(pair.previousWindowID),
                  ax == pair.previousWindowID || top == pair.previousWindowID else { return nil }
            for case let id? in [ax, top] where id != pair.windowID && id != pair.previousWindowID {
                return nil
            }
            return pair.windowID
        }
        if let top, laggingSwitch == nil, let ax, ax != top {
            guard visibleIDs.contains(ax), knownWindowIDs.isSuperset(of: [ax, top]),
                  hint == nil || hint == ax, confirmsFocusBehindFront(ax, top) else { return empty }
        }
        if let reported = ax ?? observedDocument, !capturedIDs.contains(reported) { return empty }
        if let hint {
            if visibleIDs.contains(hint) {
                if laggingSwitch == nil, axFocus == nil, let top, top != hint { return empty }
            } else if stack.contains(hint) { return empty }
        }
        let reportedSource = laggingSwitch ?? ax ?? top ?? (inspectorFocused ? visible.first?.windowID : hint)
        let source = reportedSource.flatMap { id in visible.first { $0.windowID == id } }
        // A background scan can prune the latest observation before this shortcut starts.
        // Wait for that source to be accounted for instead of trusting an older visible window.
        if observed.windowID == nil, let last = observedDocument, last != reportedSource,
           !((inspectorFocused || visible.isEmpty) && capturedIDs.contains(last)) { return empty }
        guard !isCancelled(), source != nil || visible.isEmpty else { return empty }
        let sourceID = source?.windowID
        var list = SwitcherWindowSelection.select(remembered: captured, scope: .frontmostApp, frontmostPID: appPID,
                                                  focusedWindowID: sourceID, displayScope: displayScope)
        if source == nil || !list.sourceItems.contains(where: { $0.windowID == sourceID }) {
            // A parked or minimized window can remain a destination without becoming an invented source.
            list = WindowList(items: list.items, sourceItems: source.map { [$0] + list.sourceItems } ?? [],
                              activationSnapshot: captured.activationSnapshot)
        }
        let previousCandidates: Set<CGWindowID>
        let predecessor: CGWindowID?
        if let source, let sourceID, !list.items.isEmpty {
            let onDisplay = displayScope.map {
                SwitcherSupport.itemsOnDisplay(list.sourceItems, displayBounds: $0.bounds, targetIndex: $0.targetIndex)
            } ?? list.sourceItems
            let destinations = onDisplay.filter { $0.windowID != nil && $0.windowID != sourceID }
            let defaults = UserDefaults.standard
            let defersMinimized = defaults.string(forKey: DefaultsKey.switcherMinimizedPlacement)
                == WindowSwitchMinimizedPlacement.end.rawValue
            let hiddenAsMinimized = defaults.bool(forKey: DefaultsKey.switcherTreatHiddenAppsLikeMinimized)
            let primary = defersMinimized ? destinations.filter {
                !$0.isMinimizedForPlacement(treatHiddenAppsLikeMinimized: hiddenAsMinimized)
            } : []
            let eligible = primary.isEmpty ? destinations : primary
            previousCandidates = Set(eligible.compactMap(\.windowID))
            predecessor = observed.latest.flatMap { last in
                last.windowID == sourceID || (inspectorFocused && last.windowID == axFocus)
                    ? nonRejectedID(last.previousWindowID) : nil
            }
            // A missing predecessor may appear on the second read. A listed but ineligible one is already ruled out.
            func previousWindow() -> CGWindowID? {
                if let predecessor, previousCandidates.contains(predecessor) || !capturedIDs.contains(predecessor) {
                    return predecessor
                }
                if let prior = observed.observedWindows.first(where: previousCandidates.contains) { return prior }
                guard top == sourceID else { return nil }
                for next in stack.dropFirst() where !visibleIDs.contains(next) || previousCandidates.contains(next) {
                    if knownWindowIDs.contains(sourceID), !knownWindowIDs.contains(next),
                       let known = tracker.windows.first(where: {
                           knownWindowIDs.contains($0) && previousCandidates.contains($0)
                       }) { return known }
                    return next
                }
                return nil
            }
            let previousID = previousWindow()
            if let previousID, let previous = eligible.first(where: { $0.windowID == previousID }) {
                // The ordinary MRU cap may have omitted this previously unknown window.
                if !list.items.contains(where: { $0.id == previous.id }) {
                    list.items.removeLast()
                    list.items.append(previous)
                }
                list.items = SwitcherSupport.orderedForSession(list.items, currentID: previous.id)
                list.items = SwitcherSupport.orderedForSession(list.items, currentID: source.id)
            } else if previousID != nil {
                // With the source confirmed, keep the ordinary session order among surviving destinations.
                guard isRetry, !eligible.isEmpty else { return empty }
            }
        } else {
            previousCandidates = []
            predecessor = nil
        }
        let expectedPrevious = list.items.first { $0.windowID != sourceID }?.windowID
        list.capturedVisibleSpaces = captured.capturedVisibleSpaces
        let focusStillCurrent = {
            // A different app taking focus clears this app's hint (#4393).
            let latest = tracker.frontAppFocus(for: frontmostPID, appPID: appPID)
            guard let change = latest.latest, change.confirmation != observed.latest?.confirmation else { return true }
            let focus = nonRejectedID(change.windowID)
            if let focus, focus != sourceID { return false }
            if let previous = nonRejectedID(change.previousWindowID) {
                if !capturedIDs.contains(previous) {
                    return isRetry && previous == predecessor && change.windowID == observed.latest?.windowID
                }
                if focus == nil {
                    // A different document can take focus before the inspector.
                    guard previous == sourceID else { return false }
                } else if previousCandidates.contains(previous) { return previous == expectedPrevious }
            }
            let latestPrevious = latest.observedWindows.first(where: previousCandidates.contains)
            return latestPrevious == nil || latestPrevious == expectedPrevious
        }
        return (list, sourceID, focusStillCurrent)
    }

    /// Keep the real app's on-screen stack, including a plausible new surface absent from the
    /// candidate capture. A foreign owner's window or an overlay cannot invalidate this request.
    private static func frontAppWindowStack(appPID: pid_t, snapshot: Snapshot, captured: WindowList) -> [CGWindowID] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var known = Set<CGWindowID>()
        var owners = [appPID: true]
        for item in captured.items where item.pid == appPID {
            owners[item.windowOwnerPID] = true
            if let id = item.windowID { known.insert(id) }
        }
        func belongs(_ owner: pid_t) -> Bool {
            if let answer = owners[owner] { return answer }
            let matches = Self.appPID(forWindowOwner: owner, runningApps: snapshot.runningApps) == appPID
            owners[owner] = matches
            return matches
        }
        var stack: [CGWindowID] = []
        for row in rows {
            guard (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue != 0,
                  let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
            if known.contains(id) {
                if belongs(owner) { stack.append(id) }
                continue
            }
            guard !captured.rejectedWindowIDs.contains(id), belongs(owner),
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frameIsSwitchable(rect), !SpaceWindowBridge.isExcludedFromWindowCycle(id) else { continue }
            stack.append(id)
        }
        return stack
    }

    static func listWindowsForCommandBar(snapshot: Snapshot) -> [SwitcherItem] {
        listWindows(appRules: [:], groupByApp: false,
                    preservingGroupedWindows: false, marksHiddenSpaces: false,
                    snapshot: snapshot).items
    }

    private static func listWindows(appRules: [String: SwitcherAppRule],
                                    groupByApp: Bool,
                                    preservingGroupedWindows: Bool,
                                    marksHiddenSpaces: Bool,
                                    includesFullscreenAcrossSpaces: Bool = false,
                                    snapshot: Snapshot,
                                    windowsOnly: Bool = false,
                                    displayScope: DisplayScope? = nil,
                                    scopedToFrontmostPID: pid_t? = nil,
                                    sourcePID: pid_t? = nil,
                                    sourcePrefetch: WindowEnumeratorAccessibilityPrefetch<AXUIElement>? = nil,
                                    windowServerCapture: WindowServerWindowList? = nil,
                                    resolveSource: (([SwitcherItem]) -> SwitcherItem?)? = nil,
                                    isCancelled: @escaping () -> Bool = { false }) -> WindowList {
        let windowlessApps = SwitcherWindowlessApps.mode(
            storedValue: UserDefaults.standard.string(forKey: DefaultsKey.switcherWindowlessApps),
            takeOverSystemShortcuts: UserDefaults.standard.bool(
                forKey: DefaultsKey.switcherTakeOverSystemShortcuts))
        let currentSpaceOnly = UserDefaults.standard.bool(forKey: DefaultsKey.switcherCurrentSpaceOnly)
        let minimizedPlacement = WindowSwitchMinimizedPlacement(
            rawValue: UserDefaults.standard.string(forKey: DefaultsKey.switcherMinimizedPlacement) ?? ""
        ) ?? .normal
        let treatHiddenAppsLikeMinimized = UserDefaults.standard.bool(
            forKey: DefaultsKey.switcherTreatHiddenAppsLikeMinimized)
        let showFullscreenWindows = UserDefaults.standard.object(forKey: DefaultsKey.switcherShowFullscreenWindows) as? Bool ?? true
        let result = listWindows(filterPID: nil,
                                 maximumCount: maximumCount,
                                 windowlessApps: windowlessApps,
                                 appRules: appRules,
                                 groupByApp: groupByApp,
                                 minimizedPlacement: minimizedPlacement,
                                 treatHiddenAppsLikeMinimized: treatHiddenAppsLikeMinimized,
                                 showFullscreenWindows: showFullscreenWindows,
                                 preservingGroupedWindows: preservingGroupedWindows,
                                 currentSpaceOnly: currentSpaceOnly,
                                 includesFullscreenAcrossSpaces: includesFullscreenAcrossSpaces && showFullscreenWindows,
                                 marksHiddenSpaces: marksHiddenSpaces,
                                 snapshot: snapshot,
                                 windowsOnly: windowsOnly,
                                 scopedToFrontmostPID: scopedToFrontmostPID,
                                 displayScope: displayScope,
                                 sourcePID: sourcePID,
                                 sourcePrefetch: sourcePrefetch,
                                 windowServerCapture: windowServerCapture,
                                 resolveSource: resolveSource,
                                 isCancelled: isCancelled)
        return result
    }

    /// Dock Preview has its own scope; Dock click actions keep the default
    /// all-desktop list and never inherit either preview or switcher settings.
    static func listWindowsForDockPreview(for pid: pid_t, maximumCount: Int = 12) -> [SwitcherItem] {
        listWindows(for: pid, maximumCount: maximumCount,
                    currentSpaceOnly: UserDefaults.standard.bool(forKey: DefaultsKey.dockPreviewCurrentSpaceOnly),
                    marksHiddenSpaces: true)
    }

    /// A desktop can change after enumeration, including between pinned refreshes.
    static func dockPreviewMayActivate(_ item: SwitcherItem) -> Bool {
        guard UserDefaults.standard.bool(forKey: DefaultsKey.dockPreviewCurrentSpaceOnly),
              let windowID = item.windowID else { return true }
        return !SpaceWindowBridge.isParkedOnHiddenSpace(windowID)
    }

    static func listWindows(for pid: pid_t, maximumCount: Int = 12,
                            currentSpaceOnly: Bool = false,
                            marksHiddenSpaces: Bool = false) -> [SwitcherItem] {
        listWindows(for: pid, maximumCount: maximumCount,
                    currentSpaceOnly: currentSpaceOnly,
                    marksHiddenSpaces: marksHiddenSpaces,
                    snapshot: snapshot())
    }

    /// The snapshot must be taken on main before a caller moves this walk off-main.
    static func listWindows(for pid: pid_t, maximumCount: Int = 12,
                            currentSpaceOnly: Bool = false,
                            marksHiddenSpaces: Bool = false,
                            snapshot: Snapshot) -> [SwitcherItem] {
        // An entry for the app itself belongs to the switcher alone. A
        // Dock preview is opened by pointing at one app's icon,
        // so a card naming that app says nothing the pointer did not, and
        // picking it would only repeat the Dock click.
        listWindows(filterPID: pid,
                    maximumCount: maximumCount,
                    windowlessApps: .off,
                    appRules: [:],
                    groupByApp: false,
                    minimizedPlacement: .normal,
                    treatHiddenAppsLikeMinimized: false,
                    showFullscreenWindows: true,
                    preservingGroupedWindows: false,
                    currentSpaceOnly: currentSpaceOnly,
                    marksHiddenSpaces: marksHiddenSpaces && !currentSpaceOnly,
                    snapshot: snapshot).items
    }

    private static func listWindows(filterPID: pid_t?,
                                    maximumCount: Int,
                                    windowlessApps: SwitcherWindowlessApps,
                                    appRules: [String: SwitcherAppRule],
                                    groupByApp: Bool,
                                    minimizedPlacement: WindowSwitchMinimizedPlacement,
                                    treatHiddenAppsLikeMinimized: Bool,
                                    showFullscreenWindows: Bool,
                                    preservingGroupedWindows: Bool,
                                    currentSpaceOnly: Bool,
                                    includesFullscreenAcrossSpaces: Bool = false,
                                    marksHiddenSpaces: Bool,
                                    snapshot: Snapshot,
                                    windowsOnly: Bool = false,
                                    scopedToFrontmostPID: pid_t? = nil,
                                    displayScope: DisplayScope? = nil,
                                    sourcePID: pid_t? = nil,
                                    sourcePrefetch: WindowEnumeratorAccessibilityPrefetch<AXUIElement>? = nil,
                                    windowServerCapture: WindowServerWindowList? = nil,
                                    resolveSource: (([SwitcherItem]) -> SwitcherItem?)? = nil,
                                    remembersWindows: Bool = false,
                                    forFrontAppSession: Bool = false,
                                    isCancelled: @escaping () -> Bool = { false }) -> WindowList {
        guard !isCancelled() else {
            return WindowList(items: [], sourceItems: [])
        }
        // A capture started before this walk already fixed its window ids.
        // Use the revision sampled then, so reconcile does not treat that
        // older set as the world at walk time. A walk that starts its own
        // capture still samples immediately before the query.
        let capture: WindowServerWindowList
        let historyRevision: UUID
        if let windowServerCapture {
            capture = windowServerCapture
            historyRevision = windowServerCapture.historyRevision
                ?? WindowUseTracker.shared.historyRevision
        } else {
            historyRevision = WindowUseTracker.shared.historyRevision
            capture = WindowServerWindowList.begin(
                isCancelled: isCancelled,
                historyRevision: historyRevision)
        }
        let ownPid = ProcessInfo.processInfo.processIdentifier
        // The source read, when one was queued, waits for window ids inside
        // its own worker and overlaps this metadata fetch. The batch below
        // still starts only after the metadata and the full candidate set.
        var prefetch = sourcePrefetch
        defer { prefetch?.abandon() }
        guard let raw = capture.take(isCancelled: isCancelled) else {
            return WindowList(items: [], sourceItems: [])
        }
        let windowServerSnapshot = SwitcherWindowServerSnapshot(
            windowInfo: raw, capturesActivationBaseline: sourcePID != nil || remembersWindows)
        let normalLevelWindowIDs = windowServerSnapshot.normalLevelWindowIDs
        let windowOwnerPIDs = windowServerSnapshot.normalLevelOwnerPIDs
        // A front-app confirmation can precede workspace registration of that app's new helper.
        lazy var hostPaths = regularBundlePaths(in: snapshot.runningApps)
        let mergedApps = SwitcherSupport.usableApps(
            snapshot.runningApps,
            windowOwnerPIDs: windowOwnerPIDs,
            pid: \.pid,
            isRegular: \.isRegular,
            isEmbeddedHelper: { app in
                guard forFrontAppSession, let filterPID, let path = app.bundlePath else { return false }
                return SwitcherSupport.embeddedHostPID(helperBundlePath: path, regularBundlePaths: hostPaths) == filterPID
            },
            // Runs off main; NSRunningApplication(processIdentifier:) is thread-safe.
            resolve: { pid in
                guard let app = NSRunningApplication(processIdentifier: pid),
                      !app.isTerminated else { return nil }
                return AppSnapshot(pid: pid,
                                   bundleIdentifier: app.bundleIdentifier,
                                   localizedName: app.localizedName,
                                   activationPolicy: app.activationPolicy,
                                   isHidden: app.isHidden,
                                   bundlePath: app.bundleURL?.path,
                                   executablePath: app.executableURL?.path)
            })
        let apps = walkApps(runningApps: mergedApps,
                             ownPID: ownPid,
                             filterPID: filterPID)
        let runningApps = apps.runningApps
        let regularApps = apps.regularApps
        let embeddedHostPIDs = apps.embeddedHostPIDs
        let compatibilityLayerPids = apps.compatibilityLayerPids
        let hiddenAppPIDs = Set(runningApps.lazy
            .filter { $0.isHidden }
            .map(\.pid))
        let bundleIdentifiers = apps.bundleIdentifiers
        if let earlyRead = prefetch, !apps.accessibilityPIDs.contains(earlyRead.pid) {
            earlyRead.abandon()
            prefetch = nil
        }
        if prefetch == nil,
           let sourcePID,
           apps.accessibilityPIDs.contains(sourcePID),
           snapshot.runningApps.contains(where: { $0.pid == sourcePID && $0.isRegular }) {
            prefetch = beginSourcePrefetch(for: sourcePID,
                                           isRegular: true,
                                           accessibilityGranted: snapshot.accessibilityGranted,
                                           windowServerCapture: capture,
                                           isCancelled: isCancelled)
        }
        // Bring the use history up to date before ordering by it: windows that
        // are gone leave, and any window that appeared without ever taking
        // focus is filed by the window server's front-to-back order.
        let frontToBack: WindowUseTracker.FrontToBack
        if forFrontAppSession {
            // This request samples its live z-order after all the candidates are available.
            frontToBack = .init(windows: [], apps: [])
        } else {
            frontToBack = WindowUseTracker.frontToBack()
            WindowUseTracker.shared.reconcile(
                existingWindows: windowServerSnapshot.windowIDs,
                frontToBack: frontToBack,
                running: Set(runningApps.map(\.pid)), revision: historyRevision)
        }
        guard !isCancelled() else { return WindowList(items: [], sourceItems: []) }
        let accessibilityWindows = accessibilityWindows(
            for: apps.accessibilityPIDs,
            bundleIdentifiers: bundleIdentifiers,
            undescribedSubrolePids: compatibilityLayerPids,
            accessibilityGranted: snapshot.accessibilityGranted,
            normalLevelWindowIDs: normalLevelWindowIDs,
            screenFrames: snapshot.screenFrames,
            isCancelled: isCancelled,
            prefetch: prefetch)
        guard !isCancelled() else { return WindowList(items: [], sourceItems: []) }

        var seen = Set<CGWindowID>()
        var windows: [SwitcherItem] = []
        // Apps whose windows exist but were left out on purpose. They must
        // never look windowless afterwards: handing them an entry of their own
        // would put back exactly what the user asked to hide, and picking it
        // would carry them to the desktop they chose to stay away from.
        var withheldPIDs = Set<pid_t>()

        // Accessibility cannot describe windows parked on a Space that is not
        // visible, so the ghost veto below needs the window server as a second
        // witness. A partial Accessibility list cannot veto a sibling, but a
        // dismissed surface can retain its desktop assignment. Check whether
        // an unmatched window is still ordered in as well as cycle-eligible.
        // Resolved lazily and cached, so fully Accessibility-confirmed lists
        // pay nothing.
        var topology: SpaceWindowBridge.Topology?
        lazy var layout: SpaceWindowBridge.Topology? = {
            topology = SpaceWindowBridge.topology(displayIDsByUUID: snapshot.displayIDsByUUID)
            return topology
        }()
        lazy var visibleSpaces = layout?.visibleSpaces
        lazy var fullscreenSpaces = layout?.fullscreenSpaces
        var memberships: [CGWindowID: [UInt64]] = [:]
        func spaces(of id: CGWindowID) -> [UInt64] {
            if let cached = memberships[id] { return cached }
            let answer = SpaceWindowBridge.spaces(of: id)
            memberships[id] = answer
            return answer
        }
        func isOnHiddenSpace(_ id: CGWindowID) -> Bool {
            guard let visible = visibleSpaces, !visible.isEmpty else { return false }
            return SpaceHopSupport.isParkedOnHiddenSpace(windowSpaces: spaces(of: id), visibleSpaces: visible)
        }
        func isOnFullscreenSpace(_ id: CGWindowID) -> Bool {
            guard let full = fullscreenSpaces, !full.isEmpty else { return false }
            return SpaceHopSupport.isOnFullscreenSpace(windowSpaces: spaces(of: id), fullscreenSpaces: full)
        }
        lazy var hiddenWithApp = SpaceWindowBridge.windowsHiddenWithApp(among: Array(normalLevelWindowIDs))

        // One index for both remote lookups. Keep server order, including
        // duplicate records, and only ask for Spaces for the requested owner.
        lazy var byOwner: [pid_t: [(id: CGWindowID, overlay: Bool)]] = {
            var rows: [pid_t: [(id: CGWindowID, overlay: Bool)]] = [:]
            for row in raw {
                guard let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value else { continue }
                let overlay = row[kCGWindowName as String] as? String == SwitcherSupport.watermarkOverlayTitle
                rows[owner, default: []].append((id, overlay))
            }
            return rows
        }()
        var hiddenSpaceTitles: [pid_t: [CGWindowID: String]] = [:]
        var hiddenSpaceElements: [pid_t: [CGWindowID: AXUIElement]] = [:]
        let hiddenSpaceTitleDeadline = ProcessInfo.processInfo.systemUptime + AXWindowResolver.remoteLookupBudget
        func hiddenSpaceTitle(of windowID: CGWindowID, ownerPID: pid_t) -> String {
            if hiddenSpaceTitles[ownerPID] == nil {
                hiddenSpaceTitles[ownerPID] = [:]
                guard !isCancelled(), ProcessInfo.processInfo.systemUptime < hiddenSpaceTitleDeadline else { return "" }
                let parked = Set(byOwner[ownerPID, default: []].lazy.map(\.id).filter(isOnHiddenSpace))
                let elements = AXWindowResolver
                    .elementsOnHiddenSpace(windowIDs: parked, pid: ownerPID,
                                           budget: hiddenSpaceTitleDeadline - ProcessInfo.processInfo.systemUptime,
                                           isCancelled: isCancelled)
                hiddenSpaceElements[ownerPID] = elements
                var titles: [CGWindowID: String] = [:]
                for (id, element) in elements {
                    guard !isCancelled(), ProcessInfo.processInfo.systemUptime < hiddenSpaceTitleDeadline else { break }
                    guard AXWindowResolver.prepareForRequest(element, deadline: hiddenSpaceTitleDeadline) else { continue }
                    titles[id] = accessibilityTitle(for: element)
                }
                hiddenSpaceTitles[ownerPID] = titles
            }
            return hiddenSpaceTitles[ownerPID]?[windowID] ?? ""
        }
        // The overlay verdict comes from the app's Accessibility list, and that
        // list leaves out the windows on a hidden Space. A watermark parked
        // there passed the hidden-window fallbacks as one more window of the
        // app (issue #4959). Only a surface carrying the overlay's title is
        // looked up, once per app, and its own element is read with the same
        // rule.
        var overlayElements: [pid_t: [CGWindowID: AXUIElement]] = [:]
        var overlayDeadline: TimeInterval?
        var undescribedOverlayIDs = Set<CGWindowID>()
        func isUndescribedOverlay(_ windowID: CGWindowID, ownerPID: pid_t,
                                  appNamedWindowIDs: Set<CGWindowID>) -> Bool {
            // The app's main or focused window is a real window whatever it reads as.
            guard !appNamedWindowIDs.contains(windowID) else { return false }
            let deadline = overlayDeadline
                ?? ProcessInfo.processInfo.systemUptime + AXWindowResolver.remoteLookupBudget
            overlayDeadline = deadline
            var element = hiddenSpaceElements[ownerPID]?[windowID]
            if element == nil {
                if overlayElements[ownerPID] == nil {
                    overlayElements[ownerPID] = [:]
                    // A third of the budget stays with the reads, so a lookup
                    // that ran to its limit can still be acted on.
                    let lookupBudget = deadline - ProcessInfo.processInfo.systemUptime
                        - AXWindowResolver.remoteLookupBudget / 3
                    guard !isCancelled(), lookupBudget > 0 else { return false }
                    let named = Set(byOwner[ownerPID, default: []].lazy.filter(\.overlay).map(\.id))
                    guard !named.isEmpty else { return false }
                    overlayElements[ownerPID] = AXWindowResolver
                        .elementsOnHiddenSpace(windowIDs: named, pid: ownerPID,
                                               budget: lookupBudget,
                                               isCancelled: isCancelled)
                }
                element = overlayElements[ownerPID]?[windowID]
            }
            guard let element, !isCancelled(),
                  AXWindowResolver.prepareForRequest(element, deadline: deadline) else { return false }
            return isWatermarkOverlay(element,
                                      id: windowID,
                                      bundleIdentifier: bundleIdentifiers[ownerPID],
                                      normalLevelWindowIDs: normalLevelWindowIDs,
                                      screenFrames: snapshot.screenFrames,
                                      isCancelled: isCancelled)
        }
        func excludeForSpaceScope(_ windowID: CGWindowID, appPID: pid_t,
                                  isNativeFullscreen: Bool) -> Bool {
            guard currentSpaceOnly, isOnHiddenSpace(windowID) else { return false }
            // Native fullscreen creates a separate Space. The switcher's
            // fullscreen choice keeps those windows reachable across desktops;
            // Dock Preview retains its own strict current-desktop scope.
            if includesFullscreenAcrossSpaces,
               isNativeFullscreen || isOnFullscreenSpace(windowID) { return false }
            withheldPIDs.insert(appPID)
            return true
        }

        // No cap during enumeration: the raw window-server order is not
        // "visible first" (windows parked on other Spaces can come before the
        // frontmost app), so truncating here silently drops whole apps on
        // busy Macs (issue #172). Everything is collected, ordered by the
        // activation MRU, and only then trimmed, so the cap always cuts the
        // least recently used tail.
        func candidate(_ row: [String: Any]) -> SwitcherItem? {
            guard (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value, !seen.contains(id),
                  let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let pid = regularApps[owner] == nil ? embeddedHostPIDs[owner] : owner,
                  filterPID == nil || filterPID == pid,
                  !SwitcherSupport.hidesApp(bundleIdentifier: bundleIdentifiers[pid], appRules: appRules)
            else { return nil }

            let answer = accessibilityWindows[owner]
            let ax = answer?.byID[id]
            guard !excludeForSpaceScope(id, appPID: pid, isNativeFullscreen: ax?.isNativeFullscreen == true)
            else { return nil }

            let hidden = hiddenAppPIDs.contains(pid)
            let screenValue = row[kCGWindowIsOnscreen as String]
            let onScreen = (screenValue as? NSNumber)?.boolValue ?? (screenValue as? Bool) ?? false
            let withApp = hidden && SwitcherSupport.isConfirmedHiddenAppWindow(
                appIsHidden: hidden, windowSpaces: spaces(of: id), isHiddenWithApp: hiddenWithApp?.contains(id))
            let parked = isOnHiddenSpace(id)
            let witness = answer?.witness(for: id)
            // A hidden app can retain closed windows (#807). Check its tags before admission.
            func unmatched() -> Bool {
                SwitcherSupport.keepsUnmatchedWindow(
                    isOnHiddenSpace: parked, isConfirmedHiddenAppWindow: withApp,
                    isExcludedFromWindowCycle: SpaceWindowBridge.isExcludedFromWindowCycle(id),
                    isOrderedIn: parked && !withApp ? SpaceWindowBridge.isWindowOrderedIn(id) : nil,
                    allowsUnverifiedHiddenSpace: answer?.ordered.isEmpty == true || isOnFullscreenSpace(id))
            }
            guard SwitcherSupport.keepsSurface(
                witness: witness, keepsUnmatched: unmatched,
                isExcludedFromWindowCycle: { SpaceWindowBridge.isExcludedFromWindowCycle(id) },
                isLeftover: {
                    SwitcherSupport.unwitnessedSurfaceIsLeftover(
                        isOnScreen: onScreen, canResolveSpaces: SpaceWindowBridge.canResolveSpaces,
                        windowSpacesCount: spaces(of: id).count)
                }) else { return nil }

            func coordinate(_ key: String) -> Double { (bounds[key] as? NSNumber)?.doubleValue ?? 0 }
            let rect = CGRect(x: coordinate("X"), y: coordinate("Y"),
                              width: coordinate("Width"), height: coordinate("Height"))
            let minimized = ax?.isMinimized == true
            let full = ax?.isFullscreen == true || (ax == nil && isOnFullscreenSpace(id))
                || frameLooksFullscreen(rect, screenFrames: snapshot.screenFrames)
            guard let frame = switchableFrame(rect, fallback: ax?.frame, isMinimized: minimized) else { return nil }
            if (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 0 && !minimized && !withApp {
                return nil
            }

            let title: String
            let name: String
            if owner == ownPid {
                guard let own = snapshot.ownWindowTitles[id] else { return nil }
                title = own
                name = AppInfo.name
            } else {
                guard let app = regularApps[pid] else { return nil }
                name = app
                let server = row[kCGWindowName as String] as? String ?? ""
                let needsTitle = SwitcherSupport.looksUpHiddenSpaceTitle(
                    windowServerTitle: server, isDescribedByAccessibility: ax != nil,
                    accessibilityGranted: snapshot.accessibilityGranted, isOnHiddenSpace: parked)
                if needsTitle && !apps.prohibitedHelperPIDs.contains(owner) {
                    title = hiddenSpaceTitle(of: id, ownerPID: owner)
                } else {
                    title = server.isEmpty ? ax?.title ?? "" : server
                }
            }
            guard onScreen || !title.isEmpty || ax != nil || parked || withApp else { return nil }
            if witness == .rejected, title == SwitcherSupport.watermarkOverlayTitle,
               SwitcherSupport.isFeishuOrLark(bundleIdentifiers[owner]),
               isUndescribedOverlay(id, ownerPID: owner, appNamedWindowIDs: answer?.appNamedWindowIDs ?? []) {
                undescribedOverlayIDs.insert(id)
            }
            seen.insert(id)
            return .window(id: id, title: title, appName: name, pid: pid, windowOwnerPID: owner,
                           isOnScreen: onScreen, isAppHidden: hidden, isMinimized: minimized,
                           isFullscreen: full, frame: frame)
        }
        windows = raw.compactMap(candidate)

        appendAccessibilityOnlyWindows(to: &windows,
                                       snapshots: accessibilityWindows,
                                       regularApps: regularApps,
                                       embeddedHostPIDs: embeddedHostPIDs,
                                       hiddenAppPIDs: hiddenAppPIDs,
                                       seen: &seen,
                                       filterPID: filterPID,
                                       excludeWindow: { windowID, appPID, isNativeFullscreen in
                                           if SwitcherSupport.hidesApp(
                                               bundleIdentifier: bundleIdentifiers[appPID],
                                               appRules: appRules) { return true }
                                           return excludeForSpaceScope(windowID, appPID: appPID,
                                                                       isNativeFullscreen: isNativeFullscreen)
                                       })
        // As in the Accessibility list, an overlay leaves only when its app
        // keeps another window: a lone surface stays selectable.
        if !undescribedOverlayIDs.isEmpty {
            let appsWithAnotherWindow = Set(windows.compactMap { item -> pid_t? in
                guard let id = item.windowID, !undescribedOverlayIDs.contains(id) else { return nil }
                return item.pid
            })
            windows.removeAll { item in
                guard let id = item.windowID, undescribedOverlayIDs.contains(id) else { return false }
                return appsWithAnotherWindow.contains(item.pid)
            }
        }
        appendWindowlessApps(to: &windows,
                             mode: windowlessApps,
                             runningApps: runningApps,
                             regularApps: regularApps,
                             accessibilityWindows: accessibilityWindows,
                             ownPID: pid_t(ownPid),
                             withheldPIDs: withheldPIDs,
                             appRules: appRules)
        var list = selectWindows(
            windows,
            maximumCount: maximumCount,
            windowlessApps: windowlessApps,
            groupByApp: groupByApp,
            minimizedPlacement: minimizedPlacement,
            treatHiddenAppsLikeMinimized: treatHiddenAppsLikeMinimized,
            showFullscreenWindows: showFullscreenWindows,
            preservingGroupedWindows: preservingGroupedWindows,
            currentSpaceOnly: currentSpaceOnly,
            windowsOnly: windowsOnly,
            scopedToFrontmostPID: scopedToFrontmostPID,
            displayScope: displayScope,
            frontToBack: frontToBack,
            isOnHiddenSpace: isOnHiddenSpace,
            resolveSource: resolveSource,
            isCancelled: isCancelled)
        // Space lookups are comparatively expensive. Resolve badges only for
        // the entries whose apps survived grouping and the visible cap.
        if marksHiddenSpaces {
            list.items = list.items.map { window in
                guard let windowID = window.windowID else { return window }
                return window.withHiddenSpaceState(isOnHiddenSpace(windowID))
            }
        }
        list.activationSnapshot = sourcePID != nil || remembersWindows ? windowServerSnapshot : nil
        if forFrontAppSession {
            for answer in accessibilityWindows.values { list.rejectedWindowIDs.formUnion(answer.rejectedWindowIDs) }
        }
        if remembersWindows {
            list.bundleIdentifiers = bundleIdentifiers
            list.observedWindowIDs = normalLevelWindowIDs
            for item in list.items {
                guard let id = item.windowID, let answer = accessibilityWindows[item.windowOwnerPID] else { continue }
                if id == answer.focusedWindowID {
                    list.focusedWindowIDsByOwner[item.windowOwnerPID] = id
                }
                if let element = answer.byID[id]?.element {
                    list.accessibilityElements[id] = element
                }
            }
            list.nativeFullscreenWindowIDs = Set(list.items.compactMap { item in
                guard let id = item.windowID,
                      accessibilityWindows[item.windowOwnerPID]?.byID[id]?.isNativeFullscreen == true
                        || isOnFullscreenSpace(id) else { return nil }
                return id
            })
        }
        if forFrontAppSession { list.capturedVisibleSpaces = topology?.visibleSpaces }
        return list
    }

    static func selectWindows(
        _ windows: [SwitcherItem],
        maximumCount: Int,
        windowlessApps: SwitcherWindowlessApps,
        groupByApp: Bool,
        minimizedPlacement: WindowSwitchMinimizedPlacement,
        treatHiddenAppsLikeMinimized: Bool,
        showFullscreenWindows: Bool,
        preservingGroupedWindows: Bool,
        currentSpaceOnly: Bool,
        windowsOnly: Bool,
        scopedToFrontmostPID: pid_t?,
        displayScope: DisplayScope?,
        frontToBack: WindowUseTracker.FrontToBack,
        isOnHiddenSpace: (CGWindowID) -> Bool,
        resolveSource: (([SwitcherItem]) -> SwitcherItem?)?,
        isCancelled: () -> Bool = { false }
    ) -> WindowList {
        let affectedByMinimizedPlacement = { (item: SwitcherItem) in
            item.isMinimizedForPlacement(treatHiddenAppsLikeMinimized: treatHiddenAppsLikeMinimized)
        }
        let filtered = windows.filter { item in
            // Remove app-only entries before the visible cap: otherwise they
            // reserve slots that an all-windows session can never display.
            if windowsOnly, item.isAppEntry { return false }
            if !showFullscreenWindows, item.isFullscreen { return false }
            if minimizedPlacement == .hidden, affectedByMinimizedPlacement(item) { return false }
            return true
        }
        let sourceItems = displayScope.map { _ in orderByUse(filtered, frontToBack: frontToBack) }
        let scoped = displayScope.map {
            SwitcherSupport.itemsOnDisplay(filtered, displayBounds: $0.bounds, targetIndex: $0.targetIndex)
        } ?? filtered
        func groupedByApp(_ items: [SwitcherItem]) -> [SwitcherItem] {
            SwitcherSupport.groupWindowsByApp(items, isOnHiddenSpace: { item in
                guard currentSpaceOnly, let windowID = item.windowID else { return false }
                return isOnHiddenSpace(windowID)
            })
        }
        // Split once, then derive the representatives and their backing
        // rows from the same ordering. A later history update cannot cause
        // a group's expansion to disagree with its representative.
        var primary: [SwitcherItem] = []
        var deferred: [SwitcherItem] = []
        for item in scoped {
            if minimizedPlacement == .end && affectedByMinimizedPlacement(item) { deferred.append(item) }
            else { primary.append(item) }
        }
        let orderedPrimary = orderByUse(primary, frontToBack: frontToBack)
        let orderedDeferred = minimizedPlacement == .end ? orderByUse(deferred, frontToBack: frontToBack) : []
        let backingOrdered = groupByApp && preservingGroupedWindows ? orderedPrimary + orderedDeferred : []
        var ordered = groupByApp ? groupedByApp(orderedPrimary) : orderedPrimary
        if minimizedPlacement == .end {
            ordered += groupByApp ? groupedByApp(orderedDeferred) : orderedDeferred
        }
        let sourceCandidates = sourceItems ?? (backingOrdered.isEmpty ? ordered
            : SwitcherSupport.expandGroupedWindows(orderedWindows: backingOrdered, representatives: ordered))
        guard !isCancelled() else { return WindowList(items: [], sourceItems: []) }
        let source = ordered.isEmpty ? nil : resolveSource?(sourceCandidates)
        guard !isCancelled() else { return WindowList(items: [], sourceItems: []) }
        ordered = SwitcherSupport.orderedForSession(ordered, currentID: source?.id)
        var result = ordered
        if ordered.count > maximumCount {
            // One entry per app first, then the remaining slots: an app with
            // many windows must never push another app off the list entirely
            // (issue #172). A session scoped to the front app caps that app's
            // own windows instead.
            result = SwitcherSupport
                .visibleSelectionIndices(items: ordered, limit: maximumCount,
                                         frontmostPID: scopedToFrontmostPID)
                .map { ordered[$0] }
            // Asking for the desktop app alone names one entry, so that entry must
            // not vanish just because the list happens to be full. Asking for every
            // windowless app is a bulk choice instead, and there the cap keeps
            // cutting the least recently used tail exactly as it does for windows.
            if windowlessApps == .finder,
               !result.contains(where: { $0.windowID == nil }),
               let desktopEntry = ordered.first(where: { $0.windowID == nil }) {
                result.append(desktopEntry)
            }
        }
        if groupByApp, preservingGroupedWindows {
            result = SwitcherSupport.expandGroupedWindows(
                orderedWindows: backingOrdered,
                representatives: result)
        }
        return WindowList(items: result, sourceItems: sourceCandidates)
    }

    /// WindowServer can keep stale, titled surfaces around after some apps close
    /// tabs or windows. Cross-checking against Accessibility removes those ghosts
    /// while preserving minimized windows and windows on other Spaces. When the
    /// owner cannot answer Accessibility at all (busy or terminating), surfaces
    /// that are off screen and belong to no Space are leftovers by the same
    /// definition instead of trusted blindly (issue #807).
    private struct AccessibilityWindowSnapshot {
        let title: String
        let frame: CGRect?
        let isMinimized: Bool
        let isFullscreen: Bool
        /// Desktop scope needs native fullscreen state, not the frame heuristic.
        let isNativeFullscreen: Bool
        var element: AXUIElement? = nil
    }

    private struct AccessibilityWindowSnapshotList {
        let ordered: [(id: CGWindowID, snapshot: AccessibilityWindowSnapshot)]
        let byID: [CGWindowID: AccessibilityWindowSnapshot]
        var focusedWindowID: CGWindowID? = nil
        /// Nonstandard windows whose AX role, subrole and WindowServer ID
        /// were available when they were classified as ineligible.
        var rejectedWindowIDs: Set<CGWindowID> = []
        var overlayWindowIDs: Set<CGWindowID> = []
        /// The app's main and focused window, read only for the apps that
        /// have a watermark overlay. Neither window is ever that overlay.
        var appNamedWindowIDs: Set<CGWindowID> = []
        /// Windows the app listed but never described because their reads
        /// timed out. The app's answer cannot vouch for these either way.
        var unansweredIDs: Set<CGWindowID> = []
        /// Set when a timed-out window has no window server id, so every
        /// surface of the app counts as timed out.
        var everyWindowUnanswered = false

        func witness(for id: CGWindowID) -> SwitcherSupport.AccessibilityWitness {
            SwitcherSupport.accessibilityWitness(isDescribed: byID[id] != nil,
                                                isUnanswered: everyWindowUnanswered || unansweredIDs.contains(id),
                                                isOverlay: overlayWindowIDs.contains(id))
        }
    }

    /// One remote read supplies both the visibility decision and the snapshot.
    /// Reading these separately cost ten attribute round trips per ordinary
    /// window, and repeated timeouts kept the panel behind busy apps (#2348).
    private struct AccessibilityWindowAttributes {
        enum Attribute: Int, CaseIterable {
            case role, subrole, fullscreen, minimized, position, size, title
            case main, closeButton, minimizeButton, zoomButton

            var name: String {
                switch self {
                case .role: return kAXRoleAttribute as String
                case .subrole: return kAXSubroleAttribute as String
                case .fullscreen: return "AXFullScreen"
                case .minimized: return kAXMinimizedAttribute as String
                case .position: return kAXPositionAttribute as String
                case .size: return kAXSizeAttribute as String
                case .title: return kAXTitleAttribute as String
                case .main: return kAXMainAttribute as String
                case .closeButton: return kAXCloseButtonAttribute as String
                case .minimizeButton: return kAXMinimizeButtonAttribute as String
                case .zoomButton: return kAXZoomButtonAttribute as String
                }
            }
        }

        let values: [Any]
        let result: AXError

        let readsWatermarkControls: Bool

        init(_ window: AXUIElement, readsWatermarkControls: Bool) {
            self.readsWatermarkControls = readsWatermarkControls
            let fields = Attribute.allCases
            let requested = readsWatermarkControls ? fields[...] : fields[..<Attribute.main.rawValue]
            var values: CFArray?
            // Keep supported values even when an optional attribute (commonly
            // AXFullScreen) is absent. StopOnError would discard those values.
            result = AXUIElementCopyMultipleAttributeValues(
                window, requested.map(\.name) as CFArray, [], &values)
            self.values = values as? [Any] ?? []
        }

        func error(for attribute: Attribute) -> AXError {
            guard result == .success else { return result }
            let index = attribute.rawValue
            guard values.indices.contains(index) else { return .noValue }

            let entry = values[index] as CFTypeRef
            switch CFGetTypeID(entry) {
            case CFNullGetTypeID():
                return .noValue
            case AXValueGetTypeID():
                let payload = entry as! AXValue
                guard AXValueGetType(payload) == .axError else { return .success }
                var failure = AXError.failure
                AXValueGetValue(payload, .axError, &failure)
                return failure
            default:
                return .success
            }
        }

        func value(_ attribute: Attribute) -> Any? {
            guard error(for: attribute) == .success else { return nil }
            return values[attribute.rawValue]
        }

        func string(_ attribute: Attribute) -> String? {
            value(attribute) as? String
        }

        func bool(_ attribute: Attribute) -> Bool {
            value(attribute) as? Bool ?? false
        }

        var frame: CGRect? {
            guard let positionValue = value(.position), let sizeValue = value(.size),
                  CFGetTypeID(positionValue as CFTypeRef) == AXValueGetTypeID(),
                  CFGetTypeID(sizeValue as CFTypeRef) == AXValueGetTypeID()
            else { return nil }
            var position = CGPoint.zero
            var size = CGSize.zero
            guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
                  AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
            else { return nil }
            return CGRect(origin: position, size: size)
        }

        var isNativeFullscreen: Bool {
            bool(.fullscreen) || string(.subrole) == "AXFullScreenWindow"
        }

        /// Feishu names its watermark even when it covers only the work area.
        /// A title or control that timed out cannot confirm an overlay.
        func watermarkReading(for id: CGWindowID) -> WindowReading {
            let missingTitle = SwitcherSupport.isUnansweredAccessibilityRead(error(for: .title))
            if !missingTitle && string(.title) != SwitcherSupport.watermarkOverlayTitle { return .userFacing }
            if bool(.main) { return .userFacing }
            var uncertain = missingTitle || SwitcherSupport.isUnansweredAccessibilityRead(error(for: .main))
            var noControls = true
            for field in [Attribute.closeButton, .minimizeButton, .zoomButton] {
                let status = error(for: field)
                if status == .success { return .userFacing }
                if SwitcherSupport.isUnansweredAccessibilityRead(status) { uncertain = true }
                if status != .noValue && status != .attributeUnsupported { noControls = false }
            }
            if uncertain { return .unanswered }
            guard noControls, value(.main) as? Bool == false else { return .userFacing }
            return .overlayCandidate(id)
        }
    }

    /// How Accessibility judged one window of an app.
    private enum WindowReading: Equatable {
        case userFacing
        /// The sibling, main and focused window checks still have to confirm it.
        case overlayCandidate(CGWindowID)
        case notUserFacing
        case unanswered
    }

    private static func accessibilityWindows(for pids: Set<pid_t>,
                                             bundleIdentifiers: [pid_t: String] = [:],
                                             undescribedSubrolePids: Set<pid_t> = [],
                                             accessibilityGranted: Bool,
                                             normalLevelWindowIDs: Set<CGWindowID>,
                                             screenFrames: [CGRect],
                                             isCancelled: @escaping () -> Bool = { false },
                                             /// The early read one app brought to this batch. Only
                                             /// the app it belongs to uses it; every other
                                             /// app is asked as it always was.
                                             prefetch: WindowEnumeratorAccessibilityPrefetch<AXUIElement>? = nil) -> [pid_t: AccessibilityWindowSnapshotList] {
        defer { prefetch?.abandon() }
        guard accessibilityGranted, !isCancelled(), !pids.isEmpty else { return [:] }

        let batch = AccessibilityBatch(count: pids.count)
        var tasks: [BlockOperation] = []
        for pid in pids.sorted() {
            let task = BlockOperation()
            task.addExecutionBlock { [weak task] in
                guard let task, !task.isCancelled else { return }
                // Only the matching worker waits for the speculative read.
                let early = prefetch?.pid == pid ? prefetch?.answer() : nil
                let answer = accessibilityWindows(
                    for: pid, bundleIdentifier: bundleIdentifiers[pid],
                    acceptsUndescribedSubroles: undescribedSubrolePids.contains(pid),
                    normalLevelWindowIDs: normalLevelWindowIDs, screenFrames: screenFrames,
                    isCancelled: { task.isCancelled || isCancelled() }, prefetchedQuery: early)
                batch.complete(pid, with: answer)
            }
            tasks.append(task)
            accessibilityQueryQueue.addOperation(task)
        }
        if let early = prefetch?.operation { tasks.append(early) }
        let deadline = Date(timeIntervalSinceNow: accessibilityBatchBudget)
        let (answers, finished) = batch.collect(until: deadline, cancelled: isCancelled)
        if !finished { tasks.forEach { $0.cancel() } }
        return answers
    }

    /// Publish each answer and its completion together. Timed-out workers
    /// can finish later without changing the value returned to the walk.
    private final class AccessibilityBatch {
        private let condition = NSCondition()
        private var outstanding: Int
        private var replies: [pid_t: AccessibilityWindowSnapshotList] = [:]

        init(count: Int) { outstanding = count }

        func complete(_ pid: pid_t, with answer: AccessibilityWindowSnapshotList?) {
            condition.lock()
            defer { condition.unlock() }
            replies[pid] = answer
            outstanding -= 1
            if outstanding == 0 { condition.signal() }
        }

        func collect(until deadline: Date, cancelled: () -> Bool) -> ([pid_t: AccessibilityWindowSnapshotList], Bool) {
            condition.lock()
            defer { condition.unlock() }
            while outstanding != 0 && !cancelled() {
                let wake = min(Date(timeIntervalSinceNow: 0.01), deadline)
                if !condition.wait(until: wake) && wake == deadline { break }
            }
            return (replies, outstanding == 0)
        }
    }

    private static func accessibilityWindows(for pid: pid_t,
                                             bundleIdentifier: String? = nil,
                                             acceptsUndescribedSubroles: Bool = false,
                                             normalLevelWindowIDs: Set<CGWindowID>,
                                             screenFrames: [CGRect],
                                             isCancelled: () -> Bool,
                                             /// The early read's answer for this app, when one
                                             /// was made before the batch. The app is not asked
                                             /// again then, and the per window reading below
                                             /// runs exactly as it always did, with the window
                                             /// server's own answers.
                                             prefetchedQuery: WindowEnumeratorAccessibilityPrefetch<AXUIElement>.Query? = nil) -> AccessibilityWindowSnapshotList? {
        guard !isCancelled() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // An app that is not servicing its run loop would hold every AX call
        // for the default timeout. The Switcher's serial session queue
        // must stay available for later shortcuts. The five synchronous
        // listWindows(for:) Dock and switcher callers run on main, where a long
        // wait also stalls the event taps (issue #189).
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        // A switchable element may still lack a WindowServer identifier.
        // Keep that evidence separately from the records we can publish.
        var foundDocument = false
        let windowsResult: AXError
        let axWindowList: [AXUIElement]?
        if let prefetchedQuery {
            // The early read already asked this app, and its answer is used
            // as it came. The per window reading below still runs with the
            // window server's own answers, so nothing about which windows
            // count changes.
            windowsResult = prefetchedQuery.error
            axWindowList = prefetchedQuery.windows
        } else {
            var value: CFTypeRef?
            windowsResult = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
            axWindowList = windowsResult == .success ? value as? [AXUIElement] : nil
        }
        guard !isCancelled() else { return nil }
        // Not responding: skip the remaining calls, each would block again.
        guard windowsResult != .cannotComplete else { return nil }
        var unansweredWindows: [AXUIElement] = []
        var readWindows: [AXUIElement] = []
        var byID: [CGWindowID: AccessibilityWindowSnapshot] = [:]
        var ordered: [(id: CGWindowID, snapshot: AccessibilityWindowSnapshot)] = []
        var rejectedWindowIDs = Set<CGWindowID>()
        let readsWatermarkControls = SwitcherSupport.isFeishuOrLark(bundleIdentifier)
        var overlayCandidates: [(window: AXUIElement,
                                 id: CGWindowID,
                                 attributes: AccessibilityWindowAttributes)] = []
        func record(_ window: AXUIElement,
                    _ attributes: AccessibilityWindowAttributes,
                    id: CGWindowID) {
            let frame = attributes.frame
            let isNativeFullscreen = attributes.isNativeFullscreen
            var snapshot = AccessibilityWindowSnapshot(
                title: attributes.string(.title) ?? "",
                frame: frame,
                isMinimized: attributes.bool(.minimized),
                isFullscreen: isNativeFullscreen || frameLooksFullscreen(frame, screenFrames: screenFrames),
                isNativeFullscreen: isNativeFullscreen)
            snapshot.element = window
            byID[id] = snapshot
            ordered.append((id, snapshot))
        }
        func inspect(_ window: AXUIElement) {
            guard !contains(window, in: readWindows) else { return }
            readWindows.append(window)
            AXUIElementSetMessagingTimeout(window, 0.35)
            let attributes = AccessibilityWindowAttributes(window, readsWatermarkControls: readsWatermarkControls)
            switch userFacingReading(
                of: window, attributes: attributes, bundleIdentifier: bundleIdentifier,
                acceptsUndescribedSubroles: acceptsUndescribedSubroles,
                normalLevelWindowIDs: normalLevelWindowIDs, screenFrames: screenFrames,
                rejectedWindowIDs: &rejectedWindowIDs, isCancelled: isCancelled) {
            case .unanswered:
                unansweredWindows.append(window)
            case .overlayCandidate(let id):
                overlayCandidates.append((window, id, attributes))
            case .userFacing:
                foundDocument = true
                if !isCancelled(), let id = AXWindowResolver.windowID(for: window) {
                    record(window, attributes, id: id)
                }
            case .notUserFacing:
                break
            }
        }
        if windowsResult == .success {
            for window in axWindowList ?? [] {
                guard !isCancelled() else { return nil }
                inspect(window)
            }
        }
        var focusedWindow: AXUIElement?
        var appNamedWindows: [AXUIElement] = []
        for key in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            guard !isCancelled() else { return nil }
            guard let window = accessibilityWindowAttribute(app, key as String) else { continue }
            guard !isCancelled() else { return nil }
            appendUnique(window, to: &appNamedWindows)
            if key as String == kAXFocusedWindowAttribute as String { focusedWindow = window }
            inspect(window)
        }
        let hasSwitchableSibling = !ordered.isEmpty
        var overlayWindowIDs = Set<CGWindowID>()
        for candidate in overlayCandidates {
            guard !isCancelled() else { return nil }
            if hasSwitchableSibling && !contains(candidate.window, in: appNamedWindows) {
                overlayWindowIDs.insert(candidate.id)
            } else {
                record(candidate.window, candidate.attributes, id: candidate.id)
                foundDocument = true
            }
        }

        guard !isCancelled() else { return nil }
        // The overlay resolution above can record a candidate, so the focus
        // lookup runs after it. A restored lone player keeps its focused id.
        var focusedWindowID: CGWindowID?
        if let focusedWindow {
            focusedWindowID = ordered.first { entry in
                entry.snapshot.element.map { CFEqual($0, focusedWindow) } == true
            }?.id
        }
        let unansweredIDs = Set(unansweredWindows.compactMap(AXWindowResolver.windowID(for:)))
        var answer = AccessibilityWindowSnapshotList(ordered: ordered, byID: byID,
                                                     focusedWindowID: focusedWindowID,
                                                     rejectedWindowIDs: rejectedWindowIDs.union(overlayWindowIDs),
                                                     overlayWindowIDs: overlayWindowIDs,
                                                     unansweredIDs: unansweredIDs)
        // The walk judges the overlay of a window this list left out, and it
        // needs the same exception for the app's main and focused window.
        if readsWatermarkControls {
            answer.appNamedWindowIDs = Set(appNamedWindows.compactMap(AXWindowResolver.windowID(for:)))
        }
        // An app that answers with zero user-facing windows normally vetoes
        // its CG surfaces as stale ghosts. Windows that timed out escape that
        // veto one by one, and the rest keep it.
        if !foundDocument {
            switch SwitcherSupport.emptyAccessibilityAnswer(
                acceptsUndescribedSubroles: acceptsUndescribedSubroles,
                unansweredWindowCount: unansweredWindows.count,
                resolvedUnansweredIDCount: unansweredIDs.count) {
            case .perWindow:
                return answer
            case .everyWindowUnanswered:
                answer.everyWindowUnanswered = true
                return answer
            case .noAnswer:
                return nil
            }
        }
        // If an app reports AX windows but none resolve to WindowServer ids,
        // keep the old behavior instead of hiding a real window for that app.
        if !ordered.isEmpty {
            // A described sibling cannot identify a different window whose
            // timed-out read also failed to resolve its WindowServer id.
            answer.everyWindowUnanswered = unansweredIDs.count != unansweredWindows.count
            return answer
        }
        return nil
    }

    private static func appendAccessibilityOnlyWindows(to windows: inout [SwitcherItem],
                                                       snapshots: [pid_t: AccessibilityWindowSnapshotList],
                                                       regularApps: [pid_t: String],
                                                       embeddedHostPIDs: [pid_t: pid_t],
                                                       hiddenAppPIDs: Set<pid_t>,
                                                       seen: inout Set<CGWindowID>,
                                                       filterPID: pid_t?,
                                                       excludeWindow: (CGWindowID, pid_t, Bool) -> Bool = { _, _, _ in false }) {
        let tracker = WindowUseTracker.shared
        let own = ProcessInfo.processInfo.processIdentifier
        var candidates: [(owner: pid_t, host: pid_t)] = []
        for owner in snapshots.keys where owner != own {
            let identity = regularApps[owner] == nil ? embeddedHostPIDs[owner] : owner
            guard let identity, regularApps[identity] != nil, filterPID == nil || filterPID == identity else { continue }
            candidates.append((owner, embeddedHostPIDs[owner] ?? owner))
        }
        candidates.sort { (tracker.rank(of: $0.host), $0.owner) < (tracker.rank(of: $1.host), $1.owner) }
        for (owner, host) in candidates {
            guard let name = regularApps[host], let answer = snapshots[owner] else { continue }
            for (id, window) in answer.ordered {
                guard !seen.contains(id), !excludeWindow(id, host, window.isNativeFullscreen),
                      let frame = switchableFrame(window.frame, fallback: nil, isMinimized: window.isMinimized)
                else { continue }
                seen.insert(id)
                windows.append(.window(id: id, title: window.title, appName: name, pid: host, windowOwnerPID: owner,
                                       isOnScreen: false, isAppHidden: hiddenAppPIDs.contains(host),
                                       isMinimized: window.isMinimized, isFullscreen: window.isFullscreen, frame: frame))
            }
        }
    }

    private static func accessibilityTitle(for window: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else {
            return ""
        }
        return value as? String ?? ""
    }

    private static func frameIsSwitchable(_ frame: CGRect) -> Bool {
        frame.width >= minimumSize.width && frame.height >= minimumSize.height
    }

    private static func switchableFrame(_ frame: CGRect?,
                                        fallback: CGRect?,
                                        isMinimized: Bool) -> CGRect? {
        if let frame, frameIsSwitchable(frame) { return frame }
        if let fallback, frameIsSwitchable(fallback) { return fallback }
        guard isMinimized else { return nil }
        return CGRect(origin: .zero, size: minimumSize)
    }

    private static func frameLooksFullscreen(_ frame: CGRect?,
                                             screenFrames: [CGRect]) -> Bool {
        guard let frame else { return false }
        return screenFrames.contains { screenFrame in
            abs(frame.width - screenFrame.width) <= 2
                && abs(frame.height - screenFrame.height) <= 2
        }
    }

    private static func userFacingReading(of window: AXUIElement,
                                          attributes: AccessibilityWindowAttributes,
                                          bundleIdentifier: String? = nil,
                                          acceptsUndescribedSubroles: Bool = false,
                                          normalLevelWindowIDs: Set<CGWindowID>,
                                          screenFrames: [CGRect],
                                          rejectedWindowIDs: inout Set<CGWindowID>,
                                          isCancelled: () -> Bool) -> WindowReading {
        guard !isCancelled() else { return .notUserFacing }
        if attributes.isNativeFullscreen { return .userFacing }
        let rawRole = attributes.string(.role)
        let document = SwitcherSupport.describesWindow(role: rawRole, bundleIdentifier: bundleIdentifier)
        if document && attributes.bool(.minimized) { return .userFacing }

        func missing(_ field: AccessibilityWindowAttributes.Attribute) -> Bool {
            SwitcherSupport.isUnansweredAccessibilityRead(attributes.error(for: field))
        }
        guard !missing(.subrole) else { return .unanswered }
        let subrole = attributes.string(.subrole)
        switch subrole {
        case "AXStandardWindow", "AXFullScreenWindow": return .userFacing
        case let value? where SwitcherSupport.isSupportedMediaFloatingWindow(
            bundleIdentifier: bundleIdentifier, subrole: value): return .userFacing
        default: break
        }
        guard !missing(.role) else { return .unanswered }
        guard let subrole else { return document ? .userFacing : .notUserFacing }

        let role = document ? kAXWindowRole as String : rawRole
        let playback = subrole == "AXUnknown" || subrole == "AXFloatingWindow"
        let full = playback && frameLooksFullscreen(attributes.frame, screenFrames: screenFrames)
        let id = role == (kAXWindowRole as String) ? AXWindowResolver.windowID(for: window) : nil
        let normal = (subrole == "AXUnknown" || subrole == "AXDialog")
            && id.map(normalLevelWindowIDs.contains) == true
        let excluded = id.map(SpaceWindowBridge.isExcludedFromWindowCycle) ?? false
        // A hidden app's document may be described as a dialog (#2279).
        // Only normal-level dialogs justify the extra button query.
        let minimizable = normal && subrole == "AXDialog" && !isCancelled() && hasWorkingMinimizeButton(window)
        if normal && subrole == "AXUnknown" && attributes.readsWatermarkControls,
           !excluded, !acceptsUndescribedSubroles, let id {
            return attributes.watermarkReading(for: id)
        }
        let accepted = SwitcherSupport.isSwitchableNonstandardWindow(
            role: role, subrole: subrole, fillsScreen: full, hasNormalWindowLevel: normal,
            acceptsUndescribedSubroles: acceptsUndescribedSubroles, canMinimize: minimizable,
            isExcludedFromWindowCycle: excluded)
        if !accepted, let id { rejectedWindowIDs.insert(id) }
        return accepted ? .userFacing : .notUserFacing
    }

    /// Whether a window the app's list left out is its watermark overlay.
    /// An app lists only the windows on a visible desktop, so the overlay of a
    /// window parked on another one never reaches the verdict in that list.
    /// The window's own element answers the same attributes, and the same
    /// rule reads them. A read that timed out confirms nothing (issue #4959).
    private static func isWatermarkOverlay(_ window: AXUIElement,
                                           id: CGWindowID,
                                           bundleIdentifier: String?,
                                           normalLevelWindowIDs: Set<CGWindowID>,
                                           screenFrames: [CGRect],
                                           isCancelled: () -> Bool) -> Bool {
        guard SwitcherSupport.isFeishuOrLark(bundleIdentifier) else { return false }
        let attributes = AccessibilityWindowAttributes(window, readsWatermarkControls: true)
        var rejectedWindowIDs = Set<CGWindowID>()
        let reading = userFacingReading(of: window,
                                        attributes: attributes,
                                        bundleIdentifier: bundleIdentifier,
                                        normalLevelWindowIDs: normalLevelWindowIDs,
                                        screenFrames: screenFrames,
                                        rejectedWindowIDs: &rejectedWindowIDs,
                                        isCancelled: isCancelled)
        return reading == .overlayCandidate(id)
    }

    private static func hasWorkingMinimizeButton(_ window: AXUIElement) -> Bool {
        guard let button = accessibilityWindowAttribute(window, kAXMinimizeButtonAttribute as String) else {
            return false
        }
        AXUIElementSetMessagingTimeout(button, 0.35)
        return boolAttribute(button, kAXEnabledAttribute as String)
    }

    private static func appendUnique(_ window: AXUIElement, to windows: inout [AXUIElement]) {
        guard !contains(window, in: windows) else { return }
        windows.append(window)
    }

    private static func contains(_ window: AXUIElement, in windows: [AXUIElement]) -> Bool {
        windows.contains { CFEqual($0, window) }
    }

    private static func accessibilityWindowAttribute(_ app: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private static func boolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value else { return false }
        guard CFGetTypeID(value) == CFBooleanGetTypeID() else {
            return (value as? Bool) ?? false
        }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    /// Adds the apps that are running with no window to switch to, so the list
    /// can offer what the system switcher offers.
    ///
    /// Missing from the window list is not proof on its own. Accessibility is
    /// blind to windows parked on a desktop that is not visible, and an app
    /// busy enough not to answer reports nothing either; both would be handed
    /// an entry saying they have no window when they do. Only an app that
    /// answered and described zero user-facing windows qualifies, which is
    /// also what keeps menu bar agents, embedded helpers and programs running
    /// through a compatibility layer out of the list.
    private static func appendWindowlessApps(to windows: inout [SwitcherItem],
                                             mode: SwitcherWindowlessApps,
                                             runningApps: [AppSnapshot],
                                             regularApps: [pid_t: String],
                                             accessibilityWindows: [pid_t: AccessibilityWindowSnapshotList],
                                             ownPID: pid_t,
                                             withheldPIDs: Set<pid_t>,
                                             appRules: [String: SwitcherAppRule]) {
        // The window server order is stable across calls, so apps that were
        // never brought to the front keep a settled place instead of shuffling
        // between one press and the next.
        var candidates: [SwitcherAppCandidate] = []
        var hidden: [pid_t: Bool] = [:]
        for app in runningApps {
            let pid = app.pid
            if hidden[pid] == nil { hidden[pid] = app.isHidden }
            guard app.isRegular, pid != ownPID, regularApps[pid]?.isEmpty == false,
                  let answer = accessibilityWindows[pid] else { continue }
            let empty = SwitcherSupport.accessibilityAnswerShowsNoWindow(
                describedWindowCount: answer.ordered.count, unansweredIDs: answer.unansweredIDs,
                everyWindowUnanswered: answer.everyWindowUnanswered,
                isExcludedFromWindowCycle: SpaceWindowBridge.isExcludedFromWindowCycle)
            if empty { candidates.append(.init(pid: pid, bundleIdentifier: app.bundleIdentifier)) }
        }
        let chosen = SwitcherSupport.windowlessAppPIDs(
            mode: mode,
            candidates: candidates,
            pidsWithWindows: Set(windows.map(\.pid)),
            pidsWithWithheldWindows: withheldPIDs,
            desktopAppBundleIdentifier: Defaults.finderBundleIdentifier,
            appRules: appRules)
        for pid in chosen {
            guard let name = regularApps[pid] else { continue }
            let isAppHidden = hidden[pid] ?? false
            windows.append(.appOnly(appName: name, pid: pid, isAppHidden: isAppHidden))
        }
    }

    /// Orders windows by how recently the user used them, so the entry next to
    /// the current one is the window they came from — another app's window, or
    /// another window of the same app, whichever was really used last.
    private static func orderByUse(_ windows: [SwitcherItem],
                                   frontToBack: WindowUseTracker.FrontToBack) -> [SwitcherItem] {
        let tracker = WindowUseTracker.shared
        let entries = windows.map { WindowUseOrder.Entry(windowID: $0.windowID, pid: $0.pid) }
        return tracker.order(entries, frontToBack: frontToBack.windows)
            .map { windows[$0] }
    }

}
