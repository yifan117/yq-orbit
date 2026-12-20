// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: traverse banner stacks iteratively and reconcile targets per snapshot.
// Modified by YQ Software Solutions on 2026-12-20. Group native windows and traverse alert content.

import Foundation

/// Only the notification reader's native operations cross this boundary. Missing
/// attributes are optional; a failed read throws so a partial tree cannot authorize
/// an action or silently become a complete inbox snapshot.
protocol NotchNotificationAccess {
    associatedtype Element
    func windows() throws -> [Element]
    func hasFocusedWindow() throws -> Bool
    func string(_ element: Element, _ attribute: String) throws -> String?
    func children(_ element: Element) throws -> [Element]
    func actions(_ element: Element) throws -> [String]
    func frame(_ element: Element) throws -> CGRect?
    func press(_ element: Element) -> Bool
    func perform(_ action: String, on element: Element) -> Bool
    func move(_ element: Element, to origin: CGPoint) -> Bool
    func same(_ lhs: Element, _ rhs: Element) -> Bool
}

/// The production traversal and action sequence also run against synthetic trees.
/// The service confines this object and its native adapter to one serial queue.
final class NotchNotificationReaderCore<Access: NotchNotificationAccess> {
    struct Snapshot { let items: [NotchSystemNotification] }
    enum ActionResult { case handedOff, openedApplication, unavailable, uncertain }

    private struct Target {
        let root: Access.Element
        let window: Access.Element
        let transient: Bool
        let nativeIdentity: String?
        let item: NotchSystemNotification
    }

    private let access: Access
    private let allowed: () -> Bool
    private let clock: () -> TimeInterval
    private let receivedDate: () -> Date
    private let sourceApplicationName: ([String]) -> String?
    private let allowsNativeClose: () -> Bool
    private let nativeCloseTitle: String
    private let displays: () -> [CGRect]
    private var targets: [Target] = []
    /// Windows moved off screen, with the place the center had given them.
    /// An unconfirmed move or return keeps restoring set until it is visible.
    private var hiddenWindows: [(window: Access.Element, origin: CGPoint, restoring: Bool)] = []
    /// Windows that also hold an alert the reader could not take apart. The
    /// island never showed it, so such a window stays in sight.
    private var untakenWindows: [Access.Element] = []
    /// Windows moved away the moment the center made them, before anyone
    /// read what they hold. The next placing pass keeps the ones the island
    /// took and puts every other one back; one still empty gets a short
    /// grace for its banner to lay out.
    private var prehiddenWindows: [(window: Access.Element, since: TimeInterval)] = []
    static var prehideGrace: TimeInterval { 0.5 }
    private var liveIDs = Set<UUID>()
    private var ambiguousIdentities = Set<String>()
    private var deadline: TimeInterval = 0
    private var remainingNodes = 0
    private var incomplete = false
    private var lastFocusedAt: TimeInterval?

    init(access: Access,
         allowed: @escaping () -> Bool,
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         receivedDate: @escaping () -> Date = Date.init,
         sourceApplicationName: @escaping ([String]) -> String? = { _ in nil },
         allowsNativeClose: @escaping () -> Bool = { false }, nativeCloseTitle: String = "",
         displays: @escaping () -> [CGRect] = { [] }) {
        self.access = access
        self.allowed = allowed
        self.clock = clock
        self.receivedDate = receivedDate
        self.sourceApplicationName = sourceApplicationName
        self.allowsNativeClose = allowsNativeClose
        self.nativeCloseTitle = nativeCloseTitle
        self.displays = displays
    }

    var hidesWindows: Bool { !hiddenWindows.isEmpty }

    /// A failed query is unknown, never a cached answer from an earlier read.
    /// Settling arrivals only needs this query, not another tree traversal.
    func centerIsFocused() -> Bool? {
        beginRead()
        guard let focused = fetch({ try access.hasFocusedWindow() }) else { showNative(); return nil }
        if focused {
            lastFocusedAt = clock()
            showNative()
        }
        return focused
    }

