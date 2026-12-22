// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Rebuilt by YQ Software Solutions on 2026-12-22. Group Dock preferences by feature.

import SwiftUI

struct DockSettings: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var availability = FeatureRuntime.shared
    @ObservedObject private var grants = Permissions.shared
    @AppStorage(DefaultsKey.dockPreviewEnabled) private var previews = false
    @AppStorage(DefaultsKey.spacesOrderEnabled) private var pinSpaces = false

    var body: some View {
        let copy = FeatureStrings.settingsPages(l10n.language)
        let hasPreview = AppFeature.dockPreview.isAvailable
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(copy.dockTitle).font(.title2.bold())
                    Text(copy.dockDescription).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if hasPreview {
                    DockHoverOptions(enabled: $previews)
                        .settingsSectionAnchor(.dock, cornerRadius: 16)
                }
                if AppFeature.dockClick.isAvailable {
                    DockClickOptions().settingsSectionAnchor(.dockClick, cornerRadius: 16)
                }
                if AppFeature.spacesOrder.isAvailable {
                    SettingsCard {
                        dockSwitch($pinSpaces, AppFeature.spacesOrder.symbolName,
                                   l10n.s.spacesOrderName, l10n.s.spacesOrderCaption) {
                            SpacesOrderHold.shared.syncWithPreferences()
                        }
                    }
                    .settingsSectionAnchor(.spacesOrder, cornerRadius: 16)
                }
                if hasPreview {
                    WindowPreviewsCard(sizeKey: DefaultsKey.previewSize,
                                       excludedAppsKey: DefaultsKey.windowPreviewExcludedApps)
                }
                if !grants.accessibility && FeatureVisibilitySupport.isPermissionNeeded(
                    on: .dock, activeFeatures: AppFeature.activeFeatures(using: .accessibility)) {
                    SettingsCard(title: l10n.s.permissionRequired) { PermissionRow(kind: .accessibility) }
                }
                if hasPreview && previews && !grants.screenRecording {
                    SettingsCard { PermissionRow(kind: .screenRecording) }
                }
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity).padding(22)
        }
        .toggleStyle(.switch)
    }
}

// Observe the persisted value so changes from a settings import also reach the service.
@MainActor
private func dockSwitch(_ selection: Binding<Bool>, _ icon: String, _ title: String,
                        _ detail: String, unavailable: Bool = false,
                        changed: @escaping () -> Void = {}) -> some View {
    SettingsRow(symbol: icon, title: title, caption: detail) {
        Toggle(title, isOn: selection)
            .labelsHidden()
            .disabled(unavailable)
            .onChange(of: selection.wrappedValue) { changed() }
    }
}

private struct DockClickOptions: View {
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.dockClickHide) private var hide = false
    @AppStorage(DefaultsKey.dockClickMinimize) private var minimise = false
    @AppStorage(DefaultsKey.dockClickCycleWindows) private var cycle = false

    var body: some View {
        let text = l10n.s
        SettingsCard(title: FeatureStrings.hub(l10n.language).titleDockClick) {
            dockSwitch($minimise, "dock.arrow.down.rectangle", text.dockClickMinimize, text.dockClickMinimizeCaption) {
                if minimise { hide = false }
                sync()
            }
            dockSwitch($hide, "eye.slash", text.dockClickHide, text.dockClickHideCaption) {
                if hide { minimise = false }
                sync()
            }
            dockSwitch($cycle, "arrow.triangle.2.circlepath", text.dockClickCycleWindows,
                       text.dockClickCycleWindowsCaption, changed: sync)
        }
    }

    private func sync() { DockClickService.shared.syncWithPreferences() }
}

private struct DockHoverOptions: View {
    @Binding var enabled: Bool
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var grants = Permissions.shared
    @ObservedObject private var service = DockPreviewService.shared
    @AppStorage(DefaultsKey.dockPreviewCurrentSpaceOnly) private var local = false
    @AppStorage(DefaultsKey.dockPreviewQuitAppOnClose) private var quit = false
    @AppStorage(DefaultsKey.dockPreviewKeepDockVisible) private var hold = false
    @AppStorage(DefaultsKey.dockPreviewOrderByCreation) private var chronological = false
    @State private var expanded = false

    var body: some View {
        let text = l10n.s
        SettingsCard(title: text.dockPreviewName) {
            dockSwitch($enabled, "dock.rectangle", text.dockPreviewEnable, caption, changed: sync)
            if enabled {
                DockAppSelection(service: service)
                dockSwitch($local, "rectangle.3.group", text.switcherCurrentSpaceOnly,
                           text.dockPreviewCurrentSpaceOnlyCaption, changed: sync)
                DockPreviewAppearance()
                dockSwitch($quit, "xmark.circle", text.dockPreviewQuitAppOnClose, text.dockPreviewQuitAppOnCloseCaption)
                DisclosureGroup(isExpanded: $expanded) {
                    dockSwitch($hold, "dock.rectangle", text.dockPreviewKeepDockVisible,
                               text.dockPreviewKeepDockVisibleCaption,
                               unavailable: !hold && !DockAutohideHold.isSupported, changed: sync)
                        .padding(.top, 6)
                    dockSwitch($chronological, "clock.arrow.circlepath", text.dockPreviewOrderByCreation,
                               text.dockPreviewOrderByCreationCaption)
                } label: {
                    Text(FeatureStrings.recorder(l10n.language).moreOptions).font(.subheadline.weight(.medium))
                }
            }
        }
    }

