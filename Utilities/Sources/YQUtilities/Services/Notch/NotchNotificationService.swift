// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Share arrival checks and route targeted open requests.

import AppKit
import ApplicationServices
import Combine

/// Keeps only notifications received during this unlocked, opted-in session.
/// Native banners are preserved; no notification databases or message stores are read.
final class NotchNotificationService: ObservableObject {
    static let shared = NotchNotificationService()
    @Published private var inbox = NotchNotificationInbox()
    var items: [NotchSystemNotification] { inbox.items }
    @Published private(set) var monitoring = false
    @Published private(set) var openingID: UUID?
    let received = PassthroughSubject<NotchSystemNotification, Never>()
    private let queue = DispatchQueue(label: "com.yqsoftware.utilities.notch-notifications", qos: .utility)
    private var appIcons: [String: NSImage] = [:]
    private var sourceApplications: [UUID: String] = [:]
    @Published private(set) var unavailableID: UUID?
    private var observer: AXObserver?
    private var application: AXUIElement?
    private var pid: pid_t?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var reader: NotchNotificationReader?
    private var cancellation = DispatchWorkItem {}
    private var pendingScan: DispatchWorkItem?
    private var pendingNativeRestore: DispatchWorkItem?
    private var generation = UUID()
    private var reading = false
    private var rescan = false
    private var running = false
    /// Banners the island shows, whose originals stay out of sight.
    private var shownIDs = Set<UUID>()
    private var closingIDs = Set<UUID>()
    private var placing = false
    private var hidesNative = false
    private var heldCheck: NotchNotificationInbox.ArrivalCheck?
    private var heldWork: DispatchWorkItem?
    private let notifications = [kAXWindowCreatedNotification, kAXLayoutChangedNotification,
                                 kAXUIElementDestroyedNotification, kAXFocusedWindowChangedNotification]

    private init() {}

