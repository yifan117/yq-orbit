// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Rebuilt by YQ Software Solutions on 2026-12-22. Share the docked Shelf controls and state.

import SwiftUI

struct DockedShelfView: View {
    @EnvironmentObject private var shelf: ShelfService
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        if shelf.dockedExpanded {
            // Collapsing the dock must not trigger the floating shelf's clear-on-close option.
            ShelfView(dismissSystemImage: "chevron.up", dismissHelp: l10n.s.shelfCollapse,
                      onDismiss: { shelf.collapseDocked() }, brandWatermark: true)
        } else {
            ShelfHandle(centered: shelf.dockedPlacement == .topCenter,
                        count: shelf.itemCount, receiving: shelf.dropTargeted,
                        accepted: shelf.dockedJustCaught, title: l10n.s.shelfTitle,
                        hint: l10n.s.shelfOpenNow, open: { shelf.expandDocked() })
                .id(shelf.dockedPlacement)
        }
    }
}

private struct ShelfHandle: View {
    let centered: Bool
    let count: Int
    let receiving: Bool
    let accepted: Bool
    let title: String
    let hint: String
    let open: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    private let outline = RoundedRectangle(cornerRadius: 13, style: .continuous)
    private var dark: Bool { scheme == .dark }
    private var ink: Color { dark ? .white : Color(white: centered ? 0.12 : 0.16) }

    var body: some View {
        decorated
            .contentShape(outline)
            .onTapGesture(perform: open)
            .onHover { hovering = $0 }
            .help(hint)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue("\(count)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .padding(8)
    }

    @ViewBuilder private var decorated: some View {
        let border = receiving ? Color.accentColor :
            (centered ? ink.opacity(hovering ? 0.3 : 0.15) : Color.white.opacity(0.12))
        let stroke = outline.strokeBorder(border, lineWidth: receiving ? 2 : 1)
        if centered {
            row.foregroundStyle(ink)
                .background(Color(white: dark ? 0.10 : 0.96), in: outline)
                .overlay(stroke)
                .shadow(color: .black.opacity(dark ? 0.25 : 0.12), radius: 5, y: 2)
        } else {
            row.background(HUDBackdrop(cornerRadius: 13))
                .clipShape(outline)
                .overlay(stroke)
                .scaleEffect(receiving ? 1.06 : 1)
                .shadow(color: receiving ? Color.accentColor.opacity(0.32) : Color.black.opacity(0.16),
                        radius: receiving ? 12 : 7, y: 3)
                .animation(.easeOut(duration: 0.13), value: receiving)
                .animation(.easeOut(duration: 0.15), value: accepted)
        }
    }

    private var row: some View {
        HStack(spacing: centered ? 8 : 7) {
            if accepted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: centered ? 16 : 14, weight: .semibold))
                    .foregroundStyle(.green)
                    .transition(centered ? .opacity : .scale.combined(with: .opacity))
            } else {
                BrandMark(width: centered ? 18 : 15, tint: ink).opacity(centered ? 1 : 0.85)
            }
            if centered {
                Text(title).font(.system(.callout, weight: .medium))
                    .lineLimit(1).frame(maxWidth: 150, alignment: .leading)
            }
            if count > 0 { counter }
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(centered ? AnyShapeStyle(ink) : AnyShapeStyle(.secondary))
                .opacity(hovering || receiving ? 1 : (centered ? 0.7 : 0.55))
        }
        .padding(.vertical, 8)
        .padding(.horizontal, centered || count > 0 ? 12 : 11)
    }

    @ViewBuilder private var counter: some View {
        let value = Text("\(count)").monospacedDigit()
        if centered {
            value.font(.system(.subheadline, weight: .semibold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(ink.opacity(0.08), in: Capsule())
        } else {
            value.font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
        }
    }
}
