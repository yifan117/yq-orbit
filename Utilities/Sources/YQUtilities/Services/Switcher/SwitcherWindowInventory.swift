// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Separate discovery, refresh snapshots and publication.

import AppKit

struct SwitcherInventorySpaces {
    private(set) var visible: Set<UInt64>?
    private(set) var revision = 0

    mutating func changed(to newSpaces: Set<UInt64>?, notified: Bool) -> Bool {
        guard visible != newSpaces || (notified && newSpaces == nil) else { return false }
        visible = newSpaces
        revision += 1
        return true
    }
}

final class SwitcherWindowInventory {
    /// Group selection can finish before the source app's announced windows arrive.
    /// Keep the history entry addressable until those particular discoveries finish.
    final class GroupedSource {
        let request: WindowFocusHistory.Request
        let representative: SwitcherItem
        fileprivate(set) var confirmed: SwitcherItem?
        fileprivate var observedWindowID: CGWindowID?
        fileprivate var discoveries: [UUID: CGWindowID]
        var awaitsDiscovery: Bool { !discoveries.isEmpty }
        var pendingRequest: WindowFocusHistory.Request? { awaitsDiscovery || observedWindowID != nil ? request : nil }

        fileprivate init(representative: SwitcherItem, frontmostPID: pid_t, discoveries: [UUID: CGWindowID]) {
            request = .init(pid: representative.pid, focusPID: frontmostPID)
            self.representative = representative
            self.discoveries = discoveries
        }

        fileprivate func confirm(in items: [SwitcherItem], axFocus: CGWindowID?, tickets: Set<UUID>) {
            guard let previous = representative.windowID else { return }

            func eligible(_ id: CGWindowID) -> SwitcherItem? {
                items.first {
                    $0.windowID == id && $0.pid == request.pid && $0.isOnScreen && !$0.isMinimized
                }
            }

            // Direct observation wins. Only trust AX as a fallback for a
            // discovery that belongs to this completion batch.
            let candidate = observedWindowID.flatMap(eligible) ?? axFocus.flatMap { id in
                guard tickets.contains(where: { discoveries[$0] == id }) else { return nil }
                return eligible(id)
            }
            guard let focus = candidate, let id = focus.windowID else { return }
            WindowUseTracker.shared.confirmSwitchSource(id, replacing: previous, for: request)
            confirmed = focus
            observedWindowID = nil
            discoveries.removeAll()
        }
    }

    private struct EmptySelectionRefresh: Equatable {
        let generation: UInt64
        let isFollowup: Bool
        var discoveries: Set<CGWindowID>
        var completed = false
    }

    private struct FocusProbe: Equatable {
        let frontmostPID: pid_t
        let confirmation: UUID
        let spaceRevision: Int
    }

    private var remembered = WindowEnumerator.WindowList(items: [], sourceItems: [])
    private var observers: [NSObjectProtocol] = []
    private var screenObservers: [NSObjectProtocol] = []
    private var pendingRefresh: DispatchWorkItem?
    private var refreshInFlight = false
    private var spaces = SwitcherInventorySpaces()
    private var fallbackTimer: Timer?
    private var observesWindowEvents = false
    private var needsFullRefresh = false
    private var emptySelectionRefresh: EmptySelectionRefresh?
    private var pendingPIDs: Set<pid_t> = []
    private var pendingWindowIDs: [CGWindowID: UUID] = [:]
    private var discoveriesForRefresh: [UUID: CGWindowID] = [:]
    private var unlistedFocus: (ticket: UUID, frontmostPID: pid_t, observation: UUID?)?
    private var focusBurst = SwitcherFocusBurst()
    private var focusBurstWork: DispatchWorkItem?
    private var focusBurstGeneration: UInt64 = 0
    /// A Dock click raises every window of the app and the window server
    /// announces focus for each; this lets the burst finish before one window
    /// is chosen (#4457). Shorter than the refresh coalescing delay, and
    /// unnoticed for a single focus change.
    private static let focusBurstSettle: TimeInterval = 0.08
    private var lastFocusProbe: FocusProbe?
    private var groupedSources: [pid_t: GroupedSource] = [:]
    private var discoveryWait: (tickets: Set<UUID>, isPending: () -> Bool, resume: () -> Void)?
    private var destroyedDuringRefresh: Set<CGWindowID> = []
    private var terminatedDuringRefresh: Set<pid_t> = []
    private let lifetimeLock = NSLock()
    private var lifetime: UUID?
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.switcher.inventory", qos: .userInitiated)
    private let discoveryQueue = DispatchQueue(label: "com.yqsoftware.utilities.switcher.discovery", qos: .utility)
    private let titles = SwitcherWindowTitles()
    private var titleBursts: [CGWindowID: TitleBurst] = [:]
    private var sessionActive = false

