// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions for Shelf regrouping and auto-hide.

import AppKit

enum NotchSupport { static func isEnabled(in defaults: UserDefaults) -> Bool { false } }
enum DefaultsKey { static let shelfDockPlacement = "fixture" }

final class Shelf {
    final class ShelfTooltipPopover {
        static let shared = ShelfTooltipPopover()
        var dismissals = 0
        func hide() { dismissals += 1 }
    }
    var items: [Item] = []
    var itemCount: Int { items.reduce(0) { $0 + $1.leafCount } }
    var activeInternalDragIDs: [UUID] = []
    var pinnedIDs: Set<UUID> = [], expandedBatches: Set<UUID> = []
    var internalDragWasMerged = false
    var actions: [String] = []
    func cleanSelectionState() { actions.append("selection") }
    func noteInteraction() { actions.append("interaction") }
    let icon = NSImage(size: NSSize(width: 1, height: 1))
    func batchItem(id: UUID, children: [Item]) -> Item {
        Item(id: id, payload: .batch(children), title: "pile", icon: icon, isImage: false)
    }

    func checkMerges(_ suite: TestSuite) {
        func note(_ text: String) -> Item {
            Item(payload: .text(text), title: text, icon: icon, isImage: false)
        }
        let a = note("a"), b = note("b"), c = note("c"), target = note("target")
        let pile = batchItem(id: a.id, children: [a, b])
        let group = batchItem(id: UUID(), children: [pile, c])
        items = [group, target]
        let tips = ShelfTooltipPopover.shared.dismissals
        suite.expect(!canMergeInternalDrag(into: target.id), "no sources")
        activeInternalDragIDs = [b.id]
        suite.expect(!canMergeInternalDrag(into: b.id) && !canMergeInternalDrag(into: UUID()),
                     "self and missing targets cannot accept a move")
        suite.expect(!mergeInternalDrag(into: group.id) && items == [group, target],
                     "a pile containing a dragged grandchild stays intact")
        suite.expect(canMergeInternalDrag(into: target.id), "independent target accepts hover")
        items = [target]
        suite.expect(!mergeInternalDrag(into: target.id) && !internalDragWasMerged && actions.isEmpty
                     && ShelfTooltipPopover.shared.dismissals == tips,
                     "a source removed during hover cannot complete the drop")

        items = [pile, c, target] + (4..<ShelfPersistenceSupport.maxLeaves).map { note(String($0)) }
        activeInternalDragIDs = [c.id, UUID(), a.id, b.id, a.id]
        suite.expect(itemCount == ShelfPersistenceSupport.maxLeaves && mergeInternalDrag(into: target.id),
                     "a full shelf can reparent a pile with overlapping and stale selections")
        suite.expect(items.first?.id == target.id && items.first?.batchItems == [target, a, b, c]
                     && itemCount == ShelfPersistenceSupport.maxLeaves,
                     "use shelf order and include each leaf once even when its pile shares the first ID")
        suite.expect(internalDragWasMerged && actions == ["selection", "interaction"]
                     && ShelfTooltipPopover.shared.dismissals == tips + 1, "complete one move and dismiss the tooltip")
    }

    // A manual clock and timer keep every frame deterministic and off the real run loop.
    struct Date {
        static var now = 0.0
        let instant = now
        func timeIntervalSince(_ start: Date) -> Double { instant - start.instant }
    }
    final class Timer {
        var tolerance = 0.0, valid = true
        let tick: (Timer) -> Void
        init(_ tick: @escaping (Timer) -> Void) { self.tick = tick }
        static func scheduledTimer(withTimeInterval interval: Double, repeats: Bool,
                                   block: @escaping (Timer) -> Void) -> Timer {
            precondition(interval == 1.0 / 60 && repeats)
            return Timer(block)
        }
        func invalidate() { valid = false }
        func fire() { if valid { tick(self) } }
    }
    enum NSEvent { static var mouseLocation = CGPoint.zero }
    final class NSPanel {
        var isVisible = true
        let frame = CGRect(x: 10, y: 10, width: 20, height: 20)
        var alphaValue: CGFloat = 1
        var hiddenAt: CGFloat?
        func orderOut(_ sender: Any?) { hiddenAt = alphaValue; isVisible = false }
    }
    var panel: NSPanel?
    var autoHideFadeTimer: Timer?, autoHideFadeStart: Date?
    let autoHideFadeDuration = 0.25
    var isPinned = false, pointerInsidePanel = false, dropTargeted = false, interactionDepth = 0
    var edgePeekEndWork: DispatchWorkItem?, edgePeekMatch: Int?
    func scheduleAutoHideIfIdle() { actions.append("idle") }
    func scheduleDockedSync() { actions.append("sync") }

    func checkFade(_ suite: TestSuite) {
        let host = NSPanel()
        panel = host
        let tips = ShelfTooltipPopover.shared.dismissals
        fadeOutAndHide()
        let first = autoHideFadeTimer!
        Date.now += autoHideFadeDuration / 2
        first.fire()
        suite.expect(host.alphaValue == 0.5 && first.tolerance == 0.02 && host.isVisible, "halfway fade")
        NSEvent.mouseLocation = CGPoint(x: 15, y: 15)
        Date.now += autoHideFadeDuration
        first.fire()
        suite.expect(host.alphaValue == 1 && host.isVisible && !first.valid && autoHideFadeTimer == nil
                     && autoHideFadeStart == nil && actions == ["idle"], "pointer re-entry beats the final frame")
        NSEvent.mouseLocation = .zero
        fadeOutAndHide()
        let previous = autoHideFadeTimer!
        fadeOutAndHide()
        let last = autoHideFadeTimer!
        let pending = DispatchWorkItem {}
        edgePeekEndWork = pending
        Date.now += autoHideFadeDuration
        last.fire()
        suite.expect(!previous.valid && !last.valid && host.hiddenAt == 0 && host.alphaValue == 1
                     && autoHideFadeTimer == nil && autoHideFadeStart == nil, "hide at zero and restore opacity")
        suite.expect(pending.isCancelled && edgePeekEndWork == nil && actions == ["idle", "sync"]
                     && ShelfTooltipPopover.shared.dismissals == tips + 1, "retire the peek and sync the dock once")
        fadeOutAndHide()
        suite.expect(autoHideFadeTimer == nil, "a hidden panel never starts a fade")
    }
}