    /// A quick open and close may end before the delayed check. The list
    /// still belongs to the center if a scan saw it focused during this opening.
    func centerWasFocused(since opening: TimeInterval) -> Bool? {
        let current = centerIsFocused()
        if let lastFocusedAt, lastFocusedAt >= opening { return true }
        return current
    }

    /// Measured after the actual move, not when its work entered the queue.
    /// Failed moves and restorations retry without another AX event.
    var prehideRetryDelay: TimeInterval? {
        if hiddenWindows.contains(where: { $0.restoring }) { return 0.1 }
        let now = clock()
        return prehiddenWindows.map { max(0.1, $0.since + Self.prehideGrace - now) }.min()
    }

    /// A focused center is not a passive banner surface. Its existing
    /// notifications must not be imported as newly received messages.
    func read() -> Snapshot? {
        guard let focused = centerIsFocused(), !focused else { return nil }
        guard let windows = fetch({ try access.windows() }), windows.count <= 32 else { return nil }
        let candidates = windows.flatMap(banners)
        guard usable else { return nil }

        // Keep the last good snapshot intact until every candidate has
        // been read. New targets follow retained ones in encounter order.
        var live: [Target] = []
        var ids = Set<UUID>()
        var unique = Set<String>()
        var duplicates = Set<String>()
        var protected: [Access.Element] = []
        for candidate in candidates {
            guard let message = content(candidate.root) else {
                if !candidate.transient && !protected.contains(where: { access.same($0, candidate.window) }) {
                    protected.append(candidate.window)
                }
                continue
            }
            let key = NotchNotificationSupport.nativeIdentity(string(candidate.root, "AXIdentifier"))
            if let key, !unique.insert(key).inserted { duplicates.insert(key) }
            func matches(_ target: Target) -> Bool {
                target.nativeIdentity == key && target.item.content == message
                    && (key != nil || access.same(target.root, candidate.root))
            }
            if live.contains(where: matches) { continue }
            let previous = targets.first(where: matches)?.item
            let id = previous?.id ?? UUID()
            ids.insert(id)
            let actionable = actions(candidate.root).contains("AXPress")
            let item = NotchSystemNotification(id: id, content: message, received: previous?.received ?? receivedDate(),
                                               canOpen: actionable)
            live.append(Target(root: candidate.root, window: candidate.window, transient: candidate.transient,
                               nativeIdentity: key, item: item))
        }
        guard usable else { return nil }
        let retained = targets.filter { !ids.contains($0.item.id) }
        targets = Array((retained + live).suffix(100))
        liveIDs = ids
        ambiguousIdentities = duplicates
        untakenWindows = protected
        return Snapshot(items: live.map { target in
            var item = target.item
            if let key = target.nativeIdentity, duplicates.contains(key) { item.canOpen = false }
            return item
        })
    }

    func open(_ id: UUID) -> ActionResult {
        beginRead()
        guard let original = validatedTarget(id) else { return .unavailable }
        let destination: Target
        if hiddenWindows.contains(where: { access.same($0.window, original.window) }) {
            guard let visible = restoreForPress(original, id: id) else { return .unavailable }
            destination = visible
        } else {
            destination = original
        }
        guard canPress(destination) else { return .unavailable }
        return access.press(destination.root) ? .handedOff : .uncertain
    }

    private func canPress(_ target: Target) -> Bool {
        actions(target.root).contains("AXPress") && usable
    }

    // An off-screen press can silently fail. Moving the window can also replace
    // the card, so refresh the snapshot and resolve the same request again.
    private func restoreForPress(_ original: Target, id: UUID) -> Target? {
        guard canPress(original), show(original.window), read() != nil else { return nil }
        beginRead()
        guard let restored = validatedTarget(id), access.same(restored.window, original.window),
              placement(of: restored.window) == .onScreen else { return nil }
        return restored
    }

    func closeNative(_ id: UUID) -> Bool {
        // Closing persistent alerts can stop alarms. Only transient banners
        // may be replaced automatically; validate their current container too.
        guard allowsNativeClose(), read() != nil else { return false }
        // The refresh can spend nearly the whole traversal on a large stack.
        // Validation gets a budget of its own so a busy center does not leave
        // the banner open; a check it cannot finish still closes nothing.
        beginRead()
        guard let target = validatedTarget(id), target.transient,
              let action = NotchNotificationSupport.closeAction(in: actions(target.root), title: nativeCloseTitle),
              usable, allowsNativeClose() else { return false }
        return access.perform(action, on: target.root)
    }

