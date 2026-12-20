// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: Separated backdrop appearance from slider settings and shared image selection across pickers.

import SwiftUI
import UniformTypeIdentifiers

/// The backdrop picker: gradient presets, the user's saved customs, the
/// Mac's current wallpapers and any image from disk, plus a custom solid or
/// gradient builder and the margin and corner sliders. Everything applies
/// live; the save button keeps a custom look in the presets row.
/// Values the picker shares across every editor that shows it. A generic view
/// cannot hold stored statics, so they live here.
enum BackdropPickerAssets {
    static func previewColors(for style: ScreenshotSupport.BackdropStyle) -> [Color] {
        let look = style.sanitized()
        let stops: [Color]
        switch look.kind {
        case .none: return [.clear]
        case .image: return [Color(.sRGB, white: 0.5, opacity: 1)]
        case .solid, .gradient:
            stops = (look.colors ?? []).map(color)
        case .preset:
            let preset = look.presetID.flatMap(ScreenshotSupport.BackdropID.init(rawValue:))
            stops = preset?.stops.map {
                Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue, opacity: 1)
            } ?? []
        }
        return stops.isEmpty ? [.clear] : stops
    }

    @MainActor
    static func pickImage() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func color(_ components: [Double]) -> Color {
        guard components.count == 3 else { return .clear }
        return Color(.sRGB, red: components[0], green: components[1],
                     blue: components[2], opacity: 1)
    }


    static func savedThumbnail(for preset: ScreenshotSupport.BackdropStyle) -> NSImage? {
        guard preset.kind == .image, let path = preset.imagePath else { return nil }
        return thumbnail(for: URL(fileURLWithPath: path))
    }

    static func thumbnail(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let hit = thumbnailCache.object(forKey: key) { return hit }
        guard let pixels = previewPixels(at: url) else { return nil }
        let preview = NSImage(cgImage: pixels, size: .zero)
        thumbnailCache.setObject(preview, forKey: key)
        return preview
    }

    private static func previewPixels(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: 220,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }


    /// The inline palette, so picking a color never leaves the popover.
    static let palette: [[Double]] = [
        [0.96, 0.26, 0.21], [1.00, 0.58, 0.00], [1.00, 0.80, 0.00], [0.55, 0.86, 0.25],
        [0.20, 0.78, 0.35], [0.10, 0.74, 0.61], [0.15, 0.78, 0.85], [0.04, 0.52, 1.00],
        [0.35, 0.34, 0.84], [0.69, 0.32, 0.87], [1.00, 0.45, 0.66], [0.91, 0.12, 0.39],
        [0.55, 0.39, 0.29], [0.11, 0.16, 0.32], [0.05, 0.05, 0.06], [0.25, 0.25, 0.28],
        [0.55, 0.55, 0.58], [0.85, 0.85, 0.87], [1.00, 1.00, 1.00], [0.99, 0.93, 0.85],
    ]

    /// Small cached thumbnails for wallpaper and saved-image swatches.
    static let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 24
        return cache
    }()
}

/// What the shared background picker needs from whichever editor is showing
/// it. Both editors keep the same BackdropStyle and the same saved list, so a
/// look built in one is a look the other already understands.
protocol BackdropEditing: ObservableObject {
    var backdropStyle: ScreenshotSupport.BackdropStyle { get set }
    var backdropPresets: [ScreenshotSupport.BackdropStyle] { get }
    var showsBackdrop: Bool { get }
    func saveCurrentBackdropAsPreset()
    func removeBackdropPreset(at index: Int)
}

struct ScreenshotBackdropPopover<Model: BackdropEditing>: View {
    @ObservedObject var model: Model
    @ObservedObject private var l10n = L10n.shared
    let showsAdjustments: Bool

    @State private var wallpapers: [URL] = []
    @State private var customIsGradient = false
    @State private var solidComponents: [Double] = [0.20, 0.47, 0.96]
    @State private var gradientStartComponents: [Double] = [0.20, 0.47, 0.96]
    @State private var gradientEndComponents: [Double] = [0.45, 0.83, 0.98]
    /// Which well the inline palette paints: 0 = solid or gradient start,
    /// 1 = gradient end.
    @State private var activeWell = 0

    init(model: Model, showsAdjustments: Bool = true) {
        self.model = model
        self.showsAdjustments = showsAdjustments
    }

