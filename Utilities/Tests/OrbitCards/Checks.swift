// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

func expect(_ expected: [String], line: UInt = #line) {
    precondition(events == expected, "line \(line) expected \(expected), saw \(events)")
}

extension MonitorPanelConfig {
    static func displays() {
        let page = Self()
        reset()
        _ = page.displaysCard
        expect(["enable"])
        changes["enable"]!(false, true)
        expect(["enable", "sync"])

        page.brightnessEnabled = true
        page.brightness.displayControlFailure = "offline"
        page.brightness.displays = [
            Display(id: 0, label: "A", isActive: false, audio: 1),
            Display(id: 1, label: "B", isActive: true, audio: 2),
            Display(id: 2, label: "C", isActive: true, audio: nil)
        ]
        page.displayVolumeKeys = true
        page.brightnessOptionsExpanded = true
        reset()
        _ = page.displaysCard
        expect(["enable", "A", "B", "speaker-B", "C", "offline", "keysToggle", "settings", "volumeToggle"])
        page.brightness.displays = []
        page.brightness.displayControlFailure = nil
        page.step = .half
        reset()
        _ = page.displaysCard
        precondition(events.last == "grant")
        page.step = .standard
        page.brightness.brightnessOSDSupported = true
        page.displayVolume = true
        reset()
        _ = page.displaysCard
        expect(["enable", "keysToggle", "settings", "osdToggle", "volumeToggle", "volumeKeysToggle", "volumeKeys", "grant"])
        for key in ["keysToggle", "osdToggle", "volumeKeysToggle"] {
            events = []
            changes[key]!(false, true)
            changes[key]!(true, false)
            expect(["permission", "sync", "sync"])
        }
        events = []
        changes["volumeToggle"]!(false, true)
        expect(["sync"])
        page.permissions.accessibility = true
        reset()
        _ = page.displaysCard
        precondition(!events.contains("grant"))
    }

    static func panel() {
        let page = Self()
        AppFeature.hidden = [.mixer, .monitorGPU, .connectedDevices]
        reset()
        _ = page.rowLayout
        expect(["system", "temperatures", "cpuLabel", "memorySection", "monitorItemUptime",
                "power", "powerSystem", "powerAdapter", "monitorShowPeripheralBattery"])
        switches["cpuLabel"]!.wrappedValue = false
        page.showSystem = false
        page.graphCPU = false
        reset()
        _ = page.itemTiles(for: .system)
        expect(["temperatures:false:", "cpuLabel:false:perCore", "memorySection:false:monitorGraphsSection",
                "monitorItemUptime:false:"])
        precondition(!switches["cpuLabel"]!.wrappedValue)
        switches["perCore"]!.wrappedValue = false
        precondition(!page.sysCPUCores)
        AppFeature.hidden = [.monitorGPU, .monitorCPU]
        PowerSampler.hasInternalBattery = true
        reset()
        _ = page.rowLayout
        expect(["system", "memorySection", "monitorItemUptime", "title", "power", "powerSystem", "powerAdapter",
                "batteryCharge", "powerBattery", "title", "moreOptions", "monitorShowBatteryTemperature",
                "powerHealth", "end", "monitorShowPeripheralBattery", "mixer"])
        reset()
        _ = page.itemTiles(for: .power)
        expect(["powerSystem:true:monitorGraphsSection", "powerAdapter:true:", "batteryCharge:true:monitorGraphsSection",
                "powerBattery:true:", "title:true:", "monitorShowBatteryTemperature:true:", "powerHealth:true:",
                "monitorShowPeripheralBattery:true:"])
        PanelSectionID.visible = [.network, .disk]
        reset()
        _ = page.rowLayout
        expect(["network", "monitorItemNetSpeed", "networkApps", "monitorItemNetTotals", "networkIPAddresses",
                "monitorItemNetTest", "disk", "monitorItemDiskUsage", "monitorItemDiskActivity", "monitorItemDiskSMART",
                "monitorItemDiskProtection", "monitorItemDiskTools"])
        switches["monitorItemDiskSMART"]!.wrappedValue = false
        precondition(!page.diskSMART && page.diskUsage)
        reset()
        _ = page.itemTiles(for: .network)
        _ = page.itemTiles(for: .disk)
        expect(["monitorItemNetSpeed:true:monitorGraphsSection", "networkApps:true:", "monitorItemNetTotals:true:",
                "networkIPAddresses:true:", "monitorItemNetTest:true:", "monitorItemDiskUsage:true:",
                "monitorItemDiskActivity:true:monitorGraphsSection", "monitorItemDiskSMART:true:",
                "monitorItemDiskProtection:true:", "monitorItemDiskTools:true:"])
        precondition(!switches["monitorItemDiskSMART"]!.wrappedValue)
        AppFeature.hidden = []
    }