    /// Moves the windows holding banners the island shows off screen. Unlike
    /// closing, the originals keep playing their sound and still reach the
    /// center when they expire. A window that also holds a persistent alert
    /// or a banner the island passed over stays in place, or comes back.
    /// Unconfirmed arrivals stay hidden through their focus decision, even
    /// when a slow read or a second window outlasts the initial arrival grace.
    /// Returns the shown banners that could not be hidden.
    func hideNative(_ shown: Set<UUID>, holding: Set<UUID> = []) -> Set<UUID> {
        // A failed rollback is still ours to restore, even when no complete
        // read ever produced a notification target for that window.
        for window in hiddenWindows.filter(\.restoring).map(\.window) { show(window) }
        guard allowsNativeClose() else { showNative(); return [] }
        // The open center keeps its banners in the same window as its list.
        guard centerIsFocused() == false else { return [] }
        let handled = shown.union(holding)
        let groups = liveWindows()
        var failed = Set<UUID>()
        var kept = [Access.Element]()
        for group in groups {
            let window = group.window
            let canMove = !untakenWindows.contains { access.same($0, window) }
                && group.alerts.allSatisfy { $0.transient && handled.contains($0.item.id) }
            if !canMove {
                show(window)
                continue
            }
            // Check identity on every banner immediately before moving it.
            let ids = group.alerts.map { $0.item.id }
            guard ids.allSatisfy({ validatedTarget($0) != nil }), usable,
                  let hidden = hide(window) else { continue }
            if hidden {
                kept.append(window)
            } else {
                failed.formUnion(shown.intersection(ids))
            }
        }
        // A window moved on arrival whose banner the island did not take
        // comes back now; one still holding no banner, once its grace is over.
        let now = clock()
        prehiddenWindows.removeAll { record in
            if kept.contains(where: { access.same($0, record.window) }) { return true }
            let holdsBanner = groups.contains { access.same($0.window, record.window) }
            guard holdsBanner || now - record.since >= Self.prehideGrace else { return false }
            return show(record.window)
        }
        // Also once its banners are gone and only such an alert is left.
        for window in untakenWindows { show(window) }
        // An emptied window is left to the center, which places it again
        // before showing anything else. Forget the ones it placed or removed.
        hiddenWindows.removeAll { record in
            !groups.contains { access.same($0.window, record.window) }
                && [.onScreen, .gone].contains(placement(of: record.window))
        }
        return failed
    }
    // AX elements use the adapter's equality and cannot serve as dictionary
    // keys. Preserve first appearance order for moves and restoration.
    private func liveWindows() -> [(window: Access.Element, alerts: [Target])] {
        var groups: [(window: Access.Element, alerts: [Target])] = []
        for target in targets where liveIDs.contains(target.item.id) {
            let match = groups.firstIndex { access.same($0.window, target.window) }
            let index = match ?? groups.count
            if match == nil { groups.append((target.window, [])) }
            groups[index].alerts.append(target)
        }
        return groups
    }

    /// Moves a window the center just made off screen at once, so a banner
    /// the island goes on to show never draws its first frames.
    func prehide(_ window: Access.Element) {
        guard allowsNativeClose() else { return }
        guard centerIsFocused() == false else { return }
        guard allowsNativeClose(), hide(window) == true,
              hiddenWindows.contains(where: { access.same($0.window, window) }) else { return }
        prehiddenWindows.removeAll { access.same($0.window, window) }
        prehiddenWindows.append((window, clock()))
    }

    /// Shutdown drains every queued move, even when a main-thread result
    /// still describes the state before the most recent arrival.
    func restoreNativeSynchronously(on queue: DispatchQueue) {
        queue.sync { showNative() }
    }

