// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Rebuild history placement and ranking.

import CoreGraphics
import Foundation

/// Activation is useful evidence even before Accessibility can name a window.
/// Keep it in the same timeline as focus, rather than filing a missed window
/// behind every window seen earlier. Access is serialized by the tracker lock.
struct WindowFocusHistory {
    struct Request: Equatable {
        let pid: pid_t
        // A switch to a host's window may keep the keyboard in its embedded helper.
        let focusPID: pid_t
        let id = UUID()

        init(pid: pid_t, focusPID: pid_t? = nil) {
            self.pid = pid
            self.focusPID = focusPID ?? pid
        }

        func involves(_ pid: pid_t) -> Bool { self.pid == pid || focusPID == pid }
    }

    struct Observation {
        let windowID: CGWindowID
        let previousWindowID: CGWindowID?
        let confirmation: UUID
        let wasObserved: Bool
        /// True when `wasObserved` came from a live Accessibility read. A focus
        /// burst that has to guess from the window server's order records that
        /// guess with the same observed flag, and the guess must not pass for
        /// Accessibility evidence in the next burst.
        let observedByAccessibility: Bool
        fileprivate let switchedAt: TimeInterval?

        fileprivate func includes(_ id: CGWindowID) -> Bool { windowID == id || previousWindowID == id }
    }

    struct FrontAppFocus {
        let windowID: CGWindowID?
        let observedWindows: [CGWindowID]
        let latest: Observation?
        let recentSwitch: (windowID: CGWindowID, previousWindowID: CGWindowID)?
    }

    /// The first focus retry marks the end of the immediate switch handoff.
    static let switchConfirmationInterval: TimeInterval = 0.12

    private enum Use: Equatable {
        case app(Request)
        case window(CGWindowID, Request? = nil)

        var anchor: Request? {
            switch self {
            case .app(let request): return request
            case .window(_, let request): return request
            }
        }

        var windowID: CGWindowID? {
            if case .window(let id, _) = self { return id }
            return nil
        }
    }

    private var recent: [Use] = []
    private(set) var current: Request?
    private(set) var revision = UUID()
    private var lastFocus: Observation?
    // Only the watcher's current AX call needs removals. Its reply may name a window for the first time.
    private var destroyedDuringFocusRead: Set<CGWindowID>?