    var onReady: (([SwitcherItem]) -> Void)?
    enum Removal: Hashable {
        case window(CGWindowID)
        case process(pid_t)

        func matches(windowID: CGWindowID?, pid: pid_t, ownerPID: pid_t?) -> Bool {
            switch self {
            case .window(let id): return windowID == id
            case .process(let exited): return pid == exited || ownerPID == exited
            }
        }

        func removes(_ item: SwitcherItem) -> Bool {
            matches(windowID: item.windowID, pid: item.pid, ownerPID: item.windowOwnerPID)
        }
    }

    var onRemoval: ((Removal) -> Void)?
    private(set) var isReady = false

    func start() {
        guard lifetime == nil else { return }
        let generation = UUID()
        lifetimeLock.withLock { lifetime = generation }
        titles.onChange = { [weak self] owner, windowID in
            guard let self, self.lifetime == generation else { return }
            self.titleChanged(owner: owner, windowID: windowID)
        }
        observesWindowEvents = SwitcherWindowEvents.shared.start { [weak self] event in self?.receive(event) }
        setFallbackPolling(!observesWindowEvents)
        _ = spaces.changed(to: SpaceWindowBridge.topology()?.visibleSpaces, notified: false)
        let center = NSWorkspace.shared.notificationCenter
        let notifications = [NSWorkspace.didLaunchApplicationNotification,
                             NSWorkspace.didTerminateApplicationNotification,
                             NSWorkspace.didActivateApplicationNotification,
                             NSWorkspace.didHideApplicationNotification,
                             NSWorkspace.didUnhideApplicationNotification,
                             NSWorkspace.activeSpaceDidChangeNotification,
                             NSWorkspace.didWakeNotification]
        observers = notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                self?.workspaceChanged(name, pid: app?.processIdentifier)
            }
        }
        screenObservers = observeScreenChanges()
        needsFullRefresh = true
        refresh()
    }

    private func workspaceChanged(_ name: Notification.Name, pid: pid_t?) {
        guard let pid else {
            if name == NSWorkspace.activeSpaceDidChangeNotification { checkSpaces(notified: true) }
            else { invalidate() }
            return
        }
        switch name {
        case NSWorkspace.didTerminateApplicationNotification: remove(pid: pid)
        case NSWorkspace.didActivateApplicationNotification:
            unlistedFocus = nil
            groupedSources[pid] = nil
        default: break
        }
        invalidate(pid: pid)
    }

    private func observeScreenChanges(in center: NotificationCenter = .default) -> [NSObjectProtocol] {
        let displays = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                          object: nil, queue: .main) { [weak self] _ in self?.invalidate() }
        // Displays can share a Space, and receive(_:) ignores WindowServer moves for our own windows.
        let windowScreen = center.addObserver(forName: NSWindow.didChangeScreenNotification,
                                              object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow, window.level == .normal,
                  WindowEnumerator.ownWindowID(for: window) != nil else { return }
            self?.invalidate(pid: ProcessInfo.processInfo.processIdentifier)
        }
        return [displays, windowScreen]
    }

    private func setFallbackPolling(_ needed: Bool) {
        if !needed {
            fallbackTimer?.invalidate()
            fallbackTimer = nil
        } else if fallbackTimer == nil {
            fallbackTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.invalidate() }
        }
    }

    func stop() {
        lifetimeLock.withLock { lifetime = nil }
        setFallbackPolling(false)
        spaces = SwitcherInventorySpaces()
        pendingRefresh?.cancel()
        pendingRefresh = nil
        titleBursts = [:]
        sessionActive = false
        refreshInFlight = false
        needsFullRefresh = false
        emptySelectionRefresh = nil
        pendingPIDs = []
        pendingWindowIDs = [:]
        discoveriesForRefresh = [:]
        unlistedFocus = nil
        focusBurstWork?.cancel()
        focusBurstWork = nil
        focusBurstGeneration &+= 1
        focusBurst = SwitcherFocusBurst()
        lastFocusProbe = nil
        groupedSources = [:]
        discoveryWait = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers = []
        for observer in screenObservers { NotificationCenter.default.removeObserver(observer) }
        screenObservers = []
        SwitcherWindowEvents.shared.stop()
        titles.stop()
        remembered = WindowEnumerator.WindowList(items: [], sourceItems: [])
        isReady = false
    }

    func excludesFrontmostApp(pid: pid_t, regularBundleIdentifier: String?) -> Bool {
        SwitcherWindowSelection.excludesFrontmostApp(pid: pid, regularBundleIdentifier: regularBundleIdentifier,
                                                     remembered: remembered)
    }

    func selection(
        for generation: UInt64,
        scope: SwitcherSessionScope,
        frontmostPID: pid_t,
        displayScope: WindowEnumerator.DisplayScope?,
        confirmedFocus: CGWindowID? = nil
    ) -> (list: WindowEnumerator.WindowList, focusedWindowID: CGWindowID?)? {
        // An older scan may publish while this shortcut's confirmation is queued.
        if let request = emptySelectionRefresh, request.generation == generation, !request.completed { return nil }
        let appPID = SwitcherSupport.appPID(forFrontmost: frontmostPID, items: remembered.items)
        func recentVisibleWindow() -> CGWindowID? {
            let eligible = Set(remembered.items.compactMap { item -> CGWindowID? in
                guard item.pid == appPID, item.isOnScreen, !item.isMinimized else { return nil }
                return item.windowID
            })
            return WindowUseTracker.shared.windows.first(where: eligible.contains)
        }
        let focused = confirmedFocus ?? recentVisibleWindow()
        let list = SwitcherWindowSelection.select(
            remembered: remembered,
            scope: scope,
            frontmostPID: frontmostPID,
            focusedWindowID: focused,
            displayScope: displayScope)
        if list.items.isEmpty, !confirmedEmptySelection(for: generation) { return nil }
        emptySelectionRefresh = nil
        titles.refreshUnobserved(in: list.items, accessibilityGranted: Permissions.shared.accessibility)
        return (list, focused)
    }

    private func confirmedEmptySelection(for generation: UInt64) -> Bool {
        let next: EmptySelectionRefresh
        if let previous = emptySelectionRefresh, previous.generation == generation {
            // Bound the shortcut to one catch-up scan, even under continuous traffic.
            guard !previous.isFollowup else { return true }
            guard !pendingWindowIDs.isEmpty || !pendingPIDs.isEmpty || needsFullRefresh else { return true }
            next = EmptySelectionRefresh(generation: generation, isFollowup: true,
                                         discoveries: Set(pendingWindowIDs.keys))
        } else {
            // A new shortcut can precede its window notification.
            next = EmptySelectionRefresh(generation: generation, isFollowup: false, discoveries: [])
        }
        emptySelectionRefresh = next
        // A pending discovery initiates its own scan once its owner is resolved.
        if next.discoveries.isEmpty { invalidate() }
        return false
    }

    var currentSpaceRevision: Int { spaces.revision }

    private func discoverySnapshot() -> [UUID: CGWindowID] {
        var snapshot = discoveriesForRefresh
        for (window, ticket) in pendingWindowIDs { snapshot[ticket] = window }
        return snapshot
    }

    func groupedSource(frontmostPID: pid_t, representative: SwitcherItem) -> GroupedSource? {
        guard let fallback = representative.windowID else { return nil }
        let tracker = WindowUseTracker.shared
        let discoveries = discoverySnapshot()
        guard !discoveries.isEmpty || tracker.windows.first != fallback else { return nil }
        let focus = tracker.frontAppFocus(for: frontmostPID, appPID: representative.pid)
        func observedSource() -> CGWindowID? {
            if let pending = unlistedFocus, pending.frontmostPID == frontmostPID,
               pending.observation == focus.latest?.confirmation {
                return discoveries[pending.ticket]
            }
            guard let last = focus.latest, last.wasObserved, last.windowID != fallback,
                  focus.windowID == last.windowID || discoveries.values.contains(last.windowID) else { return nil }
            return last.windowID
        }
        let source = GroupedSource(representative: representative, frontmostPID: frontmostPID, discoveries: discoveries)
        source.observedWindowID = observedSource()
        guard source.pendingRequest != nil else { return nil }
        // onReady can open the session inside the scan that first lists the source.
        source.confirm(in: remembered.items, axFocus: remembered.focusedWindowIDsByOwner[frontmostPID],
                       tickets: Set(discoveriesForRefresh.keys))
        if source.pendingRequest != nil { groupedSources[frontmostPID] = source }
        return source
    }

    /// Wait only for discoveries known at the key press, including a window AX
    /// has already observed. Later notifications cannot extend this wait.
    func afterAnnouncedWindows(frontmostPID: pid_t, isPending: @escaping () -> Bool,
                               resume: @escaping (_ needsFocus: Bool) -> Void) -> Bool {
        // onReady will retry against the first snapshot if there is no discovery to wait for yet.
        guard isReady || !pendingWindowIDs.isEmpty || !discoveriesForRefresh.isEmpty else { return false }
        probeUnlistedFocus(frontmostPID)

        // Freeze both the tickets and the window IDs at key-down. Further
        // discoveries belong to another selection.
        let snapshot = discoverySnapshot()
        guard !snapshot.isEmpty else { return false }
        let tickets = Set(snapshot.keys)
        let ids = Set(snapshot.values)
        discoveryWait = (tickets, isPending, { [weak self] in
            guard let self else { return }
            let items = self.remembered.items
            let pid = SwitcherSupport.appPID(forFrontmost: frontmostPID, items: items)
            let newSource = items.contains { item in
                guard item.pid == pid, item.isOnScreen, !item.isMinimized, let id = item.windowID else { return false }
                return ids.contains(id)
            }
            resume(newSource && SwitcherSupport.needsFocusedWindowLookup(frontmostPID: frontmostPID, items: items))
        })
        if pendingRefresh != nil { invalidatePendingRefresh() }
        return true
    }

    private func probeUnlistedFocus(_ pid: pid_t) {
        let host = remembered.items.first { $0.windowOwnerPID == pid || $0.pid == pid }?.pid
        guard let focus = WindowUseTracker.shared.frontAppFocus(for: pid, appPID: host).latest,
              focus.wasObserved, pendingWindowIDs[focus.windowID] == nil,
              !discoveriesForRefresh.values.contains(focus.windowID),
              !remembered.items.contains(where: { $0.windowID == focus.windowID }) else { return }
        let probe = FocusProbe(frontmostPID: pid, confirmation: focus.confirmation, spaceRevision: spaces.revision)
        guard probe != lastFocusProbe else { return }
        lastFocusProbe = probe
        discoveriesForRefresh[UUID()] = focus.windowID
        invalidate(pid: host)
    }

    private func finishDiscoveries(_ tickets: Set<UUID>) {
        if let focus = unlistedFocus, tickets.contains(focus.ticket) { unlistedFocus = nil }
        groupedSources = groupedSources.filter { _, source in
            for ticket in tickets { source.discoveries[ticket] = nil }
            return source.pendingRequest != nil
        }

        discoveryWait?.tickets.subtract(tickets)
        guard let wait = discoveryWait, wait.tickets.isEmpty else { return }
        // Resuming can install a new wait synchronously.
        discoveryWait = nil
        wait.resume()
    }

    var knownWindowIDs: Set<CGWindowID> { Set(remembered.items.compactMap(\.windowID)) }

    func contains(_ item: SwitcherItem) -> Bool {
        SwitcherWindowSelection.contains(item, in: remembered.items)
    }

    /// The shortcut can precede the workspace notification for its new Space.
    func readyForSession(currentSpaceOnly: Bool) -> Bool {
        if currentSpaceOnly { checkSpaces(notified: false) }
        return isReady
    }

    private func checkSpaces(notified: Bool) {
        guard spaces.changed(to: SpaceWindowBridge.topology()?.visibleSpaces, notified: notified) else { return }
        isReady = false
        needsFullRefresh = true
        pendingRefresh?.cancel()
        pendingRefresh = nil
        refresh()
    }

    private final class TitleBurst {
        let pid: pid_t
        let owner: pid_t
        var lastChange: TimeInterval
        var nextRead: TimeInterval = 0
        var trailing: DispatchWorkItem?

        init(_ item: SwitcherItem, now: TimeInterval) {
            pid = item.pid
            owner = item.windowOwnerPID
            lastChange = now
        }

        enum Action {
            case skip, read, schedule(TimeInterval)
        }

        func change(at time: TimeInterval, pending: Bool) -> Action {
            defer { lastChange = time }
            if pending { return .skip }
            if time - lastChange >= 0.5 || time >= nextRead { return .read }
            return trailing == nil ? .schedule(nextRead - time) : .skip
        }

        deinit { trailing?.cancel() }
    }

    /// Keep the shortcut on the remembered path. Feed deferred changes into
    /// the usual async refresh so an open search can follow the latest title.
    func setSessionActive(_ active: Bool) {
        sessionActive = active
        guard active else { return }
        for burst in titleBursts.values where burst.trailing != nil { invalidate(appPID: burst.pid) }
        titleBursts = [:]
    }

    private func titleChanged(owner: pid_t, windowID: CGWindowID?) {
        guard let windowID else { invalidate(pid: owner); return }
        guard let item = remembered.items.first(where: {
            $0.windowID == windowID && $0.windowOwnerPID == owner
        }) else { return }
        guard !sessionActive else { invalidate(appPID: item.pid); return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let burst = titleBursts[windowID], burst.owner == owner, burst.pid == item.pid else {
            titleBursts[windowID] = TitleBurst(item, now: now)
            invalidate(appPID: item.pid)
            return
        }
        switch burst.change(at: now, pending: needsFullRefresh || pendingPIDs.contains(item.pid)) {
        case .skip: return
        case .read: invalidate(appPID: item.pid)
        case .schedule(let delay):
            let work = DispatchWorkItem { [weak self, weak burst] in
                guard let burst else { return }
                self?.invalidate(appPID: burst.pid)
            }
            burst.trailing = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func invalidate(pid: pid_t? = nil) {
        let appPID = pid.map { owner in remembered.items.first { $0.windowOwnerPID == owner }?.pid ?? owner }
        invalidate(appPID: appPID)
    }

    private func invalidate(appPID: pid_t?) {
        guard lifetime != nil else { return }
        if let appPID { pendingPIDs.insert(appPID) }
        else { needsFullRefresh = true }
        invalidatePendingRefresh()
    }

    private func receive(_ event: SwitcherWindowEvents.Event) {
        func isLocal(_ id: CGWindowID) -> Bool {
            NSApp.windows.contains { SwitcherWindowEvents.matchesWindowNumber($0.windowNumber, windowID: id) }
        }
        func known(_ id: CGWindowID) -> SwitcherItem? { remembered.items.first { $0.windowID == id } }

        switch event {
        case .spacesChanged: checkSpaces(notified: true)
        case .membershipChanged: invalidate()
        case .changed(let id):
            guard !isLocal(id) else { return }
            if let item = known(id) { invalidate(pid: item.pid) }
            else { discover(id) }
        case .focused(let id):
            guard !isLocal(id) else { return }
            unlistedFocus = nil
            if let item = known(id) {
                guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      front == item.pid || front == item.windowOwnerPID else { return }
                recordFocusBurst(id, pid: front)
            } else {
                discover(id)
                guard let ticket = pendingWindowIDs[id],
                      let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
                let observation = WindowUseTracker.shared.frontAppFocus(for: front).latest?.confirmation
                unlistedFocus = (ticket, front, observation)
            }
        case .destroyed(let id):
            // Even local destruction must clear focus history before notifying clients.
            titleBursts[id] = nil
            WindowUseTracker.shared.recordDestroyedWindow(id)
            discardFocusBurst(id)
            for source in groupedSources.values where source.observedWindowID == id { source.observedWindowID = nil }
            onRemoval?(.window(id))
            guard !isLocal(id) else { return }
            let item = known(id)
            destroyedDuringRefresh.insert(id)
            remembered.items.removeAll { $0.windowID == id }
            remembered.observedWindowIDs.remove(id)
            if let item { invalidate(pid: item.pid) }
        }
    }

    /// A Dock click raises every window of the application and the window
    /// server announces focus for each one. Recording them all would make
    /// every window of that app the most recently used one (#4457). The burst
    /// is held briefly and only the window that is actually in front when it
    /// settles is recorded.
    private func recordFocusBurst(_ windowID: CGWindowID, pid: pid_t) {
        guard lifetime != nil else { return }
        // Another app can take focus in the middle of a settle. Its successor
        // decides the old batch first, so the batch is never mixed.
        if focusBurst.pid != pid { flushFocusBurst() }
        focusBurst.add(windowID, pid: pid,
                       observation: WindowUseTracker.shared.frontAppFocus(for: pid).latest?.confirmation)
        scheduleFocusBurstFlush()
    }

    /// A window can close before its burst settles. Forget it here, or the
    /// delayed resolution would record an ID the tracker has already dropped.
    private func discardFocusBurst(_ windowID: CGWindowID) {
        guard focusBurst.pid != nil else { return }
        focusBurst.discard(windowID)
        guard focusBurst.isEmpty else { return }
        focusBurstWork?.cancel()
        focusBurstWork = nil
        focusBurstGeneration &+= 1
        focusBurst.reset()
    }

    private func scheduleFocusBurstFlush() {
        focusBurstWork?.cancel()
        focusBurstGeneration &+= 1
        let generation = focusBurstGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.focusBurstGeneration == generation,
                  self.lifetimeLock.withLock({ self.lifetime != nil }) else { return }
            self.focusBurstWork = nil
            self.flushFocusBurst()
        }
        focusBurstWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusBurstSettle, execute: work)
    }

    private func flushFocusBurst() {
        focusBurstWork?.cancel()
        focusBurstWork = nil
        focusBurstGeneration &+= 1
        guard let pid = focusBurst.pid else { return }

        let tracker = WindowUseTracker.shared
        let focus = tracker.frontAppFocus(for: pid)
        // An inspector may hold AX focus without being a switcher candidate.
        var evidence = focus.knownToFocusBurst
        if let id = evidence?.windowID, !remembered.items.contains(where: { $0.windowID == id }) {
            evidence = nil
        }
        // Let the burst decide whether a stack read could change the winner.
        let winner = focusBurst.resolve(known: evidence) { WindowUseTracker.frontToBack().windows }
        guard let winner else { return }
        let verified = focus.latest?.windowID == winner && focus.latest?.observedByAccessibility == true
        tracker.recordObservedFocus(windowID: winner, pid: pid, observedByAccessibility: verified)
    }

    private func discover(_ windowID: CGWindowID) {
        guard let generation = lifetime, pendingWindowIDs[windowID] == nil else { return }
        let ticket = UUID()
        pendingWindowIDs[windowID] = ticket
        discoveryQueue.async { [weak self] in
            guard let self, self.lifetimeLock.withLock({ self.lifetime == generation }) else { return }
            let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]]
            let window = info?.first
            let owner = (window?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            let layer = (window?[kCGWindowLayer as String] as? NSNumber)?.intValue
            let regular = owner.flatMap { NSRunningApplication(processIdentifier: $0) }?.activationPolicy == .regular
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lifetime == generation else { return }
                self.acceptDiscovery(ticket, windowID: windowID, owner: layer == 0 ? owner : nil, regular: regular)
            }
        }
    }

    private func acceptDiscovery(_ ticket: UUID, windowID: CGWindowID, owner: pid_t?, regular: Bool) {
        pendingWindowIDs[windowID] = nil
        if emptySelectionRefresh?.discoveries.remove(windowID) != nil,
           emptySelectionRefresh?.discoveries.isEmpty == true { invalidate() }
        guard let owner, owner != ProcessInfo.processInfo.processIdentifier else {
            finishDiscoveries([ticket])
            return
        }
        discoveriesForRefresh[ticket] = windowID
        invalidate(pid: regular ? owner : nil)
    }

    private func remove(pid: pid_t) {
        titleBursts = titleBursts.filter { $0.value.pid != pid && $0.value.owner != pid }
        groupedSources = groupedSources.filter { !$0.value.request.involves(pid) }
        onRemoval?(.process(pid))
        terminatedDuringRefresh.insert(pid)
        recordTerminatedWindows(of: pid, in: remembered)
        var affectedPIDs = Set<pid_t>()
        var retired: [CGWindowID] = []
        remembered.items.removeAll { item in
            guard item.pid == pid || item.windowOwnerPID == pid else { return false }
            affectedPIDs.insert(item.pid)
            if let id = item.windowID { retired.append(id) }
            return true
        }
        destroyedDuringRefresh.formUnion(retired)
        remembered.observedWindowIDs.subtract(retired)
        retired.forEach(discardFocusBurst)
        for affectedPID in affectedPIDs { invalidate(pid: affectedPID) }
    }

    private func recordTerminatedWindows(of pid: pid_t, in list: WindowEnumerator.WindowList) {
        // CG may already know the owner before AX lists its window. AX-only windows live in items.
        var ids = list.activationSnapshot?.windowIDsByOwner[pid] ?? []
        for item in list.items where item.windowOwnerPID == pid {
            if let id = item.windowID { ids.insert(id) }
        }
        for id in ids { WindowUseTracker.shared.recordDestroyedWindow(id) }
    }

    /// Each scan consumes only the work that was pending when it started.
    /// A later change to the same PID must survive for the following scan.
    private struct Scan {
        let revision: Int
        let selection: EmptySelectionRefresh?
        let discoveries: Set<UUID>
        let pids: Set<pid_t>?
        let desktop: WindowEnumerator.Snapshot

        func read(cancelled: @escaping () -> Bool) -> WindowEnumerator.WindowList? {
            guard !cancelled() else { return nil }
            let snapshot = WindowEnumerator.Snapshot(
                accessibilityGranted: desktop.accessibilityGranted, runningApps: WindowEnumerator.runningApplications(),
                ownWindowTitles: desktop.ownWindowTitles, screenFrames: desktop.screenFrames,
                displayIDsByUUID: desktop.displayIDsByUUID)
            guard let pids else {
                return WindowEnumerator.rememberSwitcherWindows(snapshot: snapshot, isCancelled: cancelled)
            }
            var list = WindowEnumerator.WindowList(items: [], sourceItems: [])
            for pid in pids {
                guard !cancelled() else { return nil }
                let part = WindowEnumerator.rememberSwitcherWindows(snapshot: snapshot, filterPID: pid,
                                                                    isCancelled: cancelled)
                list.items.append(contentsOf: part.items.filter { $0.pid == pid })
                list.observedWindowIDs.formUnion(part.observedWindowIDs)
                list.nativeFullscreenWindowIDs.formUnion(part.nativeFullscreenWindowIDs)
                list.bundleIdentifiers.merge(part.bundleIdentifiers) { $1 }
                list.accessibilityElements.merge(part.accessibilityElements) { $1 }
                list.focusedWindowIDsByOwner.merge(part.focusedWindowIDsByOwner) { $1 }
                list.activationSnapshot = part.activationSnapshot
            }
            return list
        }
    }

    private func refresh() {
        guard let generation = lifetime, !refreshInFlight, needsFullRefresh || !pendingPIDs.isEmpty else { return }
        pendingRefresh = nil
        let revision = spaces.revision
        let selection = emptySelectionRefresh
        let tickets = Set(discoveriesForRefresh.keys)
        let pids = needsFullRefresh ? nil : pendingPIDs
        let nextRead = ProcessInfo.processInfo.systemUptime + 2
        for burst in titleBursts.values where pids?.contains(burst.pid) != false {
            burst.trailing?.cancel()
            burst.trailing = nil
            burst.nextRead = nextRead
        }
        needsFullRefresh = false
        pendingPIDs = []
        destroyedDuringRefresh = []
        terminatedDuringRefresh = []
        refreshInFlight = true
        let scan = Scan(revision: revision, selection: selection, discoveries: tickets, pids: pids,
                        desktop: WindowEnumerator.snapshot(includingRunningApps: false))
        let cancelled = { [weak self] in
            guard let self else { return true }
            return self.lifetimeLock.withLock { self.lifetime != generation }
        }
        queue.async { [weak self] in
            guard let result = scan.read(cancelled: cancelled) else { return }
            DispatchQueue.main.async {
                guard let self, !cancelled() else { return }
                self.complete(scan, with: result)
            }
        }
    }

    private func complete(_ scan: Scan, with result: WindowEnumerator.WindowList) {
        refreshInFlight = false
        for pid in terminatedDuringRefresh { recordTerminatedWindows(of: pid, in: result) }
        guard spaces.revision == scan.revision else { refresh(); return }
        if scan.pids == nil, let request = scan.selection, request.discoveries.isEmpty,
           request == emptySelectionRefresh {
            emptySelectionRefresh?.completed = true
        }
        adopt(result, replacing: scan.pids, discoveries: scan.discoveries)
        for ticket in scan.discoveries { discoveriesForRefresh[ticket] = nil }
        finishDiscoveries(scan.discoveries)
        if needsFullRefresh || !pendingPIDs.isEmpty { invalidatePendingRefresh() }
    }

    private func invalidatePendingRefresh() {
        guard let generation = lifetime, !refreshInFlight else { return }
        func shortcutCanResumeAfterScan() -> Bool {
            guard let wait = discoveryWait else { return false }
            // Only expedite a scan once all the shortcut's pending owners have answered.
            guard wait.tickets.isDisjoint(with: pendingWindowIDs.values) else { return false }
            return !wait.tickets.isDisjoint(with: discoveriesForRefresh.keys) && wait.isPending()
        }
        if shortcutCanResumeAfterScan() {
            pendingRefresh?.cancel()
            pendingRefresh = nil
            refresh()
            return
        }
        guard pendingRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.lifetime == generation else { return }
            self.pendingRefresh = nil
            self.refresh()
        }
        pendingRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    private func adopt(_ result: WindowEnumerator.WindowList, replacing pids: Set<pid_t>?, discoveries: Set<UUID>) {
        var updated = result
        updated.items.removeAll { item in
            terminatedDuringRefresh.contains(item.pid) || terminatedDuringRefresh.contains(item.windowOwnerPID)
                || item.windowID.map { destroyedDuringRefresh.contains($0) } == true
        }
        let refreshedItems = updated.items
        if let pids {
            var retained: [SwitcherItem] = []
            for item in remembered.items where !pids.contains(item.pid) {
                retained.append(item)
                guard let id = item.windowID else { continue }
                updated.observedWindowIDs.insert(id)
                if remembered.nativeFullscreenWindowIDs.contains(id) { updated.nativeFullscreenWindowIDs.insert(id) }
                if updated.accessibilityElements[id] == nil {
                    updated.accessibilityElements[id] = remembered.accessibilityElements[id]
                }
            }
            updated.items.insert(contentsOf: retained, at: 0)
            updated.bundleIdentifiers.merge(remembered.bundleIdentifiers) { current, _ in current }
        }
        let currentIDs = Set(updated.items.compactMap(\.windowID))
        titleBursts = titleBursts.filter { currentIDs.contains($0.key) }
        updated.accessibilityElements = updated.accessibilityElements.filter { currentIDs.contains($0.key) }
        updated.focusedWindowIDsByOwner = updated.focusedWindowIDsByOwner.filter { currentIDs.contains($0.value) }
        for (pid, source) in groupedSources {
            source.confirm(in: refreshedItems, axFocus: updated.focusedWindowIDsByOwner[pid], tickets: discoveries)
            if let observed = source.observedWindowID, pids?.contains(source.request.pid) != false,
               result.observedWindowIDs.contains(observed) || discoveries.contains(where: { source.discoveries[$0] == observed }) {
                source.observedWindowID = nil
            }
        }
        remembered = updated
        let watching = SwitcherWindowEvents.shared.watch(updated.observedWindowIDs.subtracting(destroyedDuringRefresh))
        setFallbackPolling(!observesWindowEvents || !watching)
        titles.update(updated.accessibilityElements)
        isReady = true
        onReady?(refreshedItems)
    }
}