    private func sync() { service.syncWithPreferences() }

    private var caption: String {
        let text = l10n.s
        if enabled {
            if !grants.accessibility { return "\(text.permissionRequired): \(text.permissionAccessibility)" }
            if !grants.screenRecording { return "\(text.permissionRequired): \(text.permissionScreenRecording)" }
            if case .dockUnavailable = service.blockedReason { return text.dockPreviewDockUnavailable }
        }
        return text.dockPreviewEnableCaption
    }
}

private struct DockAppSelection: View {
    @ObservedObject var service: DockPreviewService
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.dockPreviewAppScope) private var scope = DockPreviewAppFilter.Scope.all

    private var selection: Binding<DockPreviewAppFilter.Scope> {
        Binding(get: { scope }, set: { scope = $0; service.syncWithPreferences() })
    }

    var body: some View {
        let names = FeatureStrings.quitProtection(l10n.language)
        let copy = FeatureStrings.windowPreviewExclusions(l10n.language)
        SettingsRow(symbol: "app.dashed", title: names.appScope) {
            Picker(names.appScope, selection: selection) {
                Text(names.allApps).tag(DockPreviewAppFilter.Scope.all)
                Text(names.selectedOnly).tag(DockPreviewAppFilter.Scope.selectedOnly)
                Text(names.allExceptSelected).tag(DockPreviewAppFilter.Scope.allExceptSelected)
            }.labelsHidden().fixedSize()
        }
        if scope != .all {
            AppBundleList(title: names.exceptions, caption: copy.dockAppScopeCaption,
                          addTitle: copy.addButton, removeLabel: copy.removeButton,
                          bundleIDs: Array(service.appFilter.bundleIDs), reachesEveryApp: true,
                          onAdd: { update($0, true) }, onRemove: { update($0, false) })
                .padding(.leading, settingsRowTextInset)
        }
    }

    private func update(_ id: String, _ included: Bool) {
        DockPreviewAppFilter.setSelected(included, bundleID: id)
        service.syncWithPreferences()
    }
}

private struct DockPreviewAppearance: View {
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(DefaultsKey.liquidGlassEnabled) private var glass = false
    @AppStorage(DefaultsKey.dockPreviewBackgroundOpacity) private var alpha = 1.0
    @AppStorage(DefaultsKey.dockPreviewOpenDelay) private var delay = DockPreviewSupport.defaultOpenDelayMilliseconds

    private static let milliseconds: NumberFormatter = {
        let limits = DockPreviewSupport.openDelayMillisecondsRange
        let input = NumberFormatter()
        input.usesGroupingSeparator = false
        input.numberStyle = .none
        input.minimum = NSNumber(value: limits.lowerBound)
        input.maximum = NSNumber(value: limits.upperBound)
        return input
    }()

    private func normalised<T>(_ stored: Binding<T>, _ sanitise: @escaping (T) -> T) -> Binding<T> {
        Binding(get: { sanitise(stored.wrappedValue) }, set: { stored.wrappedValue = sanitise($0) })
    }

    var body: some View {
        let text = l10n.s
        let interval = normalised($delay, DockPreviewSupport.sanitizedOpenDelay(milliseconds:))
        let opacity = normalised($alpha, DockPreviewSupport.sanitizedBackgroundOpacity)
        let systemMaterial = HUDBackdrop.drawsLiquidGlass(enabled: glass, reduceTransparency: reduceTransparency)
        SettingsRow(symbol: "timer", title: text.dockPreviewOpenDelay, caption: text.dockPreviewOpenDelayCaption) {
            HStack(spacing: 6) {
                TextField("", value: interval, formatter: Self.milliseconds).textFieldStyle(.roundedBorder).frame(width: 64)
                Stepper("", value: interval, in: DockPreviewSupport.openDelayMillisecondsRange, step: 50).labelsHidden()
                Text(verbatim: "ms").foregroundStyle(.secondary)
            }
        }
        SettingsRow(symbol: "circle.lefthalf.filled", title: text.dockPreviewBackgroundOpacity,
                    caption: systemMaterial ? text.dockPreviewBackgroundOpacityGlassCaption : text.dockPreviewBackgroundOpacityCaption) {
            HStack(spacing: 8) {
                Slider(value: opacity, in: DockPreviewSupport.backgroundOpacityRange, step: 0.05).frame(width: 140)
                Text("\(Int((100 * opacity.wrappedValue).rounded()))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .trailing)
            }
            .disabled(systemMaterial)
        }
    }
}