    func frontAppFocus(for pid: pid_t, appPID: pid_t? = nil,
                       now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> FrontAppFocus {
        let observed = recent.compactMap(\.windowID)
        guard let current, current.focusPID == pid || current.pid == (appPID ?? pid),
              let evidence = lastFocus else {
            return FrontAppFocus(windowID: nil, observedWindows: observed, latest: nil, recentSwitch: nil)
        }
        // A scan can omit a focused window without invalidating its observation.
        let visible = recent.first == .window(evidence.windowID, current)
        let pair = evidence.switchedAt.flatMap { start -> (CGWindowID, CGWindowID)? in
            guard visible, start <= now, now < start + Self.switchConfirmationInterval,
                  let prior = evidence.previousWindowID else { return nil }
            return (evidence.windowID, prior)
        }
        return FrontAppFocus(windowID: visible ? evidence.windowID : nil,
                             observedWindows: observed, latest: evidence, recentSwitch: pair)
    }

    mutating func activate(_ pid: pid_t, recording: Bool = true) -> Request? {
        if !recording, let current { invalidate(current.pid, keepingActivation: true) }
        invalidate(pid)
        current = recording ? Request(pid: pid) : nil
        lastFocus = nil
        if let current {
            promote(.app(current))
        }
        return current
    }

    @discardableResult
    mutating func beginFocusRead(for request: Request) -> Bool {
        guard current == request, destroyedDuringFocusRead == nil else { return false }
        destroyedDuringFocusRead = []
        return true
    }

    mutating func finishFocusRead(_ window: CGWindowID?, for request: Request) -> Bool {
        defer { destroyedDuringFocusRead = nil }
        guard let window, destroyedDuringFocusRead?.contains(window) == false else { return false }
        return focus(window, for: request)
    }

    @discardableResult
    mutating func focus(_ window: CGWindowID, for request: Request, observedByAccessibility: Bool = true) -> Bool {
        guard request == current else { return resolveLate(window, for: request) }
        recent.removeAll { $0.windowID == nil && $0.anchor?.pid == request.pid }
        promote(.window(window, request))
        let prior = lastFocus
        let repeated = prior?.windowID == window
        lastFocus = Observation(windowID: window,
                                previousWindowID: repeated ? prior?.previousWindowID : prior?.windowID,
                                confirmation: revision, wasObserved: true,
                                observedByAccessibility: observedByAccessibility,
                                switchedAt: repeated ? prior?.switchedAt : nil)
        return true
    }

    // Keep the first use of this activation as the insertion point. A newer
    // occurrence wins even when the late answer retires a pending app entry.
    private mutating func resolveLate(_ id: CGWindowID, for request: Request) -> Bool {
        guard let slot = recent.firstIndex(where: { $0.anchor == request }) else { return false }
        let alreadyNewer = recent[..<slot].contains { $0.windowID == id }
        recent.removeAll { $0 == .app(request) || (!alreadyNewer && $0.windowID == id) }
        if !alreadyNewer {
            recent.insert(.window(id, request), at: slot)
            trimHistory()
        }
        revision = UUID()
        return true
    }

    mutating func switched(to window: CGWindowID?, pid: pid_t, previous: CGWindowID?, focusPID: pid_t? = nil,
                           sourceRequest: Request? = nil,
                           now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let withinApp = focusPID != nil || current?.involves(pid) == true
        if let old = current { invalidate(old.pid, keepingActivation: previous == nil) }
        invalidate(pid)
        if let helper = focusPID, helper != pid { invalidate(helper) }

        // Commit the handoff as one history edit. The source belongs in
        // global recency even when it cannot form an in-app toggle pair.
        let target = Request(pid: pid, focusPID: focusPID)
        current = target
        var handoff = [window.map { Use.window($0, target) } ?? .app(target)]
        if let previous, previous != window { handoff.append(.window(previous, sourceRequest)) }
        recent.removeAll { use in
            guard let id = use.windowID else { return false }
            return id == window || id == previous
        }
        recent.insert(contentsOf: handoff, at: 0)
        trimHistory()
        revision = UUID()
        lastFocus = window.map { id in
            let origin = withinApp && previous != id ? previous : nil
            return Observation(windowID: id, previousWindowID: origin, confirmation: revision,
                               wasObserved: false, observedByAccessibility: false, switchedAt: now)
        }
    }

    mutating func reconcile(windows: Set<CGWindowID>, revision capturedRevision: UUID) {
        guard capturedRevision == revision else { return }
        recent.removeAll { use in
            guard let id = use.windowID else { return false }
            return !windows.contains(id)
        }
    }

    /// Unlike omission from a scan, destruction also retires the last observation of this ID.
    mutating func destroyed(_ windowID: CGWindowID, wasRanked: Bool = false) {
        destroyedDuringFocusRead?.insert(windowID)
        let oldCount = recent.count
        recent.removeAll { $0.windowID == windowID }
        guard wasRanked || oldCount != recent.count || lastFocus?.includes(windowID) == true else { return }
        revision = UUID()
        if lastFocus?.windowID == windowID {
            lastFocus = nil
        } else if let focus = lastFocus, focus.previousWindowID == windowID {
            lastFocus = Observation(windowID: focus.windowID, previousWindowID: nil,
                                    confirmation: revision, wasObserved: focus.wasObserved,
                                    observedByAccessibility: focus.observedByAccessibility, switchedAt: nil)
        }
    }

    mutating func terminated(_ pid: pid_t) {
        invalidate(pid)
        if current?.involves(pid) == true { current = nil }
        revision = UUID()
    }

    /// Resolve an unresolved activation to that app's best available entry.
    /// This does not promote its other windows or replace confirmed focus.
    func order(_ entries: [WindowUseOrder.Entry], baseline: [Int]) -> [Int] {
        // Resolve each activation against the original baseline, even when
        // another use has already claimed its best entry.
        var byApp: [pid_t: Int] = [:]
        var byWindow: [CGWindowID: Int] = [:]
        for index in baseline.reversed() {
            let entry = entries[index]
            byApp[entry.pid] = index
            if let id = entry.windowID { byWindow[id] = index }
        }
        var available = Set(baseline)
        var ordered: [Int] = []
        for use in recent {
            let match: Int?
            switch use {
            case .app(let request): match = byApp[request.pid]
            case .window(let id, _): match = byWindow[id]
            }
            if let match, available.remove(match) != nil { ordered.append(match) }
        }
        for index in baseline where available.remove(index) != nil { ordered.append(index) }
        return ordered
    }

    /// Superseded requests lose their anchors, but confirmed history remains.
    private mutating func invalidate(_ pid: pid_t, keepingActivation: Bool = false) {
        for index in recent.indices {
            guard let request = recent[index].anchor, request.involves(pid) else { continue }
            if let id = recent[index].windowID {
                recent[index] = .window(id)
            } else if keepingActivation {
                recent[index] = .app(Request(pid: request.pid, focusPID: request.focusPID))
            }
        }
        if !keepingActivation {
            recent.removeAll { $0.windowID == nil && $0.anchor?.involves(pid) == true }
        }
    }

    private mutating func promote(_ use: Use) {
        if let id = use.windowID {
            recent.removeAll { $0.windowID == id }
        } else {
            recent.removeAll { $0 == use }
        }
        recent.insert(use, at: 0)
        trimHistory()
        revision = UUID()
    }

    private mutating func trimHistory() {
        let excess = recent.count - WindowUseOrder.limit
        if excess > 0 { recent.removeLast(excess) }
    }
}

/// The rules that turn "what the user used, and when" into the order the
/// switcher shows. Kept free of AppKit so the ordering can be tested on its
/// own: getting this wrong is invisible in a build and obvious in daily use.
enum WindowUseOrder {
    /// How many windows are remembered. Well past any realistic session, and
    /// small enough that the lookups stay trivial.
    static let limit = 256

