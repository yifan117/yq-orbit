// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Exercise clipboard history through the generated service hosts.

import Foundation

enum OrbitHistoryRegressionTests {
    static func run(_ suite: TestSuite) {
        pins(suite)
        paste(suite)
        image(suite)
        search(suite)
    }

    private static func pins(_ suite: TestSuite) {
        let history = ClipboardPreviewContract.Service()
        let first = ClipboardHistoryEntry(text: "first", pinnedAt: .distantPast)
        let second = ClipboardHistoryEntry(text: "second", pinnedAt: .distantPast)
        let recent = ClipboardHistoryEntry(text: "recent")
        let stale = ClipboardHistoryEntry(text: "old", copiedAt: .distantPast)
        var current = stale
        current.text = "revised"
        current.note = "keep me"
        let rows = [first, second, recent, current]
        history.setEntries(rows)
        history.latestPasteboardEntry = current
        history.encodedHistoryByteLimit = 1
        history.togglePin(stale)
        suite.expect(history.entries == rows && history.latestPasteboardEntry == current,
                     "a refused pin restores both ordering and preview")
        history.encodedHistoryByteLimit = ClipboardHistoryEditing.maxEncodedHistoryBytes
        history.togglePin(stale)
        suite.expect(history.entries.map(\.id) == [current, first, second, recent].map(\.id)
                     && history.latestPasteboardEntry?.isPinned == true
                     && history.latestPasteboardEntry?.text == "revised",
                     "pinning uses the live row and keeps manual pin order")
        history.togglePin(stale)
        suite.expect(history.entries.map(\.id) == [first, second, current, recent].map(\.id)
                     && history.entries[2].copiedAt > current.copiedAt
                     && history.entries[2].note == current.note && history.latestPasteboardEntry == history.entries[2],
                     "unpinning refreshes age at the head of recent history without losing notes")
    }

    private static func paste(_ suite: TestSuite) {
        typealias Host = ClipboardFeatureTests.QuickPasteHost
        let previous = Host.host
        defer { Host.host = previous }
        let entry = ClipboardHistoryEntry(text: "  selected row\n")
        func opened() -> Host {
            let host = Host()
            let target = Host.App(isTerminated: false, processIdentifier: 748)
            host.pasteTargetApp = target
            host.plainPasteTargetPID = target.processIdentifier
            host.frontmost = target
            host.entries = [entry]
            host.captureState.didBaseline()
            host.panel?.isVisible = true
            host.holdsDelayedWork = true
            return host
        }

        let blockers: [(String, (Host) -> Void)] = [
            ("missing baseline", { $0.captureState.restart() }),
            ("pending copy", { $0.copyInFlight = true }),
            ("attached sheet", { $0.panel?.attachedSheet = Host.Panel() })
        ]
        for (reason, block) in blockers {
            let host = opened()
            block(host)
            host.pasteQuickEntryAsPlainText(entry, presentation: host.quickWindowPresentationID)
            suite.expect(host.events == ["beep"] && host.pendingPlainPaste == nil && host.pasteTargetApp != nil,
                         "\(reason) blocks plain paste before dismissal")
        }
        let stale = opened()
        stale.pasteQuickEntryAsPlainText(entry, presentation: stale.quickWindowPresentationID)
        stale.panel?.isVisible = false
        stale.shelfDidLeave()
        stale.lastChangeCount += 1
        stale.runDelayedWork()
        suite.expect(stale.events == ["hide", "beep"] && stale.finishPlainPaste == nil,
                     "a newer observed count blocks the temporary write even before a provider read")

        let valid = opened()
        valid.pasteQuickEntryAsPlainText(entry, presentation: valid.quickWindowPresentationID)
        valid.panel?.isVisible = false
        valid.shelfDidLeave()
        valid.runDelayedWork()
        valid.finishPlainPaste?()
        suite.expect(valid.pastedText == entry.text && valid.pasteTargetPIDs == [748]
                     && valid.copiedCardIDs.isEmpty, "plain paste preserves whitespace without a persistent copy")

        let cancelled = opened()
        cancelled.pasteQuickEntryAsPlainText(entry, presentation: cancelled.quickWindowPresentationID)
        cancelled.panel?.isVisible = false
        cancelled.shelfDidLeave()
        cancelled.runDelayedWork()
        cancelled.pendingPlainPaste?.cancel()
        cancelled.finishPlainPaste?()
        suite.expect(cancelled.events == ["hide", "plain", "beep"] && cancelled.pasteTargetPIDs.isEmpty,
                     "cancellation remains effective while the temporary provider is pending")

        let ordinary = opened()
        ordinary.panel?.isVisible = false
        ordinary.trusted = false
        ordinary.paste(ordinary.frontmost)
        ordinary.paste(ordinary.frontmost)
        ordinary.trusted = true
        ordinary.paste(ordinary.frontmost)
        ordinary.clipboardCount += 1
        ordinary.runDelayedWork()
        suite.expect(ordinary.events == ["activate", "prompt", "activate", "beep", "activate"],
                     "ask once, then reject a superseded ordinary copy after permission is granted")
        ordinary.paste(ordinary.frontmost)
        ordinary.runDelayedWork()
        suite.expect(ordinary.pasteTargetPIDs == [748], "the next unchanged copy reaches its original target once")
    }

    private static func image(_ suite: TestSuite) {
        typealias Editor = ClipboardHistoryImageEditorTests
        let savedDirectory = Editor.ClipboardImageStore.directory
        let failures = Editor.NSSound.failures
        defer {
            Editor.ClipboardImageStore.directory = savedDirectory
            Editor.NSSound.failures = failures
        }
        let host = Editor.Host()
        let invalid = ClipboardHistoryEntry(text: "", kind: .image, imageFile: "../outside.png")
        Editor.ClipboardImageStore.directory = nil
        host.editImage(invalid)
        Editor.ClipboardImageStore.directory = URL(fileURLWithPath: "/fixture", isDirectory: true)
        host.editImage(invalid)
        waitUntil { Editor.NSSound.failures > failures }
        suite.expect(!host.hidden && Editor.NSSound.failures == failures + 1,
                     "no store is silent and an invalid stored name fails without dismissing history")
    }

    private static func search(_ suite: TestSuite) {
        let history = ClipboardPreviewContract.Service()
        let row = ClipboardHistoryEntry(text: String(repeating: "x", count: ClipboardHistoryEntry.indexCharacters)
                                        + " hiddenword")
        history.setEntries([row])
        var callbacks: [String] = []
        let initial = history.filteredEntries(matching: "hiddenword") { callbacks.append("cancelled") }
        history.cancelSearch(on: .quick)
        _ = history.filteredEntries(matching: "hiddenword") {
            if Thread.isMainThread && history.filterCache[.quick]?.result == [row] { callbacks.append("current") }
        }
        _ = history.filteredEntries(matching: "absent", surface: .commandBar) { callbacks.append("unchanged") }
        suite.expect(initial.isEmpty && history.deferredSearchWork.count == 2,
                     "suffix matches wait for the complete document on each surface")
        waitUntil { history.deferredSearchWork.isEmpty }
        suite.expect(callbacks == ["current"] && history.deferredSearchWork.isEmpty
                     && history.filterCache[.commandBar]?.result == [],
                     "only the replacement query publishes, on main, and an unchanged ranking retires silently")
    }

    private static func waitUntil(_ done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 3)
        while !done() && Date() < deadline { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005)) }
    }
}
