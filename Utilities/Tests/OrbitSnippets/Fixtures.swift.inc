// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

final class Placement {
    enum Layout { case list, cards }
    enum DefaultsKey {
        static let clipboardHistoryWindowX = "x", clipboardHistoryWindowY = "y"
    }
    final class UserDefaults {
        static let standard = UserDefaults()
        var saved: [String: Double] = [:]
        func object(forKey key: String) -> Any? { saved[key] }
        func double(forKey key: String) -> Double { saved[key] ?? 0 }
    }
    struct NSScreen {
        let visibleFrame: NSRect
        static let pointerFrame = NSRect(x: -900, y: -100, width: 900, height: 400)
        static let pointerVisibleFrame = NSRect(x: -880, y: -60, width: 880, height: 320)
        static let screens = [NSScreen(visibleFrame: pointerVisibleFrame),
                              NSScreen(visibleFrame: NSRect(x: 0, y: 0, width: 1200, height: 800))]
    }
    enum ClipboardShelfPanel { static let historyLevel = 42 }
    final class NSPanel {
        enum Style { case resizable, titled }
        enum Color { case clear, windowBackgroundColor }
        var level = 0, styleMask: Set<Style> = [.resizable, .titled]
        var isOpaque = true, backgroundColor = Color.windowBackgroundColor
        var frames: [NSRect] = []
        var applying: (() -> Void)?
        func setFrame(_ frame: NSRect, display: Bool, animate: Bool) {
            applying?()
            if display && !animate { frames.append(frame) }
        }
    }

    var quickLayout = Layout.cards, adjustingPanelFrame = false
    func preferredPanelSize(visibleFrame: NSRect) -> NSSize {
        NSSize(width: 400, height: visibleFrame.height > 400 ? 380 : 240)
    }
    // POSITION

    func check(_ suite: TestSuite) {
        let panel = NSPanel()
        panel.applying = { suite.expect(self.adjustingPanelFrame, "frame writes suppress geometry observers") }
        let prefs = UserDefaults.standard
        prefs.saved = ["x": 900, "y": 700]
        position(panel)
        suite.expect(panel.frames == [NSRect(x: -892, y: -92, width: 884, height: 304)],
                     "cards span the full display but respect visible height")
        suite.expect(panel.styleMask == [.titled] && !panel.isOpaque && panel.backgroundColor == .clear
                     && panel.level == 42 && !adjustingPanelFrame, "transparent non-resizable shelf")
        quickLayout = .list
        position(panel)
        suite.expect(panel.frames.last == NSRect(x: 800, y: 420, width: 400, height: 380),
                     "restore and clamp using the saved display's size")
        suite.expect(panel.styleMask == [.titled, .resizable] && panel.isOpaque
                     && panel.backgroundColor == .windowBackgroundColor && !adjustingPanelFrame,
                     "switching to a list restores resizing and opacity")
        for origin in [["x": 100.0], ["x": 2000, "y": 0], ["x": Double.nan, "y": 0]] {
            prefs.saved = origin
            position(panel)
            suite.expect(panel.frames.last == NSRect(x: -640, y: -34, width: 400, height: 240),
                         "unusable origin falls back to pointer display with top clearance")
        }
        suite.expect(panel.frames.count == 5 && !adjustingPanelFrame, "one immediate frame per placement")
    }
}

final class Paste {
    struct Mark { let id: Int, url: URL }
    struct MoveResult: Equatable { let moved: Int, failed: Int }
    var operationGeneration = 3, moveInProgress = true, moveProgress: Int? = 1
    var marked: [Mark] = [], markedChangeCount = 19
    var lastResult: MoveResult?
    var events: [String] = []
    func refreshPanel() { events.append(lastResult == nil ? "clear" : "result") }
    func scheduleResultDismiss() { events.append("dismiss") }
    // FINISH

    func check(_ suite: TestSuite) {
        let paths = ["a", "b", "c", "a"].map { URL(fileURLWithPath: "/fixture/" + $0, isDirectory: false) }
        marked = paths.enumerated().map { Mark(id: $0.offset, url: $0.element) }
        finishPaste(generation: 2, moved: 4, failed: 0, stillCut: [])
        suite.expect(operationGeneration == 3 && moveInProgress && moveProgress == 1 && marked.count == 4
                     && events.isEmpty && lastResult == nil, "stale completion has no effect")
        finishPaste(generation: 3, moved: 1, failed: 3, stillCut: [paths[2], paths[0], paths[0]])
        suite.expect(operationGeneration == 4 && !moveInProgress && moveProgress == nil,
                     "completion retires progress callbacks")
        suite.expect(marked.map(\.id) == [0, 2, 3] && markedChangeCount == 19,
                     "keep original marks in order, including duplicate URLs")
        suite.expect(lastResult == MoveResult(moved: 1, failed: 3) && events == ["result", "dismiss"],
                     "publish the partial result before dismissal")
        finishPaste(generation: 3, moved: 1, failed: 0, stillCut: [])
        suite.expect(marked.count == 3 && events.count == 2, "duplicate completion cannot clear retry marks")
        let empty = Paste()
        empty.marked = marked
        empty.finishPaste(generation: 3, moved: 0, failed: 0, stillCut: [])
        suite.expect(empty.events == ["clear"] && empty.marked.isEmpty && empty.markedChangeCount == 0,
                     "no result clears marks without scheduling dismissal")
    }
}

let suite = TestSuite()
Placement().check(suite)
Paste().check(suite)
suite.finish()
