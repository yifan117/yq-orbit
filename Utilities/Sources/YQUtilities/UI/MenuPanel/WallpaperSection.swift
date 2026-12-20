// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: derive paging and gallery height from one visible item list.

import AppKit
import ImageIO
import SwiftUI

/// Wallpaper tab in the menu panel.
struct WallpaperSection: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = WallpaperService.shared
    @Environment(\.notchPresentation) private var inNotch
    @State private var page = 1
    @State private var isRemovingSources = false
    @State private var viewerID = UUID()
    var collapsible = true

    private var text: WallpaperFeatureStrings {
        FeatureStrings.wallpaper(l10n.language)
    }

    private var allItems: [WallpaperSupport.Entry] { service.visibleEntries }

    private struct Page {
        let number: Int
        let total: Int
        let entries: [WallpaperSupport.Entry]
        let rows: Int

        init(_ items: [WallpaperSupport.Entry], requested: Int, columns: Int) {
            total = WallpaperSupport.pageCount(itemCount: items.count)
            number = WallpaperSupport.clampedPage(requested, itemCount: items.count)
            entries = WallpaperSupport.pageSlice(items, page: number)
            let capacity = total > 1 ? WallpaperSupport.pageSize : items.count
            rows = capacity == 0 ? 2 : (capacity + columns - 1) / columns
        }
    }

    private var canManageSources: Bool {
        !service.ownSources.isEmpty
    }

    var body: some View {
        PanelSection(.wallpaper,
                     title: text.pageTitle,
                     collapsible: collapsible) {
            let visible = Page(allItems, requested: page, columns: Self.columnCount)
            VStack(alignment: .leading, spacing: 10) {
                controls
                if isRemovingSources, !service.removableChipSources.isEmpty {
                    sourceRemoveStrip
                }
                gallery(visible)
                pager(currentPage: visible.number, pageCount: visible.total)
                if service.isDownloading {
                    Text(text.downloading)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let error = service.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .onAppear {
                // own folders can change on disk; keep Apple catalog cache
                service.beginViewing(viewerID)
            }
            .onDisappear {
                isRemovingSources = false
                service.endViewing(viewerID)
            }
            .onChange(of: visible.number) { _, newPage in
                service.preparePageThumbs(for: service.filter, around: newPage)
            }
            .onChange(of: service.filter) { _, _ in
                page = 1
            }
            .onChange(of: service.entries.count) { _, _ in
                page = WallpaperSupport.clampedPage(page, itemCount: allItems.count)
            }
            .onChange(of: service.ownSources.count) { _, count in
                if count == 0 {
                    isRemovingSources = false
                }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: Binding(
                get: { service.filter },
                set: { newValue in
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        service.setFilter(newValue)
                    }
                }
            )) {
                Text(text.filterAll).tag(WallpaperSupport.Filter.all)
                Text(text.filterOwn).tag(WallpaperSupport.Filter.own)
                Text(text.filterApple).tag(WallpaperSupport.Filter.apple)
            }
            .labelsHidden()
            .pickerStyle(.menu)

            Toggle(text.applyAllDisplays, isOn: Binding(
                get: { service.applyAllDisplays },
                set: { service.applyAllDisplays = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack(spacing: 8) {
                Button(text.addImage) { service.addImages(inNotch: inNotch) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRemovingSources)
                Button(text.addFolder) { service.addFolder(inNotch: inNotch) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRemovingSources)
                if canManageSources || isRemovingSources {
                    Button(isRemovingSources ? text.doneRemoving : text.removeAdded) {
                        isRemovingSources.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // folders + unreachable + orphan file bookmarks
    private var sourceRemoveStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(service.removableChipSources) { source in
                    HStack(spacing: 6) {
                        Image(systemName: source.isReachable
                              ? (source.isFolder ? "folder" : "photo")
                              : "exclamationmark.triangle")
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                        Text(source.title)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            service.removeOwnSource(source)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .red)
                                .font(.system(size: 14))
                        }
                        .buttonStyle(OrbitPress())
                        .help(text.removeAdded)
                        .accessibilityLabel(text.removeAdded)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.secondary.opacity(0.15))
                    )
                }
            }
        }
    }

    // with several pages every page keeps the full 3x8 height so paging does
    // not resize the panel; a single page only takes the rows it fills
    private static let thumbHeight: CGFloat = 54
    private static let gridSpacing: CGFloat = 8
    private static let columnCount = 3
    private static func galleryHeight(rows: Int) -> CGFloat {
        CGFloat(rows) * thumbHeight + CGFloat(max(0, rows - 1)) * gridSpacing
    }

    @ViewBuilder
    private func gallery(_ visible: Page) -> some View {
        let height = Self.galleryHeight(rows: visible.rows)
        ZStack(alignment: .topLeading) {
            if visible.entries.isEmpty {
                Group {
                    if service.isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(emptyMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                LazyVGrid(columns: [
                    GridItem(.flexible(), spacing: Self.gridSpacing),
                    GridItem(.flexible(), spacing: Self.gridSpacing),
                    GridItem(.flexible(), spacing: Self.gridSpacing),
                ], spacing: Self.gridSpacing) {
                    ForEach(visible.entries) { entry in
                        WallpaperThumbButton(
                            entry: entry,
                            isApplied: service.appliedPath == entry.imageURL.path,
                            thumbEpoch: service.thumbEpoch,
                            height: Self.thumbHeight,
                            showsRemoveBadge: isRemovingSources && entry.source == .own,
                            appliesEnabled: !isRemovingSources && !service.isApplying,
                            removeLabel: text.removeAdded
                        ) {
                            service.apply(entry)
                        } onRemove: {
                            service.removeOwnEntry(entry)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity,
               minHeight: height, maxHeight: height,
               alignment: .topLeading)
    }

    private func pager(currentPage: Int, pageCount: Int) -> some View {
        HStack(spacing: 12) {
            if pageCount > 1 {
                Button {
                    page = max(1, currentPage - 1)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(currentPage <= 1)
                .help(text.previousPage)
                .accessibilityLabel(text.previousPage)

                Text("\(currentPage) / \(pageCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button {
                    page = min(pageCount, currentPage + 1)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(currentPage >= pageCount)
                .help(text.nextPage)
                .accessibilityLabel(text.nextPage)
            }

            Spacer(minLength: 8)
            Button(text.openSystemSettings) {
                service.openSystemWallpaperSettings()
            }
            .buttonStyle(OrbitPress())
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
        .frame(height: 22)
    }


    private var emptyMessage: String {
        switch service.filter {
        case .all: return text.emptyAll
        case .own: return text.emptyOwn
        case .apple: return text.emptyApple
        }
    }
}

private struct WallpaperThumbButton: View {
    let entry: WallpaperSupport.Entry
    let isApplied: Bool
    let thumbEpoch: Int
    var height: CGFloat = 54
    var showsRemoveBadge = false
    var appliesEnabled = true
    var removeLabel = ""
    let action: () -> Void
    var onRemove: () -> Void = {}
    @State private var image: NSImage?

    private var previewPath: String { entry.previewURL.path }
    // epoch in id so a generation bump restarts load (same path can stay blank otherwise)
    private var taskID: String { "\(previewPath)#\(thumbEpoch)" }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                WallpaperThumbnailView(image: image, height: height)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isApplied ? UtilityStyle.accent : Color.clear, lineWidth: 2)
                    )
            }
            .buttonStyle(OrbitPress())
            .disabled(!appliesEnabled)
            .help(entry.title)
            .accessibilityLabel(entry.title)

            if showsRemoveBadge {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                        .font(.system(size: 16))
                        .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
                }
                .buttonStyle(OrbitPress())
                .offset(x: 4, y: -4)
                .help(removeLabel)
                .accessibilityLabel(removeLabel)
            }
        }
        .onAppear {
            if image == nil, let cached = WallpaperThumbnailCache.image(for: entry.previewURL) {
                image = cached
            }
        }
        .task(id: taskID) {
            let gen = WallpaperThumbnailCache.snapshotGeneration()
            if let cached = WallpaperThumbnailCache.image(for: entry.previewURL) {
                image = cached
                return
            }
            let url = entry.previewURL
            let loaded = await WallpaperThumbnailCache.load(url: url, generation: gen)
            guard !Task.isCancelled,
                  WallpaperThumbnailCache.matchesGeneration(gen)
            else { return }
            image = loaded
        }
    }
}