    /// One entry to place. `windowID` is nil for an app entry with no window,
    /// which can never appear in the window history and is placed by its app.
    struct Entry: Equatable {
        let windowID: CGWindowID?
        let pid: pid_t

        init(windowID: CGWindowID?, pid: pid_t) {
            self.windowID = windowID
            self.pid = pid
        }
    }

    /// Positions for `entries`, most recently used first.
    ///
    /// A window the user actually focused is placed by that history alone, so
    /// the entry right after the current one is always the window used before
    /// it, whichever app owns it. Windows never seen focused cannot be ranked
    /// that way, so they follow, most recently used app first and then in the
    /// window server's front-to-back order — which is where an untouched
    /// window's own recency lives.
    static func order(_ entries: [Entry],
                      windowHistory: [CGWindowID],
                      appHistory: [pid_t],
                      frontToBack: [CGWindowID]) -> [Int] {
        // Consume confirmed windows first. Only the remaining entries take
        // part in depth and app ordering. All unknown apps share a depth list.
        var positions: [CGWindowID: [Int]] = [:]
        for (index, entry) in entries.enumerated() {
            if let id = entry.windowID { positions[id, default: []].append(index) }
        }
        var result: [Int] = []
        result.reserveCapacity(entries.count)
        for id in windowHistory {
            if let matches = positions.removeValue(forKey: id) { result += matches }
        }
        var byApp: [pid_t: [Int]] = [:]
        let ranked = Set(appHistory)
        var other: [Int] = []
        func enqueue(_ index: Int) {
            let pid = entries[index].pid
            if ranked.contains(pid) {
                byApp[pid, default: []].append(index)
            } else {
                other.append(index)
            }
        }
        for id in frontToBack {
            if let matches = positions.removeValue(forKey: id) { matches.forEach(enqueue) }
        }
        for (index, entry) in entries.enumerated() {
            if let id = entry.windowID, positions[id] == nil { continue }
            enqueue(index)
        }
        for pid in appHistory {
            if let matches = byApp.removeValue(forKey: pid) { result += matches }
        }
        result += other
        return result
    }

