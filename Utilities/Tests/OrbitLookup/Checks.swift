// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

let suite = TestSuite()
func trace(_ expected: [String], _ label: String) {
    suite.expect(events == expected, "\(label) produced \(events)")
    events.removeAll()
}
let worker = DispatchQueue.worker, main = DispatchQueue.main
let workspace = NSWorkspace.shared
let defaults = UserDefaults.standard
let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    .appendingPathComponent("App.app", isDirectory: true)
let installed = InstalledApps.InstalledApp(id: "path", bundleID: "app", url: url)
let first = NSRunningApplication(processIdentifier: 2, bundleIdentifier: "app")
let exact = NSRunningApplication(processIdentifier: 3, bundleIdentifier: "app", bundleURL: url)

extension CommandBarCatalog {
    static func checkRows() {
        let bar = FeatureStrings.commandBar(.enUS)
        let rows = quitEntries([.init(processIdentifier: 1, bundleIdentifier: "self"),
                                .init(processIdentifier: 7, bundleIdentifier: "app", localizedName: ""),
                                first, exact, .init(processIdentifier: 4, bundleIdentifier: nil)], bar: bar)
        suite.expect(rows.map(\.id) == ["quit.app", "quit.4"] && rows.map(\.countsUsage) == [true, false]
                     && rows.first?.confirmationPrompt == "Quit App?", "first eligible app and transient PID")
        workspace.runningApplications = [first]
        rows.last?.run(nil)
        rows.first?.run(nil)
        trace(["beep", "activate 2", "delay 0.12"], "recheck PID before activation")
        main.jobs.removeFirst()()
        trace(["quit 2"], "defer termination")

        let apps = [installed, .init(id: "self", bundleID: "self", url: url),
                    .init(id: "os", bundleID: "os", url: url, isSystem: true),
                    .init(id: "plain", bundleID: nil, url: url), .init(id: "skip", bundleID: "other", url: url)]
        func review() -> [CommandBarEntry] {
            uninstallEntries(apps, uninstallable: ["self", "os", "path", "plain"], bar: bar)
        }
        suite.expect(review().isEmpty, "uninstall requires opt-in")
        defaults.values["uninstall"] = "on"
        let choices = review()
        suite.expect(choices.map(\.stableKey) == ["uninstall.bundle.app", "uninstall.plain"]
                     && choices.allSatisfy { $0.needsPrompt && $0.revealPath == url.path && $0.keywords == "Other Name" },
                     "only scanned eligible apps lead to review, preserving browse order")
        for (query, id) in [("2+3", "math.result"), ("#fff to rgb", "color.result"),
                            ("#abc", "color.preview"), ("in 3 days", "date.result")] {
            let answer = answerEntry(for: query, bar: bar)
            suite.expect(answer?.id == id && answer?.isAnswer == true && answer?.countsUsage == false
                         && answerEntry(for: query, bar: bar, enabled: false) == nil, "answer \(id)")
            answer?.run(nil)
            trace(["copy " + (answer?.title ?? "")], "copy the displayed answer")
        }
    }

    static func checkScripts() {
        let bar = CommandBarService.shared
        let link = CommandBarLink(name: "echo", kind: .script, destination: "fixture")
        defaults.links = [link]
        bar.queryWhenRun = "echo"
        runScript(link)
        trace(["prefill echo "], "missing argument")
        bar.queryWhenRun = " echo A "
        bar.query = "echo A"
        runScript(link)
        suite.expect(bar.scriptRunner.pending == nil, "inline answer keeps the bar open")
        trace(["run A"], "full name")
        for change in ["actions", "category", "query", "unchanged"] {
            bar.mode = .search
            bar.activeCategory = .links
            bar.query = "echo A"
            runScript(link)
            trace(["run A"], "category call")
            if change == "actions" { bar.mode = .actions(entryID: "x") }
            if change == "category" { bar.activeCategory = nil }
            if change == "query" { bar.query += "B" }
            bar.scriptRunner.pending?(.init(text: "out"))
            trace(change == "unchanged" ? ["copy out", "hide"] : [], "script reply after \(change)")
        }
        bar.scriptRunner.cache = .init(text: "saved")
        runScript(link)
        trace(["copy saved", "hide"], "cached answer")
    }

