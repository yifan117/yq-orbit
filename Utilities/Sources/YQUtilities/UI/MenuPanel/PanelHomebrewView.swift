// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share package confirmation copy and group installed packages once.

import AppKit
import SwiftUI

struct PanelPackagePrompt {
    let title: String
    let message: String
    let button: String
    let destructive: Bool

    init(_ request: HomebrewPendingAction, strings s: Strings) {
        func named(_ format: String) -> String {
            request.package.map { String(format: format, $0.displayName) } ?? ""
        }
        destructive = request.action == .uninstall
        switch request.action {
        case .install:
            title = s.homebrewConfirmInstallTitle
            message = named(s.homebrewConfirmInstallBodyFormat)
            button = s.homebrewInstall
        case .uninstall:
            title = s.homebrewConfirmUninstallTitle
            message = named(s.homebrewConfirmUninstallBodyFormat)
            button = s.homebrewUninstall
        case .upgrade:
            title = s.homebrewConfirmUpgradeTitle
            message = named(s.homebrewConfirmUpgradeBodyFormat)
            button = s.homebrewUpgrade
        case .upgradeAll:
            title = s.homebrewConfirmUpgradeAllTitle
            message = s.homebrewConfirmUpgradeAllBody
            button = s.homebrewUpgradeAll
        case .updateHomebrew:
            title = s.homebrewConfirmUpdateHomebrewTitle
            message = s.homebrewConfirmUpdateHomebrewBody
            button = s.homebrewUpdateHomebrew
        }
    }

    @MainActor
    func confirmed(cancel: String) -> Bool {
        NSAlert.confirmAboveIsland(title, message: message, action: button, destructive: destructive, cancel: cancel)
    }
}

