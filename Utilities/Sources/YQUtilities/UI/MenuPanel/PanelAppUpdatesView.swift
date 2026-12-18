// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

struct PanelAppUpdatesView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var updates = AppUpdatesService.shared

    var onClose: () -> Void

    private var text: AppUpdateStrings { FeatureStrings.appUpdates(l10n.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            AppUpdatesListView(compact: true)
                .panelCard()
        }
        .onAppear {
            PanelInteractionState.shared.viewKeepsPopoverOpen = true
            // The panel is the fast way in, so it arrives with an answer
            // instead of an empty list waiting for a click.
            updates.checkIfNeeded()
        }
        .onDisappear { PanelInteractionState.shared.viewKeepsPopoverOpen = false }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            OrbitHeading(title: text.pageTitle, symbol: "arrow.down.app", compact: true)
            Spacer()
            // The panel's own footer already has a plain Settings button, so
            // this one is an icon: same row, no second word saying Settings.
            Button {
                SettingsRouter.shared.page = .appUpdates
                appDelegate()?.openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(OrbitPress())
            .help(l10n.s.menuSettings)
            .accessibilityLabel(l10n.s.menuSettings)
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
}