    static func checkClipboard() {
        let link = "https://example.invalid/"
        let samples: [(String?, [String])] = [
            (nil, ["link invalid"]), (" \n", ["link invalid"]), ("plain", ["link invalid"]),
            (link, ["checkmark.circle same"]),
            (link + "?utm_source=x&utm_id=y#fragment", ["copy \(link)#fragment", "link removed utm_source, utm_id"])
        ]
        for (raw, expected) in samples {
            NSPasteboard.general.text = raw
            cleanClipboardURL()
            worker.jobs.removeFirst()()
            trace([], "no synchronous write")
            main.jobs.removeFirst()()
            trace(expected, "clean clipboard URL")
        }
    }
}

extension CommandBarService {
    func checkMatching() {
        workspace.runningApplications = [first, exact]
        cachedApps = [installed, installed]
        suite.expect(runningApplication(for: installed)?.processIdentifier == 3, "exact path beats fallback")
        workspace.runningApplications = [first]
        suite.expect(runningApplication(for: installed) == nil, "duplicate installation blocks fallback")
        cachedApps = []
        suite.expect(runningApplication(for: installed) == nil, "unknown installation blocks fallback")
        cachedApps = [installed]
        var dead = exact, helper = exact
        dead.isTerminated = true
        helper.activationPolicy = .accessory
        workspace.runningApplications = [dead, helper, first]
        suite.expect(runningApplication(for: installed)?.processIdentifier == 2, "skip dead and accessory apps")

        catalog = ["emoji.browse", "link.demo"].map {
            CommandBarEntry(id: $0, title: "", subtitle: "", icon: .symbol(""), run: { _ in })
        }
        emojiEntries = [row]
        disabledCache = [.emoji]
        hiddenCache = ["stable", "link.demo"]
        suite.expect(!categoryHasContent(.actions) && !categoryHasContent(.links) && !categoryHasContent(.emoji),
                     "hidden rows and disabled destinations do not expose chips")
        hiddenCache = []
        disabledCache = []
        suite.expect(categoryHasContent(.actions) && categoryHasContent(.links) && categoryHasContent(.emoji)
                     && categoryHasContent(.clipboard), "visible categories and bounded clipboard probe")
        workspace.frontmostApplication = .init(processIdentifier: 1, bundleIdentifier: "self")
        suite.expect(!categoryHasContent(.menus) && categoryHasContent(.windows), "skip own menus")
        Permissions.shared.accessibility = false
        suite.expect(!categoryHasContent(.windows) && categoryHasContent(.apps) && !categoryHasContent(.files),
                     "distinguish background sources from permission-gated chips")
        Permissions.shared.accessibility = true
    }

    func checkCaches() {
        defaults.values = ["scopes": "~/Old", "ignores": "temp\ntemp"]
        reloadFileSearchCaches()
        reloadFileSearchCaches()
        suite.expect(worker.jobs.count == 1 && fileIgnoreCache == CommandBarFileSearchSupport.shippedIgnores + ["temp"],
                     "identical preferences keep the pending scope resolution")
        defaults.values["scopes"] = "~"
        reloadFileSearchCaches()
        worker.jobs.removeLast()()
        worker.jobs.removeFirst()()
        main.jobs.removeFirst()()
        main.jobs.removeFirst()()
        suite.expect(fileScopeCache == ["/Fixture/Docs"], "late job cannot overwrite newer scopes")
        trace(["reset", "reset", "refresh"], "publish current generation once")
        defaults.values["ignores"] = ""
        reloadFileSearchCaches()
        disabledCache = [.files]
        reloadFileSearchCaches()
        worker.jobs.removeFirst()()
        main.jobs.removeFirst()()
        suite.expect(fileScopeCache.isEmpty && fileIgnoreCache.isEmpty, "disable invalidates an in-flight search")
        trace(["reset", "reset"], "no late refresh")
        isVisible = false
        disabledCache = []
        reloadFileSearchCaches()
        worker.jobs.removeFirst()()
        main.jobs.removeFirst()()
        trace(["reset"], "closed bar warms cache silently")
        suite.expect(fileScopeCache == ["/Fixture/Docs"], "warm scope cache")

        isVisible = true
        rebuildCatalog(index: false)
        rebuildCatalog()
        presentationID = 2
        MicMuteService.shared.warning = "partial"
        trace(["emoji", "index", "mic 2"], "reuse emoji and observe the current presentation once")
        defaults.values["tone"] = "changed"
        rebuildCatalog()
        isVisible = false
        rebuildCatalog(index: false)
        MicMuteService.shared.isMuted = true
        trace(["emoji", "index"], "change emoji inputs and stop observing on close")
    }

