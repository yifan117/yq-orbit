// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

let suite = TestSuite()
OrbitSearchRegressionTests.run(suite)
let defaults = UserDefaults.standard, queue = DispatchQueue.main, workspace = NSWorkspace.shared
func trace(_ expected: [String], _ message: String) {
    suite.expect(events == expected, "\(message), got \(events)")
    events.removeAll()
}

suite.run("catalogue") {
    typealias Disk = Volume.URL
    Disk.total = 100
    Disk.free = 19
    for (estimate, expected) in [(nil, 19), (-1, 0), (0, 0), (121, 121)] as [(Int64?, UInt64)] {
        Disk.important = estimate
        let result = Volume.readBootVolumeSpace()
        suite.expect(result?.total == 100 && result?.free == expected, "prefer the reported estimate and clamp below zero")
    }
    Disk.important = nil
    Disk.free = nil
    suite.expect(Volume.readBootVolumeSpace() == nil, "no free estimate")
    Disk.free = 5
    for capacity in [nil, 0, -1] as [Int?] {
        Disk.total = capacity
        suite.expect(Volume.readBootVolumeSpace() == nil, "missing or invalid total")
    }
    Disk.total = 100
    Disk.fails = true
    suite.expect(Volume.readBootVolumeSpace() == nil, "read failure")

    let app = URL(fileURLWithPath: "/Applications/Demo.APP", isDirectory: true)
    let rows = CommandBarCatalog.uninstallSelectionEntries
    suite.expect(rows([app], false).isEmpty, "disabled")
    defaults.values["uninstall"] = true
    for urls in [[], [app, app], [app.deletingPathExtension()], [URL(fileURLWithPath: "/Elsewhere/A.app", isDirectory: true)]] {
        suite.expect(rows(urls, false).isEmpty, "skip invalid Finder selections")
    }
    trace([], "no inspection before eligibility")
    UninstallerSupport.allowed = false
    suite.expect(rows([app], false).isEmpty, "uninstaller veto")
    UninstallerSupport.allowed = true
    let selection = rows([app], true)
    guard selection.count == 1, let row = selection.first, case .needsPermission = row.trouble,
          case .appIcon(let path) = row.icon else { return suite.expect(false, "permission row") }
    suite.expect(row.title == "Supprimer Demo.app" && row.keywords == "Remove Demo.app"
                 && row.revealPath == path && path == app.path && row.uninstallAppURL == app,
                 "one display suffix stripped and original path retained")
    trace(["inspect", "inspect"], "inspect each eligible app once")

    CommandBarCatalog.applyBrightness(percent: 35)
    trace(["refresh"], "refresh missing route")
    NSEvent.mouseLocation = CGPoint(x: 99, y: 99)
    BrightnessService.shared.displays = [.init(id: 7)]
    queue.fire(0.7)
    trace(["set 7 0.35 true"], "retry follows original screen")
    CommandBarCatalog.applyBrightness(percent: 0)
    CommandBarCatalog.applyBrightness(percent: 0, display: 8)
    trace(["beep", "beep"], "missing pointer and failed retry do not try another screen")
}

