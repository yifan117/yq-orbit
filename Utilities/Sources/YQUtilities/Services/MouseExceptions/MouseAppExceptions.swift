// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ Software Solutions, 2026-12-20. Index exception scopes by identity and isolate pointer-cache decisions.
// YQ Software Solutions, 2026-12-20. Distinguish snapshot, initial observation and live refresh paths for source exceptions.

import AppKit
import Combine
import CoreGraphics

/// Apps each mouse feature leaves alone (issue #358). Some apps drive
/// themselves with the wheel and the extra buttons, so a glide or a swallowed
/// click lands as a wrong command inside them; while one of those apps is the
/// one being scrolled or clicked, the feature that named it stands down and
/// the events reach the app exactly as the system produced them. Every
/// feature keeps its own list, so leaving an app out of one never changes
/// what the others do there.
///
/// The app is resolved from the window under the pointer, which is where
/// macOS delivers both the wheel and the click, and falls back to the app in
/// front when the pointer is over no window of its own. A surface, a window
/// above the app band that takes the event there such as Launchpad, a menu or
/// a banner, answers in place of the app window it covers. Resolving asks the
/// window server, so the answer is cached until the pointer leaves that
/// window; with every list empty, which is the normal case, nothing is
/// resolved at all and the taps cost exactly what they always did.
///
/// The lists are written on the main thread; the taps that ask run on the
/// pointer thread (`PointerTapRunLoop`), so everything they read is guarded by
/// `lock`. Pointer callbacks reuse the last answer and schedule a refresh on
/// the main thread without waiting for it.
final class MouseAppExceptions: ObservableObject {
    static let shared = MouseAppExceptions()

    /// Guards the lookups, the source ids and the resolved-app cache: written
    /// on the main thread, read from the tap callbacks.
    private let lock = NSLock()

    /// The stored lists, as bundle identifiers per feature.
    @Published private(set) var lists: [MouseExceptionScope: [String]] = [:]
    @Published private(set) var runningScopes = Set<MouseExceptionScope>()

    /// The same lists as sets, for the lookups the taps make. Under `lock`.
    private var lookups: [MouseExceptionScope: Set<String>] = [:]
    /// True while every list is empty, the fast path out of every question.
    private var allEmpty = true
    /// True while some list names a program by its path, the only time a
    /// program's path is read (issue #1009).
    private var listsNamePath = false

    /// The same running apps can post a wheel event or receive one. Resolve
    /// their IDs outside the tap so either check is a set lookup.
    private var sourceProcessIDs: [MouseExceptionScope: Set<Int32>] = [:]
    private var trackedSourceScopes: Set<MouseExceptionScope> = []
    private var runningApplicationsObservation: NSKeyValueObservation?

    private struct Hit {
        let identities: [String]
        let region: CGRect?
        let point: CGPoint
        let time: TimeInterval
    }

    private enum Lookup {
        case cached([String])
        case resolve
        case stale([String]?, schedule: Bool)
    }

    private var hit: Hit?
    private var pointerRefreshScheduled = false