    static func packages() {
        let page = Self()
        var pkg = HomebrewPackage(kind: .formula, name: "sample", displayName: "Sample")
        reset()
        _ = page.packageDetail(pkg)
        expect(["homebrewVersion=-", "homebrewDescription=formula", "button"])
        precondition(page.pendingAction == nil)
        buttons[0]()
        precondition(page.pendingAction?.action == .install && page.pendingAction?.package == pkg)
        pkg.installedVersion = "1"
        reset()
        _ = page.packageDetail(pkg)
        expect(["homebrewVersion=1", "homebrewDescription=formula", "destructive"])
        for versions in [[], ["1", "1.1"]] {
            pkg.update = HomebrewPackageUpdate(kind: .formula, name: pkg.name, installedVersions: versions,
                                               currentVersion: "2", isPinned: false)
            reset()
            _ = page.packageDetail(pkg)
            expect([versions.isEmpty ? "homebrewVersion=1" : "homebrewVersion=1, 1.1", "homebrewLatestVersion=2",
                    "homebrewDescription=formula", "button", "destructive"])
            buttons[0]()
            precondition(page.pendingAction?.action == .upgrade && page.pendingAction?.package == pkg)
            buttons[1]()
            precondition(page.pendingAction?.action == .uninstall && page.pendingAction?.package == pkg)
        }
        page.homebrew.isBusy = true
        reset()
        _ = page.packageDetail(pkg)
        precondition(events.last == "running" && buttons.isEmpty)
    }

    static func shortcuts() {
        var page = Self()
        page.availableRoles = [
            Role(id: "up", group: .keys, feature: .brightness, isKeyboardBrightness: true),
            Role(id: "down", group: .keys, feature: .brightness, isKeyboardBrightness: true),
            Role(id: "more", group: .tools, feature: .brightness, isKeyboardBrightness: false),
            Role(id: "less", group: .tools, feature: .brightness, isKeyboardBrightness: false),
            Role(id: "other", group: .tools, feature: .windowLayout, isKeyboardBrightness: false),
            Role(id: "solo", group: .keys, feature: .commandBar, isKeyboardBrightness: false)
        ]
        page.expandedFeatures = [.keys: [.brightness], .tools: [.windowLayout]]
        reset()
        _ = page.featureRows(.radialMenu, in: .tools)
        _ = page.featureRows(.commandBar, in: .keys)
        _ = page.featureRows(.brightness, in: .keys)
        _ = page.featureRows(.brightness, in: .tools)
        _ = page.featureRows(.windowLayout, in: .tools)
        expect(["radial", "solo-single", "header-2", "keyboard", "up", "down", "header-2",
                "header-3", "left", "right", "other-space"])
        page.expandedFeatures[.tools] = [.brightness]
        reset()
        _ = page.featureRows(.brightness, in: .tools)
        expect(["header-2", "display", "more", "less"])

        page.availableRoles.append(Role(id: "mixed", group: .tools, feature: .brightness, isKeyboardBrightness: true))
        reset()
        _ = page.featureRows(.brightness, in: .tools)
        expect(["header-3", "more", "less", "mixed"])

        let entry = CommandBarEntry(title: "Example", stableKey: "id")
        reset()
        _ = page.shortcutField(for: entry, shortcut: nil)
        precondition(buttons.isEmpty && recorder?.emptyTitle == "appShortcutRecord")
        recorder!.invalidAction()
        precondition(page.message == "Example: shortcutInvalid")
        recorder!.recordingChanged(false)
        precondition(page.message != nil)
        recorder!.captureAction(.reserved)
        precondition(page.pendingTakeOver?.1 == .reserved && page.message == nil && events.isEmpty)
        recorder!.recordingChanged(true)
        precondition(page.pendingTakeOver == nil)
        recorder!.notCapturedAction()
        precondition(page.message == "Example: shortcutNotCaptured")
        recorder!.captureAction(.custom)
        precondition(page.message == nil)
        page.service.refusedRowShortcutKeys = ["id"]
        _ = page.shortcutField(for: entry, shortcut: .custom)
        precondition(recorder?.emptyTitle == nil)
        recorder!.clearAction()
        precondition(page.message == "Example: failed")
        buttons[0]()
        expect(["id-save", "button", "id-clear", "id-clear"])
    }

    static func scrolling() {
        let page = Self()
        page.invertVertical = true
        page.horizontalScrollEnabled = true
        reset()
        _ = page.scrollCard
        expect(["invertVerticalScroll", "invertHorizontalScroll", "scrollHorizontalName", "modifier",
                "scrollActiveNow", "exceptions"])
        events = []
        switches["invertVerticalScroll"]!.wrappedValue = false
        changes["invertVerticalScroll"]!(true, false)
        switches["scrollHorizontalName"]!.wrappedValue = false
        changes["scrollHorizontalName"]!(true, false)
        expect(["sync", "permission", "sync"])
        AppFeature.hidden = [.scrollInverter]
        page.scrollZoomEnabled = true
        reset()
        _ = page.scrollCard
        expect(["scrollHorizontalName", "exceptions"])
    }
}

MainActor.assumeIsolated {
    MonitorPanelConfig.displays()
    MonitorPanelConfig.panel()
    MonitorPanelConfig.packages()
    MonitorPanelConfig.shortcuts()
    MonitorPanelConfig.scrolling()
    print("OrbitCards passed all seven settings routines")
}
