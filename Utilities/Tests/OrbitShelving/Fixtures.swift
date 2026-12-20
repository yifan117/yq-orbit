// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: In-memory tile and history fixtures.

import AppKit

enum ShelfTooltipLeafKind { case file, image, note, link }
enum ShelfFileResolution {
    struct Candidate {
        let id: UUID
        let url: URL
        let bookmark: Data?
    }
}

final class ShelfFixture {
    var items: [Item] = []
    var expandedBatches: Set<UUID> = []
    var selection: Set<UUID> = []
    var pinnedIDs: Set<UUID> = []
    let icon = NSImage(size: NSSize(width: 1, height: 1))
    func symbol(_ name: String) -> NSImage { icon }
    func batchItem(id: UUID, children: [Item]) -> Item {
        Item(id: id, payload: .batch(children), title: "group", icon: icon, isImage: false)
    }

    func check() {
        func note(_ title: String) -> Item {
            Item(payload: .text(title), title: title, icon: icon, isImage: false)
        }
        let a = note("a"), b = note("b"), c = note("c")
        let pile = batchItem(id: a.id, children: [a, b])
        let root = batchItem(id: UUID(), children: [pile, c])
        items = [root]
        expandedBatches = [root.id]
        selection = [a.id, c.id]
        precondition(visibleItems(in: items).map(\.title) == ["group", "group", "c"])
        precondition(selectedItems(in: items).map(\.title) == ["group", "a", "c"])
        precondition(item(withID: a.id, in: items)?.isBatch == true)
        precondition(dragItems(for: [pile, root, b]).map(\.title) == ["a", "b", "c"])
        let changed = Item(id: b.id, payload: .text("new"), title: "new", icon: icon, isImage: false)
        replaceItem(changed)
        precondition(dragItems(for: items).map(\.title) == ["a", "new", "c"])
        let d = note("d")
        var rows = items
        precondition(merge([d], into: pile.id, in: &rows))
        precondition(dragItems(for: rows).map(\.title) == ["a", "new", "d", "c"])
        pinnedIDs = [root.id]
        var removed: [Item] = []
        removeItems([pile.id], from: &rows, removed: &removed)
        precondition(rows == [c] && removed.count == 1 && removed.first?.leafCount == 3)
        precondition(pinnedIDs.contains(c.id) && expandedBatches.isEmpty)
    }
}

struct ClipboardHistoryEntry {
    let id = UUID()
    var isPinned = false
    var copiedAt = Date.distantPast
}

final class HistoryFixture {
    var entries: [ClipboardHistoryEntry] = []
    var saves = 0
    func save() { saves += 1 }
    var historyIsRunning = true
    var historyPanelWasKey = false
    var candidates: Set<String> = ["other", "blocked"]
    let lookup: Set<String> = ["blocked"]
    let ownBundleID: String? = "local"
    static func frontmostBundleID() -> String? { "other" }

    func check() {
        let first = ClipboardHistoryEntry(), second = ClipboardHistoryEntry()
        let pinned = ClipboardHistoryEntry(isPinned: true)
        entries = [first, pinned, second]
        touch([UUID()])
        precondition(saves == 0)
        touch([second.id, pinned.id, second.id, first.id])
        precondition(saves == 1 && entries.map(\.id) == [pinned.id, second.id, first.id])
        precondition(Set(entries.map(\.copiedAt)).count == 1 && entries[0].copiedAt != .distantPast)

        let explicit = sourceSinceLastCheck(declared: " writer ", remote: false,
                                            historyPanelIsKey: true, historyPanelClosing: false)
        precondition(explicit.excluded && explicit.bundleID == "writer" && !explicit.fromHistoryPanel)
        let panel = sourceSinceLastCheck(declared: String(repeating: "é", count: 128), remote: false,
                                         historyPanelIsKey: false, historyPanelClosing: true)
        precondition(!panel.excluded && panel.fromHistoryPanel && panel.bundleID == nil)
        let remote = sourceSinceLastCheck(declared: "blocked", remote: true,
                                          historyPanelIsKey: false, historyPanelClosing: false)
        precondition(remote.excluded && remote.bundleID == nil)
        let own = sourceSinceLastCheck(declared: "local", remote: false,
                                       historyPanelIsKey: false, historyPanelClosing: false)
        precondition(own.bundleID == nil && !own.excluded && !own.fromHistoryPanel)
    }
}
