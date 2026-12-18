// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// The snippet library panel: a search field, the snippets grouped by folder
/// and a small footer. Selection is driven by the service so the key monitor
/// (arrows, Enter, ⌘digits) and the mouse agree on one source of truth.
struct SnippetLibraryView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var library = SnippetLibraryService.shared
    @FocusState private var searchFocused: Bool

    private var text: SnippetFeatureStrings {
        FeatureStrings.snippets(l10n.language)
    }

    var body: some View {
        let sections = library.sections
        let count = sections.reduce(0) { $0 + $1.snippets.count }
        VStack(spacing: 0) {
            searchBar(count: count)
                .orbitPane(radius: 14)
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 6)
            content(sections, count: count)
            if library.hasLibraryContent {
                footer(showHint: !sections.isEmpty)
                    .background(UtilityStyle.peach.opacity(0.065))
            }
        }
        .frame(width: 460)
        .background(HUDBackdrop(cornerRadius: 22, contrast: .high))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onChange(of: library.presentationID) { _, _ in
            searchFocused = true
        }
        .onChange(of: library.query) { _, _ in
            library.refreshPanelLayout()
        }
        .onAppear {
            searchFocused = true
        }
    }

    private func searchBar(count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(UtilityStyle.accent)
                .accessibilityHidden(true)
            TextField(text.librarySearchPlaceholder, text: $library.query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($searchFocused)
            if library.hasLibraryContent {
                OrbitCount(value: count)
            }
            if !library.query.isEmpty {
                Button {
                    library.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(OrbitPress())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func content(_ sections: [TextSnippetSupport.LibrarySection], count: Int) -> some View {
        if !library.hasLibraryContent {
            emptyState
        } else if sections.isEmpty {
            VStack {
                Text(text.libraryNoResults)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        } else {
            list(sections, count: count)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "text.badge.plus")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(UtilityStyle.accent)
                .frame(width: 48, height: 48)
                .background(UtilityStyle.peach.opacity(0.13), in: Circle())
                .accessibilityHidden(true)
            Text(text.libraryEmpty)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Button(text.manageButton) {
                openSnippetSettings()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func rows(_ sections: [TextSnippetSupport.LibrarySection]) -> some View {
        ForEach(Array(sections.enumerated()), id: \.element.folder) { index, section in
            if !section.folder.isEmpty {
                folderHeader(section.folder, topPadding: index == 0 ? 2 : 8)
            }
            ForEach(section.snippets) { snippet in
                row(snippet).id(snippet.id)
            }
        }
    }

    private func list(_ sections: [TextSnippetSupport.LibrarySection], count: Int) -> some View {
        // Let a short search fit its contents. Only measure the eager stack
        // when the results could fit within the panel's height limit.
        ViewThatFits(in: .vertical) {
            if count <= 7 {
                VStack(alignment: .leading, spacing: 2) { rows(sections) }
                    .padding(.vertical, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) { rows(sections) }
                        .padding(.vertical, 6)
                }
                .onChange(of: library.selectedID) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: 330)
    }

    private func folderHeader(_ name: String, topPadding: CGFloat) -> some View {
        HStack(spacing: 7) {
            Label(name, systemImage: "folder.fill")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(UtilityStyle.accent)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Rectangle().fill(UtilityStyle.peach.opacity(0.22)).frame(height: 1)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.top, topPadding)
        .padding(.bottom, 2)
    }

    private func row(_ snippet: TextSnippet) -> some View {
        let selected = library.selectedID == snippet.id
        return Button {
            library.insert(snippet)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "return" : "text.alignleft")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? UtilityStyle.accent : Color.secondary)
                    .frame(width: 28, height: 28)
                    .background(UtilityStyle.peach.opacity(selected ? 0.2 : 0.08), in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(snippet.name.isEmpty ? snippet.trigger : snippet.name)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                    Text(preview(of: snippet))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !snippet.name.isEmpty && !snippet.trigger.isEmpty {
                    Text(snippet.trigger)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.primary.opacity(0.07), in: Capsule())
                        .frame(maxWidth: 138, alignment: .trailing)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .orbitSelection(selected)
        }
        .buttonStyle(OrbitPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in
            if inside { library.select(snippet.id) }
        }
    }

    private func preview(of snippet: TextSnippet) -> String {
        snippet.replacement
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }

    private func footer(showHint: Bool) -> some View {
        HStack(spacing: 6) {
            Button(action: openSnippetSettings) {
                Label(text.manageButton, systemImage: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(UtilityStyle.accent)
            }
            .buttonStyle(OrbitPress())
            Spacer()
            if showHint {
                Text(text.libraryFooterHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func openSnippetSettings() {
        library.hide()
        SettingsRouter.shared.page = .textSnippets
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }
}