    func checkCapture() {
        func press(_ code: Int, _ modifiers: GlobalShortcutModifiers = []) {
            handleCaptureKey(keyCode: Int64(code), modifiers: modifiers)
        }
        press(kVK_Delete)
        mode = .capturingShortcut(entryID: row.id)
        press(kVK_ANSI_A)
        decision = .offer
        issue = "taken"
        press(kVK_ANSI_A, ["cmd"])
        suite.expect(aliasWarning == "taken", "local shortcut conflicts take precedence")
        issue = nil
        press(kVK_ANSI_A, ["cmd"])
        suite.expect(aliasWarning == "Conflict macOS", "capture cannot approve a takeover")
        runSelected()
        trace(["beep"], "capture remains open without saving on a conflict")
        decision = .save(true)
        press(kVK_ANSI_A, ["cmd"])
        trace(["rows.stable false", "stable set", "back"], "release takeover before registration")
        decision = .save(false)
        press(kVK_ANSI_A, ["cmd"])
        trace(["stable set", "back"], "retain existing takeover")
        for key in [kVK_Delete, kVK_ForwardDelete] {
            press(key)
            trace(["rows.stable false", "stable clear", "back"], "remove row shortcut")
        }
        press(kVK_Escape)
        mode = .capturingShortcut(entryID: "gone")
        press(kVK_ANSI_A, ["cmd"])
        trace(["back", "back"], "escape and disappeared rows leave capture")
    }

    func checkReturn() {
        runSelected()
        selectedEntry = nil
        query = "no matches"
        runSelected()
        suite.expect(query.isEmpty, "Return clears an unsuccessful search")
        mode = .argument(entryID: row.id)
        query = "11%"
        runSelected()
        query = "bad"
        runSelected()
        mode = .confirm(entryID: "missing")
        runSelected()
        mode = .confirm(entryID: row.id)
        runSelected()
        mode = .actions(entryID: row.id)
        runSelected()
        mode = .naming(entryID: row.id)
        runSelected()
        trace([row.id, "finish 10", "beep", "finish -1", "action", "name"], "mode-specific Return")
        mode = .uninstallReview(entryID: "app")
        for phase in [AppUninstaller.Phase.empty, .scanning, .results, .removing, .done] {
            AppUninstaller.shared.phase = phase
            runSelected()
        }
        mode = .uninstallHomebrewConfirm(entryID: "app")
        runSelected()
        trace(["review app", "done", "brew app"], "uninstall only advances from ready states")

        keyMonitor = 1
        keyUpMonitor = 2
        localClickMonitor = 3
        outsideClickMonitor = 4
        flagsMonitor = 5
        activationObserver = "observer"
        removeMonitors()
        removeMonitors()
        trace(["remove 1", "remove 2", "remove 3", "remove 4", "remove 5", "observer"], "ordered teardown once")
        suite.expect(!commandIsHeld && activationObserver == nil, "clear keyboard state")
    }
}

extension Controls {
    func checkBindings() {
        let binding = emojiShortcutBinding
        binding.wrappedValue = true
        suite.expect(pendingEmojiTakeOver == .commandBarEmojiDefault && !binding.wrappedValue,
                     "a conflict defers arming")
        SystemShortcutTakeover.approved = true
        binding.wrappedValue = true
        suite.expect(binding.wrappedValue, "an approved shortcut arms")
        binding.wrappedValue = false
        suite.expect(!binding.wrappedValue, "disable without asking")
        trace(["ack", "ack", "ack"], "each toggle acknowledges prior failure")

        let package = Package(id: "one")
        uninstaller.selectedHomebrewPackage = package
        homebrew.untrustedTap = "tap"
        homebrew.errorMessage = "failure"
        homebrew.operationStatus = Status(action: .install, package: package)
        _ = uninstallHomebrewStatus
        homebrew.operationStatus = Status(action: .uninstall, package: Package(id: "two"))
        _ = uninstallHomebrewStatus
        trace([], "unrelated operations cannot request trust")
        homebrew.operationStatus = Status(action: .uninstall, package: package)
        _ = uninstallHomebrewStatus
        uninstaller.homebrewCheckFailed = true
        _ = uninstallHomebrewStatus
        trace(["output", "tap", "retry"], "matching removal shows progress and failed checks take priority")
    }
}

OrbitLookupRegressionTests.run(suite)
CommandBarCatalog.checkRows()
CommandBarCatalog.checkScripts()
CommandBarCatalog.checkClipboard()
CommandBarService().checkMatching()
CommandBarService().checkCaches()
CommandBarService().checkCapture()
CommandBarService().checkReturn()
Controls().checkBindings()
suite.finish()