    /// Puts back every window this reader moved. Stopping or turning the
    /// option off runs this after the reader is no longer allowed to read.
    func showNative() {
        for window in hiddenWindows.map(\.window) { show(window) }
        prehiddenWindows.removeAll { record in
            !hiddenWindows.contains { access.same($0.window, record.window) }
        }
    }

    /// False when the window cannot be moved. A pass that ran out of time
    /// tries again on the next one instead of closing the banner.
    private func hide(_ window: Access.Element) -> Bool? {
        // Each window owns one origin. A pending return must finish before
        // we can replace that origin with a new one from Notification Center.
        let previous = hiddenWindows.firstIndex { access.same($0.window, window) }
        if let previous, hiddenWindows[previous].restoring { return nil }

        let screens = displays()
        guard !screens.isEmpty, let reading = fetch({ try access.frame(window) }), usable else { return nil }
        guard let frame = reading else { return false }
        if !isVisible(frame, on: screens) { return true }

        let bounds = screens.reduce(CGRect.null) { $0.union($1) }
        let destination = CGPoint(x: bounds.minX - frame.width - 1_000, y: bounds.minY - frame.height - 1_000)
        guard access.move(window, to: destination) else { return false }

        if let previous { hiddenWindows.remove(at: previous) }
        let index = hiddenWindows.endIndex
        hiddenWindows.append((window, frame.origin, restoring: true))

        // Both a missing frame and an interrupted read leave the result
        // unknown. Only a confirmed visible landing permits closing instead.
        let hidden = fetch { try access.frame(window) }?.map { !isVisible($0, on: screens) }
        if hidden == true {
            hiddenWindows[index].restoring = false
        } else {
            _ = access.move(window, to: frame.origin)
            switch placement(of: window) {
            case .onScreen, .gone: hiddenWindows.remove(at: index)
            case .offScreen, .unknown: break // Retry outside the read budget.
            }
        }
        return hidden
    }

    /// Only windows this reader moved come back, and only while the center
    /// has not placed them again itself. A window it cannot read right now
    /// stays on the list for the next attempt.
    @discardableResult
    private func show(_ window: Access.Element) -> Bool {
        guard let index = hiddenWindows.firstIndex(where: { access.same($0.window, window) }) else { return true }
        hiddenWindows[index].restoring = true

        var location = placement(of: window)
        if location == .offScreen {
            guard access.move(window, to: hiddenWindows[index].origin) else { return false }
            location = placement(of: window)
        }
        // A successful move request alone cannot retire the saved origin.
        switch location {
        case .offScreen, .unknown: return false
        case .gone, .onScreen:
            hiddenWindows.remove(at: index)
            return true
        }
    }

    private enum Placement { case onScreen, offScreen, gone, unknown }

    private func isVisible(_ frame: CGRect, on screens: [CGRect]) -> Bool {
        screens.contains { !$0.intersection(frame).isEmpty }
    }

    /// Reads outside the traversal budget, so putting windows back never
    /// depends on the reader still being allowed to run.
    private func placement(of window: Access.Element) -> Placement {
        let screens = displays()
        guard !screens.isEmpty else { return .unknown }
        do {
            guard let frame = try access.frame(window) else { return .gone }
            return isVisible(frame, on: screens) ? .onScreen : .offScreen
        } catch {
            return .unknown
        }
    }

    private var usable: Bool {
        !incomplete && allowed() && clock() < deadline && remainingNodes > 0
    }
    private func beginRead() { deadline = clock() + 0.8; remainingNodes = 384; incomplete = false }

    private func fetch<Value>(_ body: () throws -> Value) -> Value? {
        guard usable else { return nil }
        switch Result(catching: body) {
        case .success(let value):
            // AX can return a valid missing attribute. Preserve that inner nil
            // while rejecting even a successful reply past the read deadline.
            return usable ? .some(value) : nil
        case .failure:
            incomplete = true
            return nil
        }
    }

    private func validatedTarget(_ id: UUID) -> Target? {
        guard usable, liveIDs.contains(id), let target = targets.first(where: { $0.item.id == id }),
              target.nativeIdentity.map({ !ambiguousIdentities.contains($0) }) ?? true,
              target.nativeIdentity == NotchNotificationSupport.nativeIdentity(string(target.root, "AXIdentifier")),
              content(target.root) == target.item.content, usable else { return nil }
        return target
    }