suite.run("shortcut and learning") {
    let bar = CommandBarService()
    defaults.values = ["enabled": true, "disabled": "emoji"]
    bar.syncEmojiShortcut()
    trace(["release"], "disabled sources never inspect system shortcuts")
    defaults.values["disabled"] = ""
    bar.syncEmojiShortcut()
    bar.syncEmojiShortcut()
    trace(["check", "enabled", "release", "release"], "conflict releases the key and writes the switch once")
    suite.expect(bar.emojiShortcutSwitchedOff && !bar.emojiShortcutRegistrationFailed, "sticky reason")
    defaults.values["enabled"] = true
    SystemShortcutTakeover.consent = true
    bar.syncEmojiShortcut()
    suite.expect(!bar.emojiShortcutSwitchedOff && bar.emojiShortcutRegistrationFailed, "registration refusal")
    bar.emojiHotkey.succeeds = true
    bar.syncEmojiShortcut()
    suite.expect(!bar.emojiShortcutRegistrationFailed, "registration recovered")
    trace(["check", "register", "check", "register"], "agreed takeover")

    let thumb = CommandBarEntry(id: "emoji.👍", title: "thumb", subtitle: "", icon: .symbol("hand"), run: { _ in })
    defaults.values["tone"] = "medium"
    let menu = bar.skinToneActions(for: thumb)
    suite.expect(menu.map(\.title) == ["👍", "👍🏻", "👍🏼", "👍🏾", "👍🏿"], "omit just the saved tone in picker order")
    bar.mode = .actions
    bar.query = "action"
    bar.savedQuery = " :thumb\n"
    menu.last?.run()
    trace(["usage", "habits", "hide", "👍🏿"], "learn before hiding and type the one-off choice afterwards")
    let saved = CommandBarQueryHabits.decode(defaults.string(forKey: "habits"))
    suite.expect(bar.queryMemory.boost(query: "thumb", id: thumb.id) > 0 && !saved.isEmpty
                 && saved == bar.queryHabitStore.store && defaults.string(forKey: "tone") == "medium",
                 "saved search and base identity are retained")
    bar.recordUsage(of: thumb)
    trace(["usage"], "hidden shortcuts only update counts")
    suite.expect(bar.usageCache[thumb.id]?.count == 2 && bar.queryMemoryStep == 1, "single visible pick")
    bar.isVisible = true
    bar.mode = .argument
    bar.queryBeforeCompletion = ":ok"
    bar.recordUsage(of: thumb)
    suite.expect(bar.queryMemory.boost(query: "ok", id: thumb.id) > 0, "typed prefix outranks argument and saved query")
    trace(["usage", "habits"], "visible argument")
    let editor = NSTextView()
    bar.mode = .search
    bar.panel = Panel(firstResponder: editor)
    bar.query = "🧮+1"
    bar.selectedEntry = CommandBarEntry(id: "answer", title: "2", subtitle: "", icon: .symbol("sum"),
                                        isAnswer: true, reusableExpression: "2", countsUsage: false, run: { _ in })
    bar.recordUsage(of: bar.selectedEntry!)
    trace([], "ephemeral answers never affect learning")
    bar.completeSelection()
    suite.expect(editor.range == nil && bar.query == "2", "never replace a stale editor")
    bar.query = "🧮+1"
    editor.string = bar.query
    bar.completeSelection()
    suite.expect(editor.range == NSRange(location: 0, length: 4) && editor.string == "2", "native UTF-16 replacement")
}

suite.run("presentation and paste") {
    let bar = CommandBarService()
    bar.scheduleAnswerRefresh(for: bar.presentationID)
    let old = bar.presentationID
    bar.presentationID = UUID()
    bar.presentationLifecycle.beginHome(bar.presentationID)
    bar.presentationLifecycle.completeHomeHydration(bar.presentationID, isVisible: true)
    bar.scheduleAnswerRefresh(for: bar.presentationID)
    suite.expect(queue.jobs.count == 1 && bar.pendingAnswerRefresh == bar.presentationID, "reopening inherits the timer")
    queue.fire(0.03)
    trace(["catalog", "results"], "one rebuild before reranking")
    bar.isVisible = false
    bar.scheduleAnswerRefresh(for: old)
    queue.fire(0.03)
    suite.expect(bar.pendingAnswerRefresh == nil && events.isEmpty, "hidden bar drains without refreshing")
    bar.isVisible = true
    bar.pendingPaste = Request()
    bar.savedHistoryCount = 12
    let history = ClipboardHistoryService.shared
    for pid in [0, 42, -1] as [pid_t] {
        workspace.frontmostApplication = NSRunningApplication(pid)
        bar.rememberPasteTarget(for: bar.presentationID)
        suite.expect(bar.pasteTarget == nil && bar.savedHistoryCount == nil && history.reads.isEmpty, "invalid paste PID")
    }
    trace(["cancel", "cancel", "cancel"], "cancel pending picks even without a destination")
    bar.pendingPaste = nil
    workspace.frontmostApplication = NSRunningApplication(99)
    bar.rememberPasteTarget(for: old)
    bar.rememberPasteTarget(for: bar.presentationID)
    history.reads.removeLast()(20)
    history.reads.removeLast()(10)
    suite.expect(bar.savedHistoryCount == 20 && bar.pasteTarget?.pid == 99, "ignore late count from old opening")
    bar.rememberPasteTarget(for: bar.presentationID)
    bar.isVisible = false
    history.reads.removeLast()(30)
    suite.expect(bar.savedHistoryCount == nil, "hidden bar ignores baseline")
    history.isRunning = true
    bar.rememberPasteTarget(for: bar.presentationID)
    suite.expect(bar.pasteTarget?.pid == 99 && history.reads.isEmpty, "capture supplies its own baseline")
    bar.clipboardEnabled = false
    bar.rememberPasteTarget(for: bar.presentationID)
    suite.expect(bar.pasteTarget == nil, "disabled source clears old target")
}