    private static let ownProcessID = Int32(getpid())
    private let uptime: () -> TimeInterval
    private let onScreenWindows: () -> [MouseAppExceptionSupport.Window]
    private let receivingWindow: (CGPoint) -> CGWindowID?
    private let identitiesForProcess: ((Int32) -> [String])?
    private let runningApplications: (() -> [NSRunningApplication])?

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         onScreenWindows: @escaping () -> [MouseAppExceptionSupport.Window] = WindowServerSupport.onScreenWindows,
         receivingWindow: @escaping (CGPoint) -> CGWindowID? = WindowServerSupport.receivingWindow(at:),
         identitiesForProcess: ((Int32) -> [String])? = nil,
         runningApplications: (() -> [NSRunningApplication])? = nil) {
        self.uptime = uptime
        self.onScreenWindows = onScreenWindows
        self.receivingWindow = receivingWindow
        self.identitiesForProcess = identitiesForProcess
        self.runningApplications = runningApplications
        reload()
    }

    // MARK: - The lists

    func reload() {
        let defaults = UserDefaults.standard
        for scope in MouseExceptionScope.allCases {
            let raw = defaults.stringArray(forKey: scope.defaultsKey) ?? []
            let sanitized = Defaults.sanitizedBundleIdentifierList(raw)
            if raw != sanitized {
                defaults.set(sanitized, forKey: scope.defaultsKey)
            }
            lists[scope] = sanitized
            let index = Set(sanitized)
            lock.withLock { lookups[scope] = index }
        }

        // Only the main thread writes these lists. Keep hashing and the
        // executable-path scan out of the lock shared with pointer callbacks.
        let scopes = lists.values
        let empty = scopes.allSatisfy(\.isEmpty)
        let needsPaths = scopes.contains { $0.contains(where: MouseAppExceptionSupport.isExecutablePathIdentity) }
        lock.withLock {
            allEmpty = empty
            listsNamePath = needsPaths
        }
        invalidateCache()
        refreshSourceTracking()
    }

    func list(_ scope: MouseExceptionScope) -> [String] { lists[scope] ?? [] }

    /// The lists and source ids a tap needs, copied out under the lock.
    private func lookup(_ scope: MouseExceptionScope) -> (exceptions: Set<String>, sources: Set<Int32>) {
        lock.withLock { (lookups[scope] ?? [], sourceProcessIDs[scope] ?? []) }
    }

    /// AppKit answers on the main thread, since the taps that ask no longer
    /// run there.
    private static func onMain<T>(_ work: () -> T) -> T {
        Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }

    /// Sanitized here the same way `reload` sanitizes what it reads, so an
    /// entry cannot be stored in one spelling and looked for in another.
    func add(_ identity: String, to scope: MouseExceptionScope) {
        let updated = Defaults.sanitizedBundleIdentifierList(list(scope) + [identity])
        guard updated != list(scope) else { return }
        UserDefaults.standard.set(updated, forKey: scope.defaultsKey)
        reload()
    }

    func remove(_ bundleID: String, from scope: MouseExceptionScope) {
        guard list(scope).contains(bundleID) else { return }
        UserDefaults.standard.set(list(scope).filter { $0 != bundleID }, forKey: scope.defaultsKey)
        reload()
    }

    // MARK: - The question the taps ask

    /// Check both ends of a wheel event before falling back to the pointer.
    /// Hardware events have no posting app, but smooth scrolling knows the
    /// receiver from the window server's annotation.
    func excludesPointerTarget(_ scope: MouseExceptionScope,
                               at point: CGPoint,
                               sourceProcessID: Int64 = 0,
                               targetProcessID: Int64 = 0) -> Bool {
        excludes(scope, at: point, source: sourceProcessID, receiver: targetProcessID, checkFront: false)
    }

    /// A shortcut may affect the front app even when a different app
    /// would have received the underlying click.
    func excludesActionTarget(_ scope: MouseExceptionScope,
                              at point: CGPoint,
                              sourceProcessID: Int64 = 0) -> Bool {
        excludes(scope, at: point, source: sourceProcessID, receiver: 0, checkFront: true)
    }

    private func excludes(_ scope: MouseExceptionScope, at point: CGPoint, source: Int64,
                          receiver: Int64, checkFront: Bool) -> Bool {
        let (exceptions, sources) = lookup(scope)
        guard !exceptions.isEmpty else { return false }
        func listed(_ raw: Int64) -> Bool {
            MouseAppExceptionSupport.sourceProcessID(raw).map(sources.contains) ?? false
        }
        if listed(source) || listed(receiver) { return true }
        // Until the first hit test completes, leave the target alone.
        guard let names = pointerIdentity(at: point) else { return true }
        if MouseAppExceptionSupport.isExcepted(names, exceptions: exceptions) { return true }
        guard checkFront else { return false }
        let front = Self.onMain { identities(for: NSWorkspace.shared.frontmostApplication) }
        return MouseAppExceptionSupport.isExcepted(front, exceptions: exceptions)
    }

    /// Services that intercept wheel events call this with their tap lifecycle.
    /// With every such feature off, unavailable or carrying an empty list, no
    /// workspace observer or source cache remains alive.
    func setSourceTracking(_ active: Bool, for scope: MouseExceptionScope) {
        lock.withLock {
            if active {
                trackedSourceScopes.insert(scope)
            } else {
                trackedSourceScopes.remove(scope)
            }
        }
        refreshSourceTracking()
    }

    private func refreshSourceTracking() {
        let shouldTrack = lock.withLock {
            trackedSourceScopes.contains { lookups[$0]?.isEmpty == false }
        }
        guard shouldTrack else {
            stopSourceTracking()
            return
        }

        // A provider supplies snapshots directly. Live observation supplies
        // its own initial snapshot and only needs an explicit refresh on reuse.
        switch (runningApplications, runningApplicationsObservation) {
        case (let provider?, _):
            rebuildSourceProcesses(provider())
        case (nil, .some):
            rebuildSourceProcesses(NSWorkspace.shared.runningApplications)
        case (nil, nil):
            runningApplicationsObservation = NSWorkspace.shared.observe(
                \.runningApplications, options: [.initial, .new]) { [weak self] workspace, _ in
                    self?.rebuildSourceProcesses(workspace.runningApplications)
                }
        }
    }

    private func stopSourceTracking() {
        runningApplicationsObservation?.invalidate()
        runningApplicationsObservation = nil
        lock.withLock { sourceProcessIDs.removeAll(keepingCapacity: false) }
        if !runningScopes.isEmpty { runningScopes.removeAll() }
    }

    private func rebuildSourceProcesses(_ applications: [NSRunningApplication]) {
        var rebuilt: [MouseExceptionScope: Set<Int32>] = [:]
        let (scopes, exceptionsByScope) = lock.withLock { (trackedSourceScopes, lookups) }
        var byIdentity: [String: [MouseExceptionScope]] = [:]
        for scope in scopes {
            for name in exceptionsByScope[scope] ?? [] {
                byIdentity[name, default: []].append(scope)
            }
        }
        for app in applications {
            for name in sourceBundleIdentifiers(for: app) {
                guard let matches = byIdentity[name] else { continue }
                for scope in matches {
                    rebuilt[scope, default: []].insert(app.processIdentifier)
                }
            }
        }
        lock.withLock { sourceProcessIDs = rebuilt }
        let updatedScopes = Set(rebuilt.keys)
        Self.onMain {
            if runningScopes != updatedScopes { runningScopes = updatedScopes }
        }
    }

    /// Helpers bundled inside a selected app inherit its exception. This uses
    /// only public bundle URLs and runs on launch or preference changes, never
    /// in the wheel callback.
    private func sourceBundleIdentifiers(for app: NSRunningApplication) -> [String] {
        var identifiers = identities(for: app)

        guard let url = app.bundleURL ?? app.executableURL else { return identifiers }
        for bundle in MouseAppExceptionSupport.enclosingApplications(startingAt: url.standardizedFileURL) {
            if let name = bundle.bundleIdentifier, !identifiers.contains(name) { identifiers.append(name) }
        }
        return identifiers
    }

    // MARK: - Resolving

    // Called with the lock held. An expired rectangle can still answer
    // on the pointer thread while the main thread refreshes it.
    private func lookup(at point: CGPoint, now: TimeInterval, onMain: Bool) -> Lookup {
        if allEmpty { return .cached([]) }
        if let hit, MouseAppExceptionSupport.cacheHolds(region: hit.region, resolvedPoint: hit.point,
                                                        resolvedAt: hit.time, point: point, now: now) {
            return .cached(hit.identities)
        }
        if onMain { return .resolve }
        let schedule = !pointerRefreshScheduled
        pointerRefreshScheduled = true
        let sameWindow = MouseAppExceptionSupport.cacheNamesWindow(region: hit?.region, point: point)
        return .stale(sameWindow ? hit?.identities : nil, schedule: schedule)
    }

    // nil means unknown. An empty array is a completed lookup with no identity.
    private func pointerIdentity(at point: CGPoint) -> [String]? {
        let now = uptime()
        let decision = lock.withLock { lookup(at: point, now: now, onMain: Thread.isMainThread) }
        switch decision {
        case .cached(let names):
            return names
        case .resolve:
            let result = resolve(at: point, now: now)
            lock.withLock { hit = result }
            return result.identities
        case .stale(let names, let schedule):
            if schedule {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    _ = self.pointerIdentity(at: point)
                    self.lock.withLock { self.pointerRefreshScheduled = false }
                }
            }
            return names
        }
    }

    private func resolve(at point: CGPoint, now: TimeInterval) -> Hit {
        let windows = onScreenWindows()
        let own = Self.ownProcessID
        if let surface = MouseAppExceptionSupport.pointerSurface(
            in: windows, receivingWindowID: receivingWindow(point), ownProcessID: own
        ) {
            let names = MouseAppExceptionSupport.surfaceIdentities(identities(forProcess: surface.processID))
            if !names.isEmpty {
                // The Dock can span the screen without taking every event.
                let center = CGPoint(x: surface.frame.midX, y: surface.frame.midY)
                let region = receivingWindow(center) == surface.number ? surface.frame : nil
                return Hit(identities: names, region: region, point: point, time: now)
            }
        }
        if let window = MouseAppExceptionSupport.pointerWindow(in: windows, at: point, ownProcessID: own) {
            return Hit(identities: identities(forProcess: window.processID),
                       region: window.frame, point: point, time: now)
        }
        return Hit(identities: identities(for: NSWorkspace.shared.frontmostApplication),
                   region: nil, point: point, time: now)
    }

    /// While a list names a program by its path, a program answers to the
    /// file being run as well as to its bundle identifier, so a Java runtime
    /// picked by its path (issue #1009) is matched even when AWT registered
    /// the JVM under the identifier of Java's launcher.
    private func identities(for app: NSRunningApplication?) -> [String] {
        guard let app else { return [] }
        return MouseAppExceptionSupport.identities(bundleID: app.bundleIdentifier,
                                                   executablePath: app.executableURL?.path,
                                                   readsPath: lock.withLock { listsNamePath })
    }

    private func identities(forProcess processID: Int32) -> [String] {
        if let identitiesForProcess { return identitiesForProcess(processID) }
        return identities(for: NSRunningApplication(processIdentifier: processID))
    }

    private func invalidateCache() {
        lock.withLock { hit = nil }
    }
}
