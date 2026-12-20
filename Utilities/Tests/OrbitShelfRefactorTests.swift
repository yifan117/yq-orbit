// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions for the Shelf interaction refactor.

import AppKit

enum OrbitShelfRefactorTests {
    static func run(_ suite: TestSuite) {
        suite.expect(ShelfTileLayout.columnCount(contentWidth: 88, tileWidth: 0, spacing: 0, inset: 0) == 1,
                     "a zero-size tile during layout leaves a single column")
        suite.expect(ShelfTileLayout.rowCount(contentHeight: .infinity, tileHeight: 32, spacing: 4, inset: 2) == 1,
                     "unbounded proposal uses a safe initial row count")
        selection(suite)
        reveal(suite)
        drag(suite)
        clicks(suite)
        presentation(suite)
    }

    private static func selection(_ suite: TestSuite) {
        let ids = [4, 3, 4, 2, 1]
        suite.expect(ShelfSelectionSupport.rangeSelectionIDs(allIDs: ids, anchorID: 2, targetID: 4) == [4, 3, 4, 2],
                     "reverse selection uses the first visible endpoints in display order")
        suite.expect(ShelfSelectionSupport.rangeSelectionIDs(allIDs: ids, anchorID: 7, targetID: 3) == [3],
                     "collapsing the anchor's pile leaves only the clicked tile in the new range")
        suite.expect(ShelfSelectionSupport.rangeSelectionIDs(allIDs: ids, anchorID: 4, targetID: 4) == [4],
                     "a range with matching endpoints selects one tile")

        let files = ["b", "a", "c"].map { URL(fileURLWithPath: "/fixtures/\($0)", isDirectory: false) }
        var requests = ShelfShortcutSelectionRequests()
        let expired = requests.begin()
        requests.invalidate()
        let active = requests.begin()
        suite.expect(requests.resolve(expired, urls: [], stillAllowed: true) == .discard && requests.hasPending,
                     "an invalidated shortcut cannot consume the next Finder reply")
        let result = requests.resolve(active, urls: files + [files[0]], stillAllowed: true,
                                      shelvedPaths: [files[1].standardizedFileURL.path])
        suite.expect(result == .add([files[0], files[2], files[0]]) && !requests.hasPending,
                     "excluding shelved paths keeps the order and multiplicity of remaining Finder URLs")
    }

    private static func reveal(_ suite: TestSuite) {
        let first = UUID(), next = UUID(), child = UUID(), target = UUID()
        let tree = [
            ShelfRevealNode(id: first, children: [ShelfRevealNode(id: UUID())]),
            ShelfRevealNode(id: next, children: [
                ShelfRevealNode(id: child, children: [ShelfRevealNode(id: target)])
            ]),
            ShelfRevealNode(id: target)
        ]
        func visible(_ expanded: Set<UUID>) -> UUID? {
            ShelfRevealSupport.visibleAncestorID(of: target, in: tree, expanded: expanded)
        }
        suite.expect(visible([child]) == next, "the first matching branch wins over a later top-level tile")
        suite.expect(visible([next]) == child, "a collapsed sibling cannot obscure the next branch")
        suite.expect(visible([next, child]) == target, "opening both ancestor piles reveals the file")
        suite.expect(ShelfRevealSupport.shouldReveal(serial: .min, lastHonored: .max),
                     "a changed reveal serial counts even after wraparound")

        let tile = CGSize(width: 40, height: 30)
        let size = ShelfTileLayout.sidewaysDocumentSize(itemCount: 5, rows: 2, visibleSize: .zero,
                                                        tileSize: tile, spacing: 4, inset: 3)
        let last = ShelfTileLayout.sidewaysTileFrame(index: 4, rows: 2, tileSize: tile, spacing: 4, inset: 3)
        suite.expect(size == CGSize(width: 134, height: 70) && last == CGRect(x: 91, y: 3, width: 40, height: 30),
                     "the last tile starts a partial column with the trailing inset still visible")
        suite.expect(ShelfTileLayout.tileFrame(index: 2, columns: 0, tileSize: tile, spacing: 4, inset: 3)
                     == CGRect(x: 3, y: 71, width: 40, height: 30),
                     "a grid waiting for its width still has one column")
    }

