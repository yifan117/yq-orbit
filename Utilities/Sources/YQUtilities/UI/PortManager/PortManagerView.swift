// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

struct PortManagerView: View {
    @ObservedObject private var service = PortManagerService.shared
    @State private var pending: PortManagerEntry?
    @State private var force = false
    @ObservedObject private var l10n = L10n.shared

    private var strings: PortManagerFeatureStrings { FeatureStrings.portManager(l10n.language) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    OrbitHeading(title: strings.title, symbol: "network")
                    Spacer()
                    OrbitCount(value: service.filteredEntries.count)
                }
                OrbitListFilter(placeholder: strings.filter, query: $service.query,
                                refreshing: service.isRefreshing, refreshTitle: strings.refresh) {
                    service.refresh()
                }
            }
            .padding(16)
            if service.refreshFailed {
                Label(strings.loadFailed, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            }
            if service.filteredEntries.isEmpty {
                if service.refreshFailed {
                    Spacer()
                } else if service.hasLoadedOnce {
                    emptyState
                } else {
                    loadingState
                }
            } else {
                List(service.filteredEntries) { entry in
                    portRow(entry)
                        .listRowSeparator(.hidden)
                }
                .listStyle(.inset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { service.refresh() }
        .alert(pending.map { String(format: strings.terminateFormat, $0.processName) } ?? "",
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button(l10n.s.uninstallerCancel, role: .cancel) { pending = nil }
            Button(force ? strings.forceKill : strings.kill, role: .destructive) {
                if let pending { service.terminate(pending, force: force) }
                pending = nil
            }
        } message: {
            Text(String(format: strings.terminateMessageFormat,
                        pending?.port ?? 0, pending?.pid ?? 0))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "network.slash").font(.system(size: 25)).foregroundStyle(.tertiary)
            Text(strings.empty).font(.callout).foregroundStyle(.secondary)
            Text(strings.emptyHint).font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var loadingState: some View {
        VStack {
            Spacer()
            ProgressView().controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func portRow(_ entry: PortManagerEntry) -> some View {
        HStack(spacing: 8) {
            VStack(spacing: 2) {
                Text(String(entry.port))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                Text(entry.protocolName)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
            }
            .foregroundStyle(UtilityStyle.accent)
            .frame(width: 64, height: 40)
            .background(UtilityStyle.peach.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.processName)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    if PortManagerSupport.listensOnAllInterfaces(entry.address) {
                        PortManagerAllInterfacesBadge(strings: strings, fontSize: 9)
                    }
                }
                Text("PID \(String(entry.pid))  •  \(entry.address)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Menu {
                PortManagerRowActions(entry: entry, language: l10n.language)
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 24)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(entry.processName)
            if AppFeature.killProcess.isAvailable {
                HStack(spacing: 4) {
                    Button(strings.kill) { force = false; pending = entry }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(entry.startedAt == nil
                                  || KillProcessService.isProtected(pid: entry.pid, name: entry.processName))
                    Button { force = true; pending = entry } label: { Image(systemName: "bolt.fill") }
                        .buttonStyle(.bordered).controlSize(.small)
                        .help(strings.forceKill)
                        .accessibilityLabel(strings.forceKill)
                        .disabled(entry.startedAt == nil
                                  || KillProcessService.isProtected(pid: entry.pid, name: entry.processName))
                }
            }
        }
        .padding(8)
        .orbitPane()
        .contentShape(Rectangle())
        .contextMenu {
            PortManagerRowActions(entry: entry, language: l10n.language)
        }
    }
}

struct PortManagerRowActions: View {
    let entry: PortManagerEntry
    let language: AppLanguage

    var body: some View {
        let strings = FeatureStrings.portManager(language)
        Button(strings.copyPort) { copy(String(entry.port)) }
        Button(FeatureStrings.killProcess(language).copyPID) { copy(String(entry.pid)) }
        Button(strings.copyAddress) { copy(entry.address) }
        if let url = PortManagerSupport.browserURL(for: entry) {
            Divider()
            Button(FeatureStrings.commandBar(language).openInBrowser) {
                if !NSWorkspace.shared.open(url) { NSSound.beep() }
            }
        }
    }

    private func copy(_ value: String) {
        GeneralPasteboardAccess.shared.async({
            NSPasteboard.general.clearContents()
            NSPasteboard.general.declareYQUtilitiesSource()
            return NSPasteboard.general.setString(value, forType: .string)
        }, then: { copied in
            if !copied { NSSound.beep() }
        })
    }
}

/// Marks a listener bound to every interface, so the rows other machines on the
/// network may reach stand out from the local-only ones. Local rows stay unmarked.
/// The menu panel is too narrow for the label in most languages, so it shows the
/// globe alone and leaves the label to the tooltip and VoiceOver.
struct PortManagerAllInterfacesBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let strings: PortManagerFeatureStrings
    let fontSize: CGFloat
    var showsLabel = true

    var body: some View {
        let tint = PanelMetricColor.orange(for: colorScheme)
        HStack(spacing: 2.5) {
            Image(systemName: "globe")
            if showsLabel {
                Text(strings.allInterfaces).lineLimit(1)
            }
        }
        .font(.system(size: fontSize, weight: .bold, design: .rounded))
        .foregroundStyle(tint)
        .padding(.horizontal, 4).padding(.vertical, 1.5)
        .background(tint.opacity(0.14), in: Capsule())
        .help(strings.allInterfacesHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.allInterfaces)
        .accessibilityHint(strings.allInterfacesHelp)
    }
}
