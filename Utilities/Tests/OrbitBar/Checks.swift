// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

extension Host {
    static func check(_ suite: TestSuite) {
        let main = DispatchQueue.main, worker = DispatchQueue.worker
        func completeScan() { worker.drain(); main.drain() }

        suite.run("prompt presentation") {
            let bar = Host()
            bar.rowShortcuts = ["confirm": 1, "input": 2]
            bar.entriesByStableKey = ["confirm": Entry(key: "confirm", needsPrompt: true),
                                      "input": Entry(key: "input", keepsBarOpen: true)]
            AppFeature.disabled = [.commandBar]
            bar.runRow(withStableKey: "confirm")
            bar.show(promptingFor: nil)
            suite.expect(bar.events.isEmpty, "an unavailable launcher leaves the panel untouched")
            AppFeature.disabled = []
            bar.runRow(withStableKey: "confirm")
            suite.expect(bar.events == ["exit", "claim", "begin", "preferences", "paste", "refresh",
                                        "ascii", "position", "monitor", "focus"]
                         && bar.query.isEmpty && TextSnippetService.visible,
                         "review cleanup and keyboard ownership precede field setup")
            bar.events = []
            bar.runRow(withStableKey: "input")
            suite.expect(!bar.events.contains("claim"), "reopening retains the keyboard")
            bar.events = []
            main.drain()
            suite.expect(bar.events == ["home", "refresh", "run input"], "only the latest prompt hydrates")
            bar.runRow(withStableKey: "confirm")
            bar.hide()
            bar.events = []
            main.drain()
            suite.expect(bar.events.isEmpty, "a close cancels pending hydration")
        }

        suite.run("presentation styles") {
            let bar = Host(), panel = bar.panel
            bar.presentation = .island
            bar.islandHost = NSPanel()
            bar.present(panel, reopening: false)
            suite.expect(bar.events == ["islandMonitor", "islandFocus"] && !panel.isVisible, "island owns input")
            bar.islandHost = nil
            bar.present(panel, reopening: true)
            suite.expect(bar.presentation == .window && panel.isVisible && panel.keyCount == 1,
                         "missing host uses the regular window")
            bar.presentation = .droplet
            bar.dropSource = .zero
            panel.alphaValue = 0
            bar.events = []
            bar.present(panel, reopening: false)
            bar.present(panel, reopening: true)
            suite.expect(bar.events == ["monitor", "hang", "focus", "monitor", "focus"]
                         && panel.alphaValue == 0 && CommandBarDroplet.landings.count == 1,
                         "keyboard works before landing and reopening does not replay the drop")
            CommandBarDroplet.landings.removeFirst()(0.25)
            suite.expect(panel.alphaValue == 1 && panel.keyCount == 2 && panel.fade == 0.25
                         && bar.events.last == "focus", "landing returns focus and fades content")
            bar.present(panel, reopening: false)
            bar.hide()
            CommandBarDroplet.landings.removeFirst()(0)
            suite.expect(panel.keyCount == 2, "a late landing cannot take focus after closing")

            bar.show(promptingFor: nil)
            suite.expect(CommandBarDroplet.landings.count == 1 && bar.isVisible,
                         "claiming the keyboard on first open does not suppress the drop")
            bar.presentation = .window
            CommandBarDroplet.landings.removeFirst()(0.1)
            suite.expect(panel.keyCount == 2, "switching styles invalidates an outstanding landing")
            main.drain()
        }

        suite.run("cold launch and binding changes") {
            let bar = Host()
            let key = "app.test"
            bar.rowShortcuts[key] = 1
            bar.runRow(withStableKey: key)
            bar.runRow(withStableKey: key)
            suite.expect(worker.pending.count == 1 && !bar.isVisible, "repeated shortcuts share one silent scan")
            completeScan()
            suite.expect(!bar.appsLoading && NSSound.count == 1 && worker.pending.isEmpty,
                         "unchanged empty scan retries once and beeps")
            InstalledApps.found = [key, "app.system"]
            bar.runRow(withStableKey: key)
            worker.drain()
            bar.rowShortcuts[key] = 2
            main.drain()
            suite.expect(bar.events == ["rebuild"] && bar.uninstallableAppIDs == [key],
                         "a rebind discards the old key but still updates both hidden caches")
            NSWorkspace.frontmostApplication = bar.running
            bar.runRow(withStableKey: key)
            suite.expect(bar.running.hides == 1 && bar.events == ["rebuild"], "a failed hide never relaunches")
            WindowServerSupport.owner = 7
            bar.runRow(withStableKey: key)
            suite.expect(bar.events.last == "finish " + key, "a buried window comes forward")
            WindowServerSupport.owner = 42
            bar.openHome()
            bar.runRow(withStableKey: key)
            suite.expect(bar.events.suffix(2) == ["hide", "finish " + key] && bar.running.hides == 1,
                         "an open bar closes itself before launching")
            NSWorkspace.frontmostApplication = nil

            let cold = Host()
            cold.rowShortcuts[key] = 1
            cold.runRow(withStableKey: key)
            completeScan()
            suite.expect(cold.events == ["rebuild", "finish " + key], "a cold launch rebuilds before retry")
            cold.openHome()
            cold.events = []
            cold.loadAppsIfNeeded(for: cold.presentationID)
            completeScan()
            suite.expect(cold.events.isEmpty, "identical data leaves typing undisturbed")
            UserDefaults.disabled = [.uninstallerCommandBarEnabled]
            cold.loadAppsIfNeeded(for: cold.presentationID)
            cold.openHome()
            completeScan()
            suite.expect(cold.events == ["begin", "rebuild", "refresh"] && cold.uninstallableAppIDs.isEmpty,
                         "a changed uninstall set refreshes the newer visible home")
            UserDefaults.disabled = []
            cold.loadAppsIfNeeded(for: cold.presentationID)
            AppFeature.disabled = [.commandBar]
            completeScan()
            suite.expect(!cold.appsLoading && cold.uninstallableAppIDs.isEmpty,
                         "disabling during enumeration discards the result")
            AppFeature.disabled = []
        }

        suite.run("script restrictions") {
            let bar = Host()
            bar.rowShortcuts["script"] = 1
            bar.entriesByStableKey["script"] = Entry(key: "script", needsPrompt: true)
            bar.hiddenCache = ["script"]
            bar.runRow(withStableKey: "script")
            bar.hiddenCache = []
            bar.disabled = [.links]
            bar.runRow(withStableKey: "script")
            suite.expect(CommandBarCatalog.scripts.isEmpty && bar.events.isEmpty, "hidden and disabled scripts stop")
            bar.disabled = []
            bar.runRow(withStableKey: "script")
            suite.expect(CommandBarCatalog.scripts == ["script"] && bar.events.isEmpty,
                         "a permitted direct script runs without a prompt")
        }

        suite.run("settings language and deferred rows") {
            let bar = Host()
            bar.disabled = [.macSettings]
            bar.loadMacSettingsIfNeeded(for: bar.presentationID)
            suite.expect(worker.pending.isEmpty, "disabled panes skip enumeration")
            bar.rowShortcuts["macsettings.en"] = 1
            bar.runRow(withStableKey: "macsettings.en")
            main.drain()
            bar.events = []
            bar.loadMacSettingsIfNeeded(for: bar.presentationID)
            bar.loadMacSettingsIfNeeded(for: bar.presentationID)
            L10n.language = "de"
            completeScan()
            suite.expect(bar.events == ["index", "run macsettings.en"] && bar.macSettingsLanguage == "en",
                         "the requested language and prompt survive one coalesced scan without extra refresh")
            bar.disabled = []
            bar.loadMacSettingsIfNeeded(for: bar.presentationID)
            bar.openHome()
            bar.events = []
            completeScan()
            suite.expect(bar.events == ["index", "refresh"] && bar.macSettingsEntries == ["macsettings.de"],
                         "the next home inherits the changed language")
            bar.loadMacSettingsIfNeeded(for: bar.presentationID)
            suite.expect(worker.pending.isEmpty, "an indexed language is reused")
            L10n.language = "en"
            bar.loadMacSettingsIfNeeded(for: bar.presentationID)
            bar.hide()
            bar.events = []
            completeScan()
            suite.expect(bar.events == ["index"], "hidden panes are cached without repaint")
        }

        suite.run("process lifetime") {
            let bar = Host()
            bar.openHome()
            UserDefaults.disabled = [.killProcessCommandBarEnabled]
            bar.loadKillProcessEntries(for: bar.presentationID)
            suite.expect(main.pending.isEmpty, "the preference gates process access")
            UserDefaults.disabled = []
            bar.loadKillProcessEntries(for: bar.presentationID)
            bar.loadKillProcessEntries(for: bar.presentationID)
            suite.expect(main.pending.count == 1, "only one refresh is pending")
            bar.openHome()
            bar.events = []
            KillProcessService.shared.immediate = true
            main.drain()
            suite.expect(KillProcessService.shared.requests == 2, "a newer home gets a fresh process request")
            suite.expect(bar.events == ["index", "refresh"] && !bar.killProcessEntriesLoading
                         && bar.killProcessEntries == ["alpha", "omega"], "a stale scan can retry synchronously")
            KillProcessService.shared.immediate = false
            bar.loadKillProcessEntries(for: bar.presentationID)
            bar.hide()
            bar.events = []
            main.drain()
            suite.expect(bar.events.isEmpty && !bar.killProcessEntriesLoading, "closed home drops process rows")
        }
    }
}

let suite = TestSuite()
OrbitBarRegressionTests.run(suite)
Host.check(suite)
suite.finish()