    private var strings: ScreenshotFeatureStrings {
        FeatureStrings.screenshot(l10n.language)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            swatchGrid
                .background(OrbitSurface(depth: .well).padding(-6))
            Divider().padding(.top, 4)
            customSection
            if showsAdjustments {
                Divider()
                slidersSection
            }
        }
        .padding(14)
        .frame(width: 292)
        .tint(UtilityStyle.accent)
        .onAppear {
            loadWallpapers()
            seedCustomStates()
        }
    }

    // MARK: - Swatches

    private var swatchGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                  spacing: 8) {
            swatch(for: ScreenshotSupport.BackdropStyle(kind: .none),
                   accessibility: strings.backdropNone) {
                ZStack {
                    Color.primary.opacity(0.06)
                    Image(systemName: "slash.circle")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(ScreenshotSupport.BackdropID.allCases.filter { $0 != .none },
                    id: \.self) { preset in
                let style = ScreenshotSupport.BackdropStyle(kind: .preset,
                                                            presetID: preset.rawValue)
                swatch(for: style, accessibility: strings.backdropLabel) {
                    LinearGradient(colors: BackdropPickerAssets.previewColors(for: style),
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            ForEach(Array(model.backdropPresets.enumerated()), id: \.offset) { index, preset in
                savedSwatch(preset, index: index)
            }
            ForEach(wallpapers, id: \.self) { url in
                wallpaperSwatch(url)
            }
            imagePickerSwatch
        }
    }

    private func swatch<Content: View>(for style: ScreenshotSupport.BackdropStyle,
                                       accessibility: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        let selected = Self.sameLook(style, model.backdropStyle)
        return Button {
            apply(style)
        } label: {
            content()
                .frame(height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? UtilityStyle.accent : Color.primary.opacity(0.12),
                                      lineWidth: selected ? 2.5 : 1)
                )
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(accessibility)
    }

    private func savedSwatch(_ preset: ScreenshotSupport.BackdropStyle, index: Int) -> some View {
        swatch(for: preset, accessibility: strings.backdropCustomLabel) {
            if let thumbnail = BackdropPickerAssets.savedThumbnail(for: preset) {
                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: BackdropPickerAssets.previewColors(for: preset),
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .contextMenu {
            Button(strings.backdropDeletePreset, role: .destructive) {
                model.removeBackdropPreset(at: index)
            }
        }
    }

    private func wallpaperSwatch(_ url: URL) -> some View {
        let style = ScreenshotSupport.BackdropStyle(kind: .image, imagePath: url.path)
        return swatch(for: style, accessibility: strings.backdropWallpaperLabel) {
            Group {
                if let thumbnail = BackdropPickerAssets.thumbnail(for: url) {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.primary.opacity(0.06)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "menubar.dock.rectangle")
                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
                    .padding(3)
            }
        }
        .screenshotSafeHelp(strings.backdropWallpaperLabel)
    }

    private var imagePickerSwatch: some View {
        Button {
            chooseImage()
        } label: {
            ZStack {
                Color.primary.opacity(0.06)
                VStack(spacing: 2) {
                    Image(systemName: "photo.badge.plus")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12),
                                  style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
        }
        .buttonStyle(.borderless)
        .screenshotSafeHelp(strings.backdropImageButton)
        .accessibilityLabel(strings.backdropImageButton)
    }

    // MARK: - Custom colors

    private var customSection: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Picker("", selection: $customIsGradient) {
                    Text(strings.backdropSolidLabel).tag(false)
                    Text(strings.backdropGradientLabel).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .onChange(of: customIsGradient) { _, _ in
                    activeWell = 0
                    applyCustom()
                }

                Spacer(minLength: 0)

                if customIsGradient {
                    well(components: gradientStartComponents, index: 0)
                    well(components: gradientEndComponents, index: 1)
                } else {
                    well(components: solidComponents, index: 0)
                }

                Button {
                    model.saveCurrentBackdropAsPreset()
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .buttonStyle(.borderless)
                .disabled(!canSavePreset)
                .screenshotSafeHelp(strings.backdropSavePreset)
                .accessibilityLabel(strings.backdropSavePreset)
            }

            palette
        }
    }

    /// One editable color well; the ring marks which one the palette paints.
    private func well(components: [Double], index: Int) -> some View {
        let active = !customIsGradient || activeWell == index
        return Button {
            activeWell = index
        } label: {
            Circle()
                .fill(BackdropPickerAssets.color(components))
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                .overlay(
                    Circle()
                        .strokeBorder(UtilityStyle.accent, lineWidth: active ? 2 : 0)
                        .padding(-3)
                )
                .padding(3)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(customIsGradient
                                ? strings.backdropGradientLabel : strings.backdropSolidLabel)
    }

    /// Colors picked right here, never in a separate panel.
    private var palette: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 10),
                  spacing: 5) {
            ForEach(BackdropPickerAssets.palette.indices, id: \.self) { index in
                let components = BackdropPickerAssets.palette[index]
                Button {
                    assignToActiveWell(components)
                } label: {
                    Circle()
                        .fill(BackdropPickerAssets.color(components))
                        .frame(width: 17, height: 17)
                        .overlay(
                            Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(customIsGradient
                                        ? strings.backdropGradientLabel
                                        : strings.backdropSolidLabel)
            }
        }
    }

    private func assignToActiveWell(_ components: [Double]) {
        switch (customIsGradient, activeWell) {
        case (false, _): solidComponents = components
        case (true, 0): gradientStartComponents = components
        case (true, _): gradientEndComponents = components
        }
        applyCustom()
    }

    private var canSavePreset: Bool {
        switch model.backdropStyle.sanitized().kind {
        case .solid, .gradient, .image: return true
        case .none, .preset: return false
        }
    }

    // MARK: - Sliders

    private var slidersSection: some View {
        VStack(spacing: 8) {
            adjustment(strings.backdropPaddingLabel, $model.backdropStyle.padding, enabled: model.showsBackdrop)
            adjustment(strings.backdropCornersLabel, $model.backdropStyle.cornerRadius, enabled: true)
            adjustment(strings.backdropBlurLabel, $model.backdropStyle.blur, enabled: model.showsBackdrop)
        }
    }

    private func adjustment(_ title: String, _ value: Binding<Double>, enabled: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(width: 64, alignment: .leading)
                .foregroundStyle(enabled ? .secondary : .tertiary)
            Slider(value: value, in: 0...1)
                .controlSize(.small)
                .disabled(!enabled)
        }
    }

    // MARK: - Actions

    /// Applies a look while keeping the user's slider positions.
    private func apply(_ style: ScreenshotSupport.BackdropStyle) {
        let next = Self.replacingLook(of: model.backdropStyle, with: style)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            model.backdropStyle = next
        }
    }

    private func applyCustom() {
        let colors = customIsGradient ? [gradientStartComponents, gradientEndComponents] : [solidComponents]
        apply(.init(kind: customIsGradient ? .gradient : .solid, colors: colors))
    }

    private func chooseImage() {
        guard let url = BackdropPickerAssets.pickImage() else { return }
        apply(.init(kind: .image, imagePath: url.path))
    }

    private func loadWallpapers() {
        var paths = Set<String>()
        let files = NSScreen.screens.compactMap { NSWorkspace.shared.desktopImageURL(for: $0) }
        wallpapers = files.filter {
            $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) && paths.insert($0.path).inserted
        }
    }

    private func seedCustomStates() {
        let style = model.backdropStyle.sanitized()
        guard let colors = style.colors else { return }
        switch (style.kind, colors.count) {
        case (.solid, 1):
            solidComponents = colors[0]
            customIsGradient = false
        case (.gradient, 2):
            gradientStartComponents = colors[0]
            gradientEndComponents = colors[1]
            customIsGradient = true
        default:
            break
        }
    }

    // MARK: - Helpers

    /// Two styles look the same when everything but the sliders matches.
    static func sameLook(_ lhs: ScreenshotSupport.BackdropStyle,
                         _ rhs: ScreenshotSupport.BackdropStyle) -> Bool {
        let reference = lhs.sanitized()
        return reference == replacingLook(of: reference, with: rhs.sanitized())
    }

    private static func replacingLook(of current: ScreenshotSupport.BackdropStyle,
                                      with look: ScreenshotSupport.BackdropStyle) -> ScreenshotSupport.BackdropStyle {
        ScreenshotSupport.BackdropStyle(kind: look.kind, presetID: look.presetID,
                                        colors: look.colors, imagePath: look.imagePath,
                                        padding: current.padding, cornerRadius: current.cornerRadius,
                                        blur: current.blur)
    }
}