    private struct Candidate {
        let root: Access.Element
        let window: Access.Element
        let transient: Bool
    }

    /// A nil stack flag means we are still looking for a banner or stack.
    /// Once inside a stack, its transience applies to all descendant cards.
    private func banners(in window: Access.Element) -> [Candidate] {
        var result: [Candidate] = []
        var pending: [(node: Access.Element, depth: Int, stack: Bool?)] = [(window, 0, nil)]
        while let (node, depth, stack) = pending.popLast(), visit(depth: depth) {
            var mode = stack
            if mode == nil {
                let role = string(node, "AXSubrole") ?? ""
                if NotchNotificationSupport.bannerRoles.contains(role) {
                    result.append(Candidate(root: node, window: window, transient: role == "AXNotificationCenterBanner"))
                    continue
                }
                if NotchNotificationSupport.stackRoles.contains(role) {
                    mode = role == "AXNotificationCenterBannerStack"
                }
            }
            let descendants: [Access.Element]
            if let mode, let card = content(node), !card.body.isEmpty || !card.app.isEmpty {
                // A wrapper may have a pressable child. Keep the wrapper
                // when descending would lose even one field of the message.
                descendants = children(node).filter { content($0) == card }
                if descendants.isEmpty {
                    result.append(Candidate(root: node, window: window, transient: mode))
                }
            } else {
                descendants = children(node)
            }
            for child in descendants.reversed() { pending.append((child, depth + 1, mode)) }
        }
        return result
    }

    private func content(_ root: Access.Element) -> NotchNotificationContent? {
        var texts: [NotchNotificationSupport.Text] = []
        var imageLabels: [String] = []
        walk(root, depth: 0) { node, role in
            switch role {
            case "AXImage":
                guard let label = string(node, "AXDescription"), (1...256).contains(label.utf8.count) else { return }
                imageLabels.append(label)
            case "AXStaticText":
                let field = string(node, "AXIdentifier") ?? ""
                switch field {
                case "", "header", "title", "subtitle", "body":
                    if let text = string(node, "AXValue") { texts.append(.init(identifier: field, value: text)) }
                default: break
                }
            default: break
            }
        }
        guard usable, let content = NotchNotificationSupport.content(from: texts) else { return nil }
        guard content.app.isEmpty else { return content }
        if let description = string(root, "AXAttributedDescription"),
           let label = NotchNotificationSupport.applicationLabel(from: description, content: content),
           let source = sourceApplicationName([label]), usable {
            return NotchNotificationContent(app: source, title: content.title, subtitle: content.subtitle, body: content.body)
        }
        let messageText = [content.title, content.subtitle, content.body]
        let sourceLabels = imageLabels.filter { label in
            !messageText.contains { $0.compare(label, options: .caseInsensitive) == .orderedSame }
        }
        guard usable, let source = sourceApplicationName(sourceLabels) else { return usable ? content : nil }
        return NotchNotificationContent(app: source, title: content.title, subtitle: content.subtitle, body: content.body)
    }

    private func visit(depth: Int) -> Bool {
        guard usable else { return false }
        guard depth <= 10 else { incomplete = true; return false }
        remainingNodes -= 1
        return usable
    }

    private func walk(_ node: Access.Element, depth: Int, visit action: (Access.Element, String) -> Void) {
        var pending = [(node, depth)]
        while let (element, level) = pending.popLast() {
            guard visit(depth: level) else { continue }
            action(element, string(element, "AXRole") ?? "")
            for child in children(element).reversed() { pending.append((child, level + 1)) }
        }
    }

    private func children(_ node: Access.Element) -> [Access.Element] {
        guard let children = fetch({ try access.children(node) }) else { return [] }
        guard children.count <= 64 else { incomplete = true; return [] }
        return children
    }

    private func string(_ node: Access.Element, _ attribute: String) -> String? {
        fetch({ try access.string(node, attribute) }) ?? nil
    }
    private func actions(_ node: Access.Element) -> [String] { fetch({ try access.actions(node) }) ?? [] }
}
