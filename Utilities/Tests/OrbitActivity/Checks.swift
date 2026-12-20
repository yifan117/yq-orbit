// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions.

func menuReads(_ suite: TestSuite) {
    let island = Island()
    let main = DispatchQueue.main
    let worker = island.menuSpaceQueue
    let workspace = NSWorkspace.shared
    island.readMenuSpace()
    suite.expect(island.results == [nil] && worker.jobs.isEmpty, "no owner withdraws clearance synchronously")
    workspace.menuBarOwningApplication = .init(processIdentifier: 41)
    island.readMenuSpace()
    island.readMenuSpace()
    suite.expect(worker.jobs.count == 1 && main.delayed.first?.0.seconds == 0.30,
                 "only one measurement and timeout are outstanding")
    worker.runNext()
    suite.expect(NotchMenuBarSpace.reads.first! == (41, 600, 31) && main.jobs.count == 1 && island.results.count == 1,
                 "the worker gets primary screen height and the excluded window, then publishes on main")
    main.expire()
    suite.expect(island.results == [nil, nil] && island.menuSpaceReading, "timeout clears space without overlapping reads")
    main.runNext()
    suite.expect(island.results.last == 41 && !island.menuSpaceReading, "a late current measurement restores space")

    island.readMenuSpace()
    worker.runNext()
    workspace.menuBarOwningApplication = .init(processIdentifier: 52)
    main.runNext()
    suite.expect(worker.jobs.count == 1 && island.results.count == 3 && main.delayed.first!.1.isCancelled,
                 "a changed menu owner discards the old reply, cancels timeout and retries")
    main.expire()
    island.menuSpaceGeneration += 1
    main.expire()
    worker.runNext()
    main.runNext()
    suite.expect(island.results.count == 3 && worker.jobs.count == 1, "invalidated layouts reject timeout and reply")
    island.menuSpaceTimer = nil
    worker.runNext()
    main.runNext()
    main.expire()
    suite.expect(!island.menuSpaceReading && worker.jobs.isEmpty && island.results.count == 3,
                 "stopping during a read clears the busy state without retrying")
    island.menuSpaceTimer = true
    island.panel = nil
    NSApp.isActive = true
    workspace.menuBarOwningApplication = nil
    NSScreen.screens = []
    island.readMenuSpace()
    worker.runNext()
    main.runNext()
    suite.expect(NotchMenuBarSpace.reads.last! == (77, 700, -1) && island.results.last == 77,
                 "active Settings can measure its own menus with no window or screen list")
}

func sectionKeys(_ suite: TestSuite) {
    let island = Island()
    func key(_ code: UInt16, _ flags: NSEvent.Flags = []) -> Bool {
        island.handleSectionKey(NSEvent(keyCode: code, modifierFlags: flags))
    }
    suite.expect(!key(48), "closed gallery leaves Tab alone")
    island.showingSections = true
    island.panel?.firstResponder = NSTextView()
    suite.expect(!key(36) && !key(48) && !key(125), "marked text owns Return, Tab and arrows")
    island.panel?.firstResponder = nil
    island.highlightedSection = .music
    suite.expect(!key(48, [.shift, .command]) && !key(125, .shift) && key(48, .shift)
                 && island.highlightedSection == .timer, "only Shift-Tab wraps backwards")
    suite.expect(key(48) && key(125) && island.highlightedSection == .files && key(124)
                 && island.highlightedSection == .timer, "Tab wraps, then arrows follow two columns")
    island.sectionQuery = "t"
    island.filteredSections = [.system, .timer]
    suite.expect(!key(123) && !key(124) && key(125) && island.highlightedSection == .system
                 && key(126) && island.highlightedSection == .timer, "query editing keeps horizontal arrows")
    suite.expect(key(76) && island.selections == [.timer], "keypad Enter selects the match")
    island.filteredSections = []
    suite.expect(key(36) && island.selections == [.timer] && key(125) && island.highlightedSection == .timer
                 && key(48) && island.highlightedSection == nil, "empty results swallow navigation without a stale selection")
}

func swipes(_ suite: TestSuite) {
    let island = Island()
    let music = NotchMusicService.shared
    let body = NSEvent(scrollingDeltaX: -45)
    var header = body
    header.locationInWindow.y = 95
    suite.expect(island.handleGesture(body) && music.skips == [true]
                 && island.handleGesture(header) && island.steps == [false], "player body skips, header pages")
    island.expandedGeometry.headerRowHeight = 0
    header.scrollingDeltaX = 40
    suite.expect(island.handleGesture(header) && island.steps == [false, true], "headerless top inset pages backwards")
    island.panel?.contentView = NSScrollView()
    suite.expect(!island.handleGesture(body), "native scrolling keeps horizontal motion")
    island.panel?.contentView = NSControl()
    suite.expect(!island.handleGesture(header), "controls own even header input")
    island.panel?.contentView = NotchActivationButton()
    var partial = body
    partial.scrollingDeltaX = -24
    var finish = partial
    finish.phase = [.changed]
    finish.timestamp = 1.1
    finish.locationInWindow = header.locationInWindow
    suite.expect(!island.handleGesture(partial) && island.handleGesture(finish) && music.skips == [true, true],
                 "a swipe entering the header retains its original track target")
    _ = island.handleGesture(partial)
    island.showingSections = true
    suite.expect(!island.handleGesture(finish) && music.skips.count == 2, "a covered player loses its queued skip")
    island.showingSections = false
    _ = island.handleGesture(partial)
    var outside = body
    outside.locationInWindow.x = -1
    suite.expect(!island.handleGesture(outside) && !island.handleGesture(finish), "leaving the surface resets travel")
    island.expanded = false
    suite.expect(island.handleGesture(NSEvent(scrollingDeltaY: -1, hasPreciseScrollingDeltas: false,
                                              isDirectionInvertedFromDevice: false)) && island.expanded,
                 "inverted wheel input opens the collapsed strip")
    suite.expect(island.handleGesture(NSEvent(scrollingDeltaY: -16)) && !island.expanded,
                 "vertical motion on the player closes the island")
}

let suite = TestSuite()
menuReads(suite)
sectionKeys(suite)
swipes(suite)
suite.finish()