struct PanelHomebrewView: View {
    private static let packageListTopID = "panel-homebrew-package-list-top"

    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var homebrew = HomebrewManager.shared
    @Environment(\.notchPresentation) private var inNotch
    @State private var query = ""
    @State private var searchKind: HomebrewPackageKind = .cask
    @State private var mode: PanelHomebrewMode = .search
    @State private var filter: PanelHomebrewFilter = .all
    @State private var pendingAction: HomebrewPendingAction?

    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if homebrew.brewPath == nil {
                missingState
            } else {
                modePicker
                shellSetupCard
                if mode == .search {
                    searchControls
                    packageList(homebrew.searchResults,
                                emptyText: searchEmptyText,
                                isLoading: homebrew.isSearching
                                    || (!homebrew.searchResults.isEmpty && homebrew.isLoadingPopularity))
                } else {
                    let packages = homebrew.installed
                    let groups = Dictionary(grouping: packages, by: \.kind)
                    installedControls(total: packages.count, casks: groups[.cask]?.count ?? 0,
                                      formulas: groups[.formula]?.count ?? 0)
                    packageList(filteredInstalled(packages, groups: groups),
                                emptyText: l10n.s.homebrewNoPackages,
                                isLoading: homebrew.isLoadingInstalled)
                }
                errorBanner
                detailCard
            }
            operationCard
        }
        .onAppear {
            if homebrew.installed.isEmpty {
                homebrew.refreshInstalled()
            }
        }
        .onChange(of: query) { _, _ in resetContextSelection() }
        .onChange(of: mode) { _, _ in resetContextSelection() }
        .onChange(of: filter) { _, _ in resetContextSelection() }
        .onChange(of: searchKind) { _, _ in resetContextSelection() }
        .onDisappear {
            PanelInteractionState.shared.isPresentingPopoverModal = false
        }
        .confirmationDialog(confirmationTitle,
                            isPresented: confirmationPresented,
                            titleVisibility: .visible) {
            if let pendingAction {
                let prompt = PanelPackagePrompt(pendingAction, strings: l10n.s)
                Button(prompt.button, role: prompt.destructive ? .destructive : nil) {
                    run(pendingAction)
                }
            }
            Button(l10n.s.uninstallerCancel, role: .cancel) {
                dismissConfirmation()
            }
        } message: {
            if let pendingAction {
                Text(PanelPackagePrompt(pendingAction, strings: l10n.s).message)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            OrbitHeading(title: l10n.s.homebrewName, symbol: "shippingbox", compact: true)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 21, height: 21)
                    .background(.primary.opacity(0.07), in: Circle())
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(OrbitPress())
            .help(l10n.s.uninstallerCancel)
        }
    }

    private var missingState: some View {
        VStack(spacing: 10) {
            Image(systemName: "shippingbox")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.secondary)
            Text(l10n.s.homebrewMissingTitle)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
            Text(l10n.s.homebrewMissingBody)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                homebrew.openHomebrewInstaller()
            } label: {
                Label(l10n.s.homebrewInstallHomebrew, systemImage: "terminal")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            Text(homebrew.didOpenInstaller ? l10n.s.homebrewInstallHomebrewOpened : l10n.s.homebrewInstallHomebrewCaption)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let error = homebrew.errorMessage, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.orange)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                homebrew.refreshInstalled()
            } label: {
                Label(l10n.s.homebrewRefresh, systemImage: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .panelCard()
    }

    private var modePicker: some View {
        Picker("", selection: $mode) {
            Text(l10n.s.homebrewSearchButton).tag(PanelHomebrewMode.search)
            Text("\(l10n.s.homebrewInstalled) \(homebrew.installed.count)").tag(PanelHomebrewMode.installed)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
    }

    @ViewBuilder
    private var shellSetupCard: some View {
        if !homebrew.isShellConfigured {
            VStack(alignment: .leading, spacing: 7) {
                Label(l10n.s.homebrewShellSetupTitle, systemImage: "terminal")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                Text(homebrew.didOpenShellConfig ? l10n.s.homebrewShellSetupOpened : l10n.s.homebrewShellSetupBody)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 7) {
                    Button {
                        homebrew.openShellConfiguration()
                    } label: {
                        Label(l10n.s.homebrewShellSetupButton, systemImage: "wrench.and.screwdriver")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button {
                        homebrew.refreshShellConfigurationStatus()
                    } label: {
                        Label(l10n.s.homebrewRefresh, systemImage: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .panelCard()
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                PanelHomebrewSearchField(text: $query,
                                         placeholder: l10n.s.homebrewSearchPlaceholder,
                                         onSubmit: search)
                    .frame(height: 24)
                Button {
                    search()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 20, height: 18)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || homebrew.isBusy)
            }
            Picker("", selection: $searchKind) {
                Text(l10n.s.homebrewCasks).tag(HomebrewPackageKind.cask)
                Text(l10n.s.homebrewFormulas).tag(HomebrewPackageKind.formula)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Text(l10n.s.homebrewKeyboardHint)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .panelCard()
    }

    private func installedControls(total: Int, casks: Int, formulas: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            PanelHomebrewFilterPicker(selection: $filter, strings: l10n.s,
                                      totalCount: total, caskCount: casks, formulaCount: formulas)

            HStack(spacing: 7) {
                Button {
                    homebrew.refreshInstalled()
                } label: {
                    Label(l10n.s.homebrewCheckPackages, systemImage: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l10n.s.homebrewCheckPackages)
                .disabled(homebrew.isBusy)
                Button {
                    presentConfirmation(HomebrewPendingAction(action: .updateHomebrew))
                } label: {
                    Label(l10n.s.homebrewUpdateHomebrew, systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l10n.s.homebrewUpdateHomebrew)
                .disabled(homebrew.isBusy)
                Spacer(minLength: 0)
            }
            outdatedSummary
        }
        .panelCard()
    }

    @ViewBuilder
    private var outdatedSummary: some View {
        if homebrew.isLoadingOutdated {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text(l10n.s.homebrewUpdates)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        } else if homebrew.outdatedCount > 0 {
            HStack(spacing: 7) {
                Label("\(l10n.s.homebrewUpdates) \(homebrew.outdatedCount)",
                      systemImage: "arrow.up.circle.fill")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.orange)
                Spacer(minLength: 0)
                Button {
                    presentConfirmation(HomebrewPendingAction(action: .upgradeAll))
                } label: {
                    Label(l10n.s.homebrewUpgradeAll, systemImage: "arrow.up.circle")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l10n.s.homebrewUpgradeAll)
                .disabled(homebrew.isBusy)
            }
        } else {
            Label("\(l10n.s.homebrewUpdates) 0", systemImage: "checkmark.circle.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func packageList(_ packages: [HomebrewPackage],
                             emptyText: String,
                             isLoading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(mode == .search ? l10n.s.homebrewSearchResults : l10n.s.homebrewInstalled)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
                if !isLoading {
                    countBadge(packages.count)
                }
                Spacer()
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            if packages.isEmpty {
                Text(isLoading ? l10n.s.homebrewLoading : emptyText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 64)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            Color.clear
                                .frame(height: 0)
                                .id(Self.packageListTopID)
                            ForEach(packages) { package in
                                row(package)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: homebrew.operationStatus?.result) { _, result in
                        guard result == .succeeded,
                              homebrew.operationStatus?.action.clearsSelectionOnSuccess == true else { return }
                        proxy.scrollTo(Self.packageListTopID, anchor: .top)
                    }
                }
                .frame(height: 162)
            }
        }
        .panelCard()
    }

    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 8.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    private func row(_ package: HomebrewPackage) -> some View {
        HStack(spacing: 8) {
            Button {
                homebrew.select(package)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: package.kind == .formula ? "terminal" : "app")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .frame(width: 15)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(package.displayName)
                            .font(.system(size: 11.5, weight: selected(package) ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(package.versionText ?? package.name)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                    if let popularity = package.popularity {
                        popularityBadge(popularity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .buttonStyle(OrbitPress())
            if activeStatus(for: package) != nil {
                ProgressView()
                    .controlSize(.mini)
            } else if let update = package.update {
                updateButton(package, update: update)
            } else if package.isInstalled {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
            } else {
                Button {
                    presentConfirmation(HomebrewPendingAction(action: .install, package: package))
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(OrbitPress())
                .disabled(homebrew.isBusy)
                .help(l10n.s.homebrewInstall)
                .accessibilityLabel(l10n.s.homebrewInstall)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected(package) ? UtilityStyle.accent.opacity(0.14) : Color.primary.opacity(0.035))
        )
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contextMenu {
            packageContextMenu(package)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func updateButton(_ package: HomebrewPackage, update: HomebrewPackageUpdate) -> some View {
        Button {
            presentConfirmation(HomebrewPendingAction(action: .upgrade, package: package))
        } label: {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.orange)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPress())
        .disabled(homebrew.isBusy)
        .help("\(l10n.s.homebrewUpgrade): \(update.versionSummary)")
        .accessibilityLabel(l10n.s.homebrewUpgrade)
    }

    @ViewBuilder
    private func packageContextMenu(_ package: HomebrewPackage) -> some View {
        let isBusy = homebrew.isBusy || activeStatus(for: package) != nil
        Button {
            homebrew.select(package)
        } label: {
            Label(l10n.s.homebrewDetailsTitle, systemImage: "info.circle")
        }
        if package.update != nil {
            Button {
                presentConfirmation(HomebrewPendingAction(action: .upgrade, package: package))
            } label: {
                Label(l10n.s.homebrewUpgrade, systemImage: "arrow.up.circle")
            }
            .disabled(isBusy)
        }
        if package.isInstalled {
            Button(role: .destructive) {
                presentConfirmation(HomebrewPendingAction(action: .uninstall, package: package))
            } label: {
                Label(l10n.s.homebrewUninstall, systemImage: "trash")
            }
            .disabled(isBusy)
        } else {
            Button {
                presentConfirmation(HomebrewPendingAction(action: .install, package: package))
            } label: {
                Label(l10n.s.homebrewInstall, systemImage: "arrow.down.circle")
            }
            .disabled(isBusy)
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let tap = homebrew.untrustedTap {
            HomebrewTrustCard(tap: tap, compact: true)
        }
        if let error = homebrew.errorMessage, !error.isEmpty {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .panelCard()
        }
    }

    @ViewBuilder
    private var detailCard: some View {
        if let package = homebrew.selectedPackage {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(package.displayName)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(2)
                    statusBadge(package)
                    Spacer(minLength: 0)
                }
                if let desc = package.desc, !desc.isEmpty {
                    Text(desc)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Text(package.name)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let version = package.versionText {
                        Text(version)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let popularity = package.popularity {
                    Label(popularityDescription(popularity), systemImage: "chart.bar.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let update = package.update {
                    Label(update.versionSummary, systemImage: "arrow.up.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .help(updateHelp(update))
                }
                if let homepage = package.homepage, let url = URL(string: homepage) {
                    Link(l10n.s.homebrewHomepage, destination: url)
                        .font(.system(size: 10.5))
                        .lineLimit(1)
                }
                HStack(spacing: 7) {
                    Spacer(minLength: 0)
                    detailActions(for: package)
                }
                .controlSize(.small)
                .disabled(homebrew.isBusy)
            }
            .panelCard()
        } else {
            Text(l10n.s.homebrewNoSelection)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .panelCard()
        }
    }

    @ViewBuilder
    private var operationCard: some View {
        if let output = homebrew.operationOutput {
            HomebrewOperationOutputView(homebrew: homebrew, output: output, compact: true)
                .panelCard()
        }
    }

    @ViewBuilder
    private func detailActions(for package: HomebrewPackage) -> some View {
        if let status = activeStatus(for: package) {
            Label(activeActionTitle(for: status), systemImage: "hourglass")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        } else if package.isInstalled {
            if package.update != nil {
                VStack(alignment: .trailing, spacing: 6) {
                    Button {
                        presentConfirmation(HomebrewPendingAction(action: .upgrade, package: package))
                    } label: {
                        Label(l10n.s.homebrewUpgrade, systemImage: "arrow.up.circle")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .buttonStyle(.borderedProminent)
                    Button(role: .destructive) {
                        presentConfirmation(HomebrewPendingAction(action: .uninstall, package: package))
                    } label: {
                        Label(l10n.s.homebrewUninstall, systemImage: "trash")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                    }
                    .tint(.red)
                }
            } else {
                Button(role: .destructive) {
                    presentConfirmation(HomebrewPendingAction(action: .uninstall, package: package))
                } label: {
                    Label(l10n.s.homebrewUninstall, systemImage: "trash")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                }
                .tint(.red)
            }
        } else {
            Button {
                presentConfirmation(HomebrewPendingAction(action: .install, package: package))
            } label: {
                Label(l10n.s.homebrewInstall, systemImage: "arrow.down.circle")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func statusBadge(_ package: HomebrewPackage) -> some View {
        let active = activeStatus(for: package)
        let title = active.map { activeActionTitle(for: $0) }
            ?? (package.update != nil
                ? l10n.s.homebrewUpdateAvailableBadge
                : (package.isInstalled ? l10n.s.homebrewInstalledBadge : l10n.s.homebrewNotInstalledBadge))
        let color: Color = active != nil ? .accentColor : (package.update != nil ? .orange : (package.isInstalled ? .green : .secondary))
        return Text(title)
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(color.opacity(0.12))
            )
    }

    private func popularityBadge(_ popularity: HomebrewPopularity) -> some View {
        Text(popularity.compactCount)
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundStyle(UtilityStyle.accent)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(UtilityStyle.accent.opacity(0.12)))
            .help(popularityDescription(popularity))
    }

    private func updateHelp(_ update: HomebrewPackageUpdate) -> String {
        "\(l10n.s.homebrewUpdateAvailableBadge): \(update.versionSummary)"
    }

    private func popularityDescription(_ popularity: HomebrewPopularity) -> String {
        String(format: l10n.s.homebrewPopularityFormat,
               popularity.decimalCount,
               "\(popularity.days)")
    }

    private var searchEmptyText: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? l10n.s.homebrewNoSelection
            : l10n.s.homebrewSearchEmpty
    }

    private func filteredInstalled(_ all: [HomebrewPackage],
                                   groups: [HomebrewPackageKind: [HomebrewPackage]]) -> [HomebrewPackage] {
        let matches: [HomebrewPackage]
        switch filter {
        case .all: matches = all
        case .formula: matches = groups[.formula] ?? []
        case .cask: matches = groups[.cask] ?? []
        }
        return HomebrewPackageOrdering.updatesFirst(matches)
    }

    private var confirmationPresented: Binding<Bool> {
        Binding {
            pendingAction != nil
        } set: { isPresented in
            if !isPresented { dismissConfirmation() }
        }
    }

    private var confirmationTitle: String {
        pendingAction.map { PanelPackagePrompt($0, strings: l10n.s).title } ?? ""
    }

    private func run(_ action: HomebrewPendingAction) {
        defer { dismissConfirmation() }
        switch (action.action, action.package) {
        case (.upgradeAll, _): homebrew.upgradeAll()
        case (.updateHomebrew, _): homebrew.updateHomebrew()
        case (.install, let package?): homebrew.install(package)
        case (.uninstall, let package?): homebrew.uninstall(package)
        case (.upgrade, let package?): homebrew.upgrade(package)
        case (_, nil): break
        }
    }

    private func search() {
        resetContextSelection()
        mode = .search
        homebrew.search(query: query, kind: searchKind)
    }

    private func selected(_ package: HomebrewPackage) -> Bool {
        homebrew.selectedPackage?.id == package.id
    }

    private func activeStatus(for package: HomebrewPackage) -> HomebrewOperationStatus? {
        guard let status = homebrew.operationStatus,
              status.isActive,
              status.package?.id == package.id else { return nil }
        return status
    }

    private func activeActionTitle(for status: HomebrewOperationStatus) -> String {
        switch status.action {
        case .install: return l10n.s.homebrewOperationInstalling
        case .uninstall: return l10n.s.homebrewOperationUninstalling
        case .upgrade: return l10n.s.homebrewOperationUpgrading
        case .upgradeAll: return l10n.s.homebrewOperationUpgrading
        case .updateHomebrew: return l10n.s.homebrewOperationRefreshing
        }
    }

    private func presentConfirmation(_ action: HomebrewPendingAction) {
        // The dialog would hang from the island as a sheet; there it asks on its own.
        guard !inNotch else {
            DispatchQueue.main.async {
                let prompt = PanelPackagePrompt(action, strings: l10n.s)
                if prompt.confirmed(cancel: l10n.s.uninstallerCancel) { run(action) }
            }
            return
        }
        PanelInteractionState.shared.isPresentingPopoverModal = true
        pendingAction = action
    }

    private func dismissConfirmation() {
        pendingAction = nil
        PanelInteractionState.shared.isPresentingPopoverModal = false
    }

    private func resetContextSelection() {
        dismissConfirmation()
        homebrew.clearSelection()
    }
}

private enum PanelHomebrewMode: String, CaseIterable, Identifiable {
    case search
    case installed

    var id: String { rawValue }
}

private struct PanelHomebrewSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submitFromSearchField(_:))
        field.font = .systemFont(ofSize: 11)
        field.controlSize = .small
        field.placeholderString = placeholder
        field.sendsSearchStringImmediately = false
        field.sendsWholeSearchString = true
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        field.placeholderString = placeholder
        field.target = context.coordinator
        field.action = #selector(Coordinator.submitFromSearchField(_:))
        if field.stringValue != text {
            field.stringValue = text
        }
        context.coordinator.onSubmit = onSubmit
        context.coordinator.focusIfNeeded(field)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        @Binding var text: String
        var onSubmit: () -> Void
        private var didFocus = false

        init(text: Binding<String>, onSubmit: @escaping () -> Void) {
            _text = text
            self.onSubmit = onSubmit
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text = field.stringValue
        }

        func control(_ control: NSControl,
                     textView: NSTextView,
                     doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            submitFromSearchField(control as? NSSearchField)
            return true
        }

        @objc func submitFromSearchField(_ sender: NSSearchField?) {
            text = sender?.stringValue ?? text
            onSubmit()
        }

        func focusIfNeeded(_ field: NSSearchField) {
            guard !didFocus else { return }
            DispatchQueue.main.async { [weak self, weak field] in
                guard let self, let field, let window = field.window else { return }
                window.makeFirstResponder(field)
                self.didFocus = true
            }
        }
    }
}