suite.run("running applications") {
    let bar = CommandBarService()
    let app = NSRunningApplication(11), helper = NSRunningApplication(12), other = NSRunningApplication(13)
    let url = URL(fileURLWithPath: "/Fixture/../Demo.app", isDirectory: true)
    app.bundleURL = url
    helper.activationPolicy = .accessory
    helper.bundleIdentifier = "hidden"
    other.bundleIdentifier = "regular"
    workspace.runningApplications = [app, helper, other]
    bar.rebuildRunningEntries()
    suite.expect(bar.quitEntries == [11, 13] && bar.appEntries == ["regular", "/Demo.app"]
                 && bar.uninstallEntries == ["two"], "independent identities and regular app order")
    trace(["index"], "index once")
    workspace.runningApplications = [app]
    bar.uninstallEntries = []
    bar.rebuildRunningEntries(index: false, apps: false)
    suite.expect(bar.quitEntries == [11] && bar.uninstallEntries == ["two"]
                 && bar.appEntries.contains("regular") && events.isEmpty, "deferred indexing preserves app rows")
    bar.restart(app, at: url)
    workspace.exit(helper)
    queue.fire(0.12)
    trace(["hide", "activate", "terminate"], "unrelated exit cannot relaunch")
    suite.expect(bar.restartURL == url && bar.restartPID == 11, "await termination even after acceptance")
    workspace.exit(app)
    workspace.exit(app)
    queue.fire(60)
    trace(["reopen"], "one relaunch after confirmed exit")
    NSRunningApplication.permitsTermination = false
    bar.restart(app, at: url)
    queue.fire(0.12)
    workspace.exit(app)
    queue.fire(60)
    trace(["hide", "activate", "terminate", "beep"], "refusal cancels observation")
    NSRunningApplication.permitsTermination = true
    bar.restart(app, at: url)
    queue.fire(0.12)
    queue.fire(60)
    workspace.exit(app)
    trace(["hide", "activate", "terminate"], "timeout never relaunches")
    suite.expect(bar.restartObserver == nil && bar.restartPID == nil && queue.jobs.isEmpty, "clean restart state")
}
suite.run("title construction") {
    let titles = Titles()
    func build(_ id: String, answer: Bool = false, icon: CommandBarEntry.Icon = .symbol("sum")) {
        _ = titles.titleView(CommandBarEntry(id: id, title: "Été", subtitle: "",
                                             icon: icon, isAnswer: answer, run: { _ in }))
    }
    build("number", answer: true)
    build("colour", answer: true, icon: .color(ColorValue()))
    build("plain")
    titles.service.offsets = [0, 2]
    build("match")
    suite.expect(titles.service.lookups == ["plain", "match"], "only ordinary titles request highlight offsets")
}
suite.finish()
