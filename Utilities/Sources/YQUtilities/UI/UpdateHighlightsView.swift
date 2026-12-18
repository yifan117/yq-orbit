// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Older release markers can still request a review after an upgrade.
struct UpdateHighlightsView: View {
    @ObservedObject private var l10n = L10n.shared
    var availableSize = NSScreen.pointerVisibleFrame.size
    let onFinish: () -> Void

    var body: some View {
        let size = UpdateHighlightsLayout.size(in: availableSize)
        VStack(spacing: 16) {
            OrbitIslandSettings()
            HStack {
                Spacer()
                Button(l10n.s.supportIntroDoneButton, action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .frame(height: 32)
        }
        .frame(maxWidth: 500)
        .padding(24)
        .frame(width: size.width, height: size.height)
    }
}

enum UpdateHighlightsLayout {
    static func size(in available: CGSize) -> CGSize {
        CGSize(width: min(600, max(1, available.width - 32)),
               height: min(500, max(1, available.height - 32)))
    }
}
