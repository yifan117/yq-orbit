// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026. Rebuild remembered window filtering.

import AppKit

enum SwitcherWindowSelection {
    static func contains(_ selected: SwitcherItem, in current: [SwitcherItem]) -> Bool {
        if current.contains(where: { $0.id == selected.id }) { return true }
        return selected.isAppEntry && current.contains { $0.pid == selected.pid }
    }

    static func excludesFrontmostApp(pid: pid_t, regularBundleIdentifier: String?,
                                     remembered: WindowEnumerator.WindowList) -> Bool {
        let rules = SwitcherAppRule.rules(
            storedValue: UserDefaults.standard.dictionary(forKey: DefaultsKey.switcherAppRules))
        guard !rules.isEmpty else { return false }
        // A regular app identifies itself even before its first window arrives.
        // An embedded helper's windows use the host app's rule.
        let bundleIdentifier = regularBundleIdentifier ?? remembered.items.first {
            $0.windowOwnerPID == pid || $0.pid == pid
        }.flatMap { remembered.bundleIdentifiers[$0.pid] }
        return SwitcherSupport.hidesApp(bundleIdentifier: bundleIdentifier, appRules: rules)
    }

    static func select(
        remembered: WindowEnumerator.WindowList,
        scope: SwitcherSessionScope,
        frontmostPID: pid_t,
        focusedWindowID: CGWindowID?,
        displayScope: WindowEnumerator.DisplayScope?
    ) -> WindowEnumerator.WindowList {
        let defaults = UserDefaults.standard
        let rules = SwitcherAppRule.rules(storedValue: defaults.dictionary(forKey: DefaultsKey.switcherAppRules))
        let windowlessMode = SwitcherWindowlessApps.mode(
            storedValue: defaults.string(forKey: DefaultsKey.switcherWindowlessApps),
            takeOverSystemShortcuts: defaults.bool(forKey: DefaultsKey.switcherTakeOverSystemShortcuts))
        // A real window prevents a duplicate app entry even if subsequent
        // Space or display filtering leaves that window out of this session.
        var candidates: [SwitcherAppCandidate] = []
        var windowOwners = Set<pid_t>()
        for item in remembered.items {
            if item.isAppEntry {
                candidates.append(SwitcherAppCandidate(pid: item.pid,
                                                       bundleIdentifier: remembered.bundleIdentifiers[item.pid]))
            } else {
                windowOwners.insert(item.pid)
            }
        }
        let admitted = SwitcherSupport.windowlessAppPIDs(
            mode: windowlessMode, candidates: candidates, pidsWithWindows: windowOwners,
            pidsWithWithheldWindows: [], desktopAppBundleIdentifier: Defaults.finderBundleIdentifier,
            appRules: rules)
        let windowlessPIDs = Set(admitted)
        let currentSpaceOnly = defaults.bool(forKey: DefaultsKey.switcherCurrentSpaceOnly)
        let showFullscreen = defaults.object(forKey: DefaultsKey.switcherShowFullscreenWindows) as? Bool ?? true
        let minimizedPlacement = WindowSwitchMinimizedPlacement(
            rawValue: defaults.string(forKey: DefaultsKey.switcherMinimizedPlacement) ?? "") ?? .normal
        let treatHiddenAsMinimized = defaults.bool(forKey: DefaultsKey.switcherTreatHiddenAppsLikeMinimized)
        let mergeWindows = defaults.bool(forKey: DefaultsKey.switcherMergeTabs)
        let groupByApp = scope == .allApps && mergeWindows
        let preservesGroupedWindows = SwitcherSupport.preservesGroupedWindowsDuringEnumeration(
            allApps: scope == .allApps,
            mergeWindowsByApp: mergeWindows,
            simpleMode: defaults.bool(forKey: DefaultsKey.switcherSimpleMode))
        var eligible: [SwitcherItem] = []
        for item in remembered.items {
            let bundle = remembered.bundleIdentifiers[item.pid]
            if SwitcherSupport.hidesApp(bundleIdentifier: bundle, appRules: rules) { continue }
            if item.isAppEntry && !windowlessPIDs.contains(item.pid) { continue }
            if currentSpaceOnly && item.isOnHiddenSpace {
                guard showFullscreen, let id = item.windowID,
                      remembered.nativeFullscreenWindowIDs.contains(id) else { continue }
            }
            eligible.append(item)
        }
        let sessionItems = SwitcherSupport.windowsForSession(eligible, scope: scope, frontmostPID: frontmostPID)
        var stack: [CGWindowID] = []
        var hiddenSpaceIDs = Set<CGWindowID>()
        for item in sessionItems {
            guard let id = item.windowID else { continue }
            stack.append(id)
            if item.isOnHiddenSpace { hiddenSpaceIDs.insert(id) }
        }
        let frontToBack = WindowUseTracker.FrontToBack(windows: stack, apps: [])
        var list = WindowEnumerator.selectWindows(
            sessionItems,
            maximumCount: 48,
            windowlessApps: windowlessMode,
            groupByApp: groupByApp,
            minimizedPlacement: minimizedPlacement,
            treatHiddenAppsLikeMinimized: treatHiddenAsMinimized,
            showFullscreenWindows: showFullscreen,
            preservingGroupedWindows: preservesGroupedWindows,
            currentSpaceOnly: currentSpaceOnly,
            windowsOnly: scope == .allWindows,
            scopedToFrontmostPID: scope == .frontmostApp ? frontmostPID : nil,
            displayScope: displayScope,
            frontToBack: frontToBack,
            isOnHiddenSpace: { hiddenSpaceIDs.contains($0) },
            resolveSource: { items in
                SwitcherSupport.sessionSourceItem(
                    frontmostPID: frontmostPID,
                    focusedWindowID: focusedWindowID,
                    items: items)
            })
        list.activationSnapshot = remembered.activationSnapshot
        return list
    }
}