    func syncWithPreferences() {
        guard NotchNotificationSupport.isEnabled(), Permissions.shared.accessibility else { stop(); return }
        running = true
        placeNative()
        if workspaceObservers.isEmpty {
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] _ in self?.attach()
                })
            }
        }
        attach()
    }

    private func attach() {
        guard running else { return }
        guard NotchNotificationSupport.isEnabled(), Permissions.shared.accessibility else { stop(); return }
        let nextPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui")
            .first?.processIdentifier
        guard nextPID != pid || observer == nil else { return }
        detach()
        guard let nextPID else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, name, context in
            guard let context else { return }
            let service = Unmanaged<NotchNotificationService>.fromOpaque(context).takeUnretainedValue()
            service.handleNotification(name as String, element: element)
        }
        guard AXObserverCreate(nextPID, callback, &created) == .success, let created else { return }
        let app = AXUIElementCreateApplication(nextPID)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let context = Unmanaged.passUnretained(self).toOpaque()
        // Register all supported events, even when one succeeds early.
        let registered = notifications.filter {
            AXObserverAddNotification(created, app, $0 as CFString, context) == .success
        }
        guard !registered.isEmpty else { return }
        pid = nextPID; application = app; observer = created
        cancellation = DispatchWorkItem {}
        reader = NotchNotificationReader(pid: nextPID, cancellation: cancellation)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        monitoring = true
        scan()
    }

    private func handleNotification(_ name: String, element: AXUIElement) {
        if name == kAXWindowCreatedNotification {
            inbox.windowCreated(at: ProcessInfo.processInfo.systemUptime)
            scheduleArrivalCheck()
            prehide(element)
            // Newly created windows may finish laying out before the regular scan.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.scan() }
        }
        scheduleScan()
    }

    private func prehide(_ window: AXUIElement) {
        guard monitoring, NotchNotificationSupport.dismissesNative(), NotchNotificationSupport.movesNativeWindow,
              let reader else { return }
        hidesNative = true // Shutdown must drain even a move that is still queued.
        let complete: (Bool, TimeInterval?) -> Void = { [weak self, requested = generation] hidden, retry in
            guard let self, self.generation == requested else { return }
            if hidden { self.hidesNative = true }
            self.scheduleNativeRestore(after: retry)
        }
        queue.async {
            reader.prehide(window)
            let hidden = reader.hidesWindows
            let retry = reader.prehideRetryDelay
            DispatchQueue.main.async { complete(hidden, retry) }
        }
    }

    /// The reader supplies the remaining grace after moving the window. A
    /// failed restoration schedules another pass even if AX stays silent.
    private func scheduleNativeRestore(after delay: TimeInterval?) {
        pendingNativeRestore?.cancel(); pendingNativeRestore = nil
        guard let delay, monitoring else { return }
        let requested = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == requested else { return }
            self.pendingNativeRestore = nil
            self.scheduleScan()
        }
        pendingNativeRestore = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleScan() {
        guard monitoring, !deferScanWhileReading(), pendingScan == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingScan = nil
            guard !self.deferScanWhileReading() else { return }
            self.scan()
        }
        pendingScan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    // A read may already be running at enqueue time or start during the delay.
    // In either case finishScan takes responsibility for a single follow-up.
    private func deferScanWhileReading() -> Bool {
        if reading { rescan = true }
        return reading
    }

    private func scan() {
        guard monitoring, !reading, let reader else { return }
        reading = true
        queue.async { [weak self, requested = generation] in
            NotchNotificationSources.refreshIfStale()
            let items = reader.read()?.items
            DispatchQueue.main.async {
                self?.finishScan(items, generation: requested)
            }
        }
    }

    private func finishScan(_ items: [NotchSystemNotification]?, generation requested: UUID) {
        guard requested == generation else { return }
        reading = false
        if let items { accept(items) }
        // Even an incomplete read may have left native windows to restore.
        placeNative()
        guard rescan else { return }
        rescan = false
        scheduleScan()
    }

    func icon(for app: String) -> NSImage? { appIcons[app] }

    private func accept(_ live: [NotchSystemNotification]) {
        let byApplication = Dictionary(grouping: live) { $0.content.app }
        for (name, messages) in byApplication {
            guard let bundle = NotchNotificationSources.source(for: [name])?.bundleIdentifier else {
                appIcons[name] = nil
                continue
            }
            if appIcons[name] == nil {
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                appIcons[name] = running.first?.icon
                    ?? InstalledApps.url(for: bundle).map { NSWorkspace.shared.icon(forFile: $0.path) }
            }
            for message in messages { sourceApplications[message.id] = bundle }
        }
        let liveIDs = Set(live.map { $0.id })
        shownIDs.formIntersection(liveIDs)
        closingIDs.formIntersection(liveIDs)
        let arrivals = inbox.update(live)
        publish(arrivals)
        scheduleArrivalCheck()
    }
    private func publish(_ arrivals: [NotchSystemNotification]) {
        trimIcons()
        for arrival in arrivals { received.send(arrival) }
    }

    /// A new window replaces both the deadline and the identity of a pending
    /// decision, including a focus query already running on the reader queue.
    private func scheduleArrivalCheck(retryAfter: TimeInterval = 0) {
        guard let check = inbox.arrivalCheck, heldCheck != check else { return }
        heldWork?.cancel()
        heldCheck = check
        let requested = generation
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == requested, self.heldCheck == check,
                  let reader = self.reader else { return }
            self.checkArrivals(check, reader: reader, generation: requested)
        }
        heldWork = work
        let delay = max(retryAfter, check.delay(at: ProcessInfo.processInfo.systemUptime))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    private func checkArrivals(_ check: NotchNotificationInbox.ArrivalCheck,
                               reader: NotchNotificationReader, generation requested: UUID) {
        queue.async { [weak self] in
            let time = ProcessInfo.processInfo.systemUptime
            let focused = reader.centerWasFocused(since: check.openedAt)
            DispatchQueue.main.async {
                guard let self, self.generation == requested, self.heldCheck == check else { return }
                self.heldWork = nil
                self.heldCheck = nil
                defer { self.scheduleArrivalCheck(retryAfter: 0.12) }
                guard let arrivals = self.inbox.settleArrivals(check, centerFocused: focused, checkedAt: time)
                else { return }
                self.publish(arrivals)
                self.placeNative()
            }
        }
    }

    private func trimIcons() {
        let retained = items + inbox.pendingItems
        let sources = Set(retained.map { $0.content.app })
        appIcons = appIcons.filter { sources.contains($0.key) }
        let ids = Set(retained.map(\.id))
        sourceApplications = sourceApplications.filter { ids.contains($0.key) }
    }

    func dismiss(_ id: UUID) {
        inbox.dismiss(id)
        trimIcons()
    }

    /// Empties the island's inbox only; Notification Center keeps its own.
    /// An opening in flight still needs its message, so it waits for it.
    func clearAll() {
        guard openingID == nil else { return }
        inbox.clear()
        unavailableID = nil
        trimIcons()
    }

    /// The island shows this banner, so its original can leave the screen.
    func hideNative(_ id: UUID) {
        guard monitoring, NotchNotificationSupport.dismissesNative(),
              items.contains(where: { $0.id == id }) else { return }
        guard NotchNotificationSupport.movesNativeWindow else {
            if closingIDs.insert(id).inserted { closeNative(id) }
            return
        }
        shownIDs.insert(id)
        placeNative()
    }

    /// Runs once the current pass is over, when the island has already taken
    /// or passed over every banner that just arrived.
    private func placeNative() {
        guard monitoring, hidesNative || !shownIDs.isEmpty, !placing else { return }
        placing = true
        let session = generation

        // The reader runs serially. Only its immutable result crosses back to the inbox.
        let finish: (Set<UUID>, Bool, TimeInterval?) -> Void = { [weak self] failed, hidden, retry in
            guard let self, self.generation == session else { return }
            self.hidesNative = hidden
            self.scheduleNativeRestore(after: retry)
            self.shownIDs.subtract(failed)
            let newlyClosing = failed.subtracting(self.closingIDs)
            self.closingIDs.formUnion(newlyClosing)
            for id in newlyClosing { self.closeNative(id) }
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == session else { return }
            self.placing = false
            guard let reader = self.reader else { return }

            // Snapshot after this turn's arrivals. Empty sets also let the reader
            // put windows back when replacement was disabled in the meantime.
            let shown, held: Set<UUID>
            if NotchNotificationSupport.dismissesNative() {
                shown = self.shownIDs
                held = Set(self.inbox.pendingItems.lazy.map(\.id))
                if !shown.isEmpty { self.hidesNative = true } // Shutdown must drain the move.
            } else {
                shown = []
                held = []
            }
            self.queue.async {
                let failed = reader.hideNative(shown, holding: held)
                let hidden = reader.hidesWindows
                let retry = reader.prehideRetryDelay
                DispatchQueue.main.async { finish(failed, hidden, retry) }
            }
        }
    }

    /// Where a window cannot be moved, the original is closed instead after
    /// a short grace for its sound.
    private func closeNative(_ id: UUID) {
        guard monitoring, NotchNotificationSupport.dismissesNative(),
              items.contains(where: { $0.id == id }) else { return }
        let deadline = DispatchTime.now() + NotchNotificationSupport.nativeCloseGrace
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self, requested = generation] in
            self?.performNativeClose(id, generation: requested)
        }
    }

    private func performNativeClose(_ id: UUID, generation requested: UUID) {
        guard requested == generation, monitoring, let reader,
              NotchNotificationSupport.dismissesNative() else { return }
        queue.async { _ = reader.closeNative(id) }
    }

    func canOpen(_ item: NotchSystemNotification) -> Bool {
        item.canOpen || sourceApplications[item.id] != nil
    }

    func open(_ id: UUID, completion: @escaping (NotchNotificationReader.ActionResult) -> Void) {
        guard openingID == nil, monitoring, NotchNotificationSupport.isEnabled(),
              items.contains(where: { $0.id == id }), let reader else { completion(.unavailable); return }
        openingID = id
        unavailableID = nil
        let requested = generation
        let finish: (NotchNotificationReader.ActionResult) -> Void = { [weak self] result in
            guard let self, self.generation == requested else { return completion(.unavailable) }
            self.openingID = nil
            if result == .uncertain || result == .unavailable { self.unavailableID = id }
            completion(result)
        }
        queue.async { [weak self] in
            let result = reader.open(id)
            DispatchQueue.main.async {
                guard let self, self.generation == requested else { return completion(.unavailable) }
                defer { self.scheduleScan() }
                guard result == .unavailable, let bundle = self.sourceApplications[id],
                      let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle),
                      Bundle(url: url)?.bundleIdentifier == bundle else { return finish(result) }
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { app, _ in
                    DispatchQueue.main.async { finish(app == nil ? .unavailable : .openedApplication) }
                }
            }
        }
    }

    private func detach() {
        // Nothing may stay out of sight once mirroring stops, quitting included.
        // Cancelling first ends a read in flight at its next step, and the wait
        // still covers a move on its way, even one a later pass just queued.
        cancellation.cancel()
        heldWork?.cancel(); heldWork = nil; heldCheck = nil
        reader?.restoreNativeSynchronously(on: queue)
        generation = UUID()
        pendingScan?.cancel(); pendingScan = nil
        pendingNativeRestore?.cancel(); pendingNativeRestore = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            if let application {
                for name in notifications { AXObserverRemoveNotification(observer, application, name as CFString) }
            }
        }
        observer = nil; application = nil; pid = nil; reader = nil
        monitoring = false; reading = false; rescan = false; openingID = nil
        shownIDs.removeAll(); closingIDs.removeAll(); placing = false; hidesNative = false
        appIcons.removeAll()
        sourceApplications.removeAll()
        unavailableID = nil
        inbox = NotchNotificationInbox()
    }

    func stop() {
        running = false
        detach()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
    }
}