    /// `entries` rearranged by `order`, for callers that just want the list.
    static func ordered(_ entries: [Entry],
                        windowHistory: [CGWindowID],
                        appHistory: [pid_t],
                        frontToBack: [CGWindowID]) -> [Entry] {
        order(entries, windowHistory: windowHistory, appHistory: appHistory, frontToBack: frontToBack)
            .map { entries[$0] }
    }

    private static func prepend<ID: Equatable>(_ priority: [ID], to history: [ID], limit: Int) -> [ID] {
        var ordered = Array(priority.prefix(limit))
        for id in history {
            if ordered.count == limit { break }
            if !priority.contains(id) { ordered.append(id) }
        }
        return ordered
    }

    /// Moves a window to the front of the history. `previous` becomes second,
    /// which is what makes a quick repeat of the shortcut toggle straight back
    /// to where the user came from.
    static func promoting(_ windowID: CGWindowID,
                          previous: CGWindowID? = nil,
                          in history: [CGWindowID],
                          limit: Int = limit) -> [CGWindowID] {
        var priority = [windowID]
        if let previous, previous != windowID { priority.append(previous) }
        return prepend(priority, to: history, limit: limit)
    }

    /// The history after the switcher committed to `target`.
    ///
    /// An entry standing for an app with no window of its own still moves the
    /// window the user came from to the front: with nothing to switch to on
    /// the other side, that window is now the most recently used one there is,
    /// and a quick repeat of the shortcut has to find it there.
    static func promoting(target: CGWindowID?,
                          previous: CGWindowID?,
                          in history: [CGWindowID],
                          limit: Int = limit) -> [CGWindowID] {
        guard let target else {
            guard let previous else { return history }
            return promoting(previous, in: history, limit: limit)
        }
        return promoting(target, previous: previous, in: history, limit: limit)
    }

    /// Same move-to-front, for the list of applications.
    static func promoting(_ pid: pid_t, in history: [pid_t], limit: Int = limit) -> [pid_t] {
        prepend([pid], to: history, limit: limit)
    }

    /// Drops windows that no longer exist and files any window that was never
    /// focused while the history was being kept.
    ///
    /// Front-to-back order supplies both the very first history — a session
    /// that starts with nothing remembered is still ordered sensibly, instead
    /// of by the arbitrary order the window server hands out — and the place
    /// for windows that appeared without ever taking focus, which are by
    /// definition older than everything already known.
    static func reconciled(_ history: [CGWindowID],
                           existing: Set<CGWindowID>,
                           frontToBack: [CGWindowID],
                           limit: Int = limit) -> [CGWindowID] {
        merge(history, with: frontToBack, live: existing, limit: limit)
    }

    /// Drops applications that are no longer running, and files the ones never
    /// seen in front by how deep their windows sit — the same reasoning as for
    /// windows, so a session that starts with nothing remembered is still
    /// ordered by something real.
    static func reconciled(_ history: [pid_t],
                           running: Set<pid_t>,
                           frontToBack: [pid_t] = [],
                           limit: Int = limit) -> [pid_t] {
        merge(history, with: frontToBack, live: running, limit: limit)
    }

    private static func merge<ID: Hashable>(_ history: [ID], with discovered: [ID],
                                            live: Set<ID>, limit: Int) -> [ID] {
        var ordered = Array(history.lazy.filter(live.contains).prefix(limit))
        guard ordered.count < limit else { return ordered }
        var unseen = live.subtracting(ordered)
        for id in discovered where unseen.remove(id) != nil {
            ordered.append(id)
            if ordered.count == limit { break }
        }
        return ordered
    }
}