    private static func drag(_ suite: TestSuite) {
        var gesture = ShelfDragGesture.tracking
        var reads = 0
        func press(_ down: Bool, ready: Bool = true) -> Bool {
            gesture.shouldOpenWithShift(shiftDown: down) {
                reads += 1
                return ready
            }
        }
        suite.expect(!press(true, ready: false) && press(true) && !press(true) && reads == 2,
                     "Shift retries until content arrives and stops reading after opening")
        suite.expect(!press(false) && press(true) && reads == 3, "only a fresh press reads the drag again")
        gesture = .idle
        suite.expect(!press(false) && !press(true) && reads == 3, "releasing Shift cannot start an idle gesture")

        typealias Drag = ShelfInteractionSupport
        let a = UUID(), b = UUID(), pinned = UUID(), nested = UUID()
        let ids = [b, nested, a, pinned]
        suite.expect(Drag.removableAfterDrag(ids, protectedIDs: [pinned, nested]) == [b, a],
                     "removal preserves drag order while skipping pinned tiles and protected children")
        let remaining = Drag.removableAfterDrag(ids, protectedIDs: Set(ids))
        suite.expect(remaining.isEmpty && !Drag.shouldRemoveAfterDrag(
            dropAccepted: true, draggedItemCount: remaining.count, removeAfterDrop: true),
                     "an accepted drag of protected items removes nothing")
        suite.expect(Drag.shouldCloseAfterDrag(dropAccepted: true, draggedItemCount: ids.count,
                                             closeAfterDrop: true, pinned: false),
                     "an unpinned panel can still close after the protected items were copied")
    }

    private static func clicks(_ suite: TestSuite) {
        func click(_ flags: NSEvent.ModifierFlags, batch: Bool = false) -> ShelfTileClickAction {
            ShelfInteractionSupport.tileClickAction(clickCount: 2, isBatch: batch, holdsFile: true, modifiers: flags)
        }
        for key: NSEvent.ModifierFlags in [.command, .option, .control, .function] {
            suite.expect(click(key) == .toggleSelection, "file double-click with \(key) stays a selection")
            suite.expect(click([key, .shift]) == .extendSelection, "Shift takes priority over \(key)")
        }
        suite.expect(click([.shift, .command], batch: true) == .toggleBatchExpansion,
                     "pile expansion takes priority over Shift on a double-click")
        suite.expect(click([.capsLock, .numericPad]) == .openFile, "unrelated flags still allow a file to open")
    }

    private final class Panel: NSWindow, ShelfPresentationWindow {
        var shelfPresentationID = UUID()
        override var isVisible: Bool { true }
        override var isKeyWindow: Bool { false }
    }

    private static func presentation(_ suite: TestSuite) {
        let panel = Panel(contentRect: CGRect(x: 0, y: 0, width: 80, height: 80),
                          styleMask: .borderless, backing: .buffered, defer: true)
        let first = NSView(), replacement = NSView()
        panel.contentView = first
        guard let origin = ShelfActionOrigin(first) else {
            suite.expect(false, "a visible Shelf need not have keyboard focus")
            return
        }
        panel.contentView = replacement
        guard let rebuilt = ShelfActionOrigin(replacement) else {
            suite.expect(false, "a rebuilt tile gets its own action origin")
            return
        }
        suite.expect(!origin.isCurrent && rebuilt.isCurrent && origin.sharesPresentation(with: rebuilt),
                     "a rebuilt tile can finish the click sequence but the detached tile cannot present a menu")
        panel.shelfPresentationID = UUID()
        suite.expect(!rebuilt.isCurrent && ShelfActionOrigin(replacement)?.sharesPresentation(with: rebuilt) == false,
                     "reopening the panel breaks a pending double-click even when the tile is reused")
    }
}
