// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import SwiftUI
import UniformTypeIdentifiers

/// Arranges the menu bar panel against a miniature of it: one row per
/// section with its icon, what it shows and a switch, dragged into the order
/// the panel's tabs follow. The miniature redraws from the same saved order
/// and visibility keys the live panel observes, so what it shows is what
/// the next click on the menu bar icon opens. Pointing at a row lights its
/// tab in the miniature, which is how an icon gets its name.
struct PanelLayoutEditor: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var features = FeatureRuntime.shared
    @AppStorage(DefaultsKey.panelShowFanControl) private var showFanControl = true
    @AppStorage(DefaultsKey.brightnessControlEnabled) private var brightnessEnabled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var order: [PanelSectionID] = PanelLayout.order
    @State private var dragging: PanelSectionID?
    @State private var selected: PanelSectionID?
    @State private var hovered: PanelSectionID?
    /// Bumped whenever a section is shown or hidden so the miniature and the
    /// "can't hide the last one" guard recompute.
    @State private var visibilityChanges = 0

    private var text: GeneralSettingsStrings { FeatureStrings.generalSettings(l10n.language) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            miniature
            if editableOrder.isEmpty {
                Button { UtilityNavigation.shared.open(.tasks) } label: {
                    Label(UtilityWords.labels(l10n.language)[1], systemImage: "plus.circle")
                }
            } else {
                HStack {
                    Text(l10n.language == .enUS ? "Tab order" : l10n.s.menuBarSection)
                        .font(.title3.bold())
                    Spacer()
                    Text(String(visibleSections.count) + " / " + String(editableOrder.count))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                rows
                Text(text.panelReorderHint).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { order = PanelLayout.order }
        .onChange(of: showFanControl) { _, _ in order = PanelLayout.order }
    }

    /// This is a live map of the real tabs. It contains no fabricated readings.
    private var miniature: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                Image(systemName: "menubar.rectangle")
                Text(l10n.language == .enUS ? "Menu preview" : l10n.s.menuBarSection).font(.headline)
                Spacer()
                MenuBarGlyph().frame(width: 22, height: 16).padding(6)
                    .background(.white.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
            }
            if let active = previewSection {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: min(6, max(1, visibleSections.count))), spacing: 5) {
                    ForEach(visibleSections) { id in
                        Button { selected = id } label: {
                            ViewThatFits(in: .horizontal) {
                                if visibleSections.count <= 3 {
                                    Label(id.title(l10n.s), systemImage: id.symbolName)
                                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                                        .fixedSize(horizontal: true, vertical: false).padding(.horizontal, 6)
                                }
                                Image(systemName: id.symbolName).font(.system(size: 15, weight: .medium))
                            }
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .foregroundStyle(active == id ? Color.black : Color.white)
                                .background(active == id ? UtilityStyle.peach : Color.white.opacity(0.09), in: Capsule())
                                .contentShape(Capsule())
                        }.buttonStyle(.plain).accessibilityLabel(id.title(l10n.s))
                            .help(id.title(l10n.s)).accessibilityAddTraits(active == id ? .isSelected : [])
                    }
                }
                Label(active.title(l10n.s), systemImage: active.symbolName)
                    .font(.callout.bold()).foregroundStyle(UtilityStyle.peach)
            } else {
                Text(l10n.language == .enUS ? "Add a tool with a menu tab to see it here." : text.panelReorderHint)
                    .font(.callout).foregroundStyle(.white.opacity(0.82))
            }
        }
        .foregroundStyle(.white)
        .padding(17)
        .background(LinearGradient(colors: [Color(white: 0.10), Color(red: 0.19, green: 0.15, blue: 0.16)],
                                   startPoint: .bottomLeading, endPoint: .topTrailing), in: RoundedRectangle(cornerRadius: 18))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: visibleSections)
    }

    private func move(_ id: PanelSectionID, by offset: Int) {
        let editable = Set(editableOrder)
        let slots = order.indices.filter { editable.contains(order[$0]) }
        guard let index = slots.firstIndex(where: { order[$0] == id }),
              slots.indices.contains(index + offset) else { return }
        order.swapAt(slots[index], slots[index + offset])
        PanelLayout.setOrder(order)
        selected = id
    }

    private var rows: some View {
        let ids = editableOrder
        return VStack(spacing: 7) {
            ForEach(ids) { id in
                PanelSectionRow(id: id,
                                title: id.title(l10n.s),
                                description: id.description(text),
                                isActive: previewSection == id,
                                isHovered: hovered == id,
                                isDragging: dragging == id,
                                // Fan Control is governed by its own toggle on
                                // Monitor, so it has no separate show/hide here.
                                showsSwitch: id != .fanControl,
                                // Keep at least one section visible.
                                canHide: visibleSections.count > 1,
                                dragProvider: {
                                    dragging = id
                                    return NSItemProvider(object: id.rawValue as NSString)
                                },
                                onSelect: { selected = id },
                                onHover: { inside in
                                    if inside {
                                        hovered = id
                                    } else if hovered == id {
                                        hovered = nil
                                    }
                                },
                                onVisibilityChange: { visibilityChanges += 1 })
                    .onDrop(of: [UTType.text],
                            delegate: PanelOrderDropDelegate(target: id, order: $order, dragging: $dragging))
                    .contextMenu {
                        Button(l10n.language == .enUS ? "Move up" : "↑") { move(id, by: -1) }.disabled(id == ids.first)
                        Button(l10n.language == .enUS ? "Move down" : "↓") { move(id, by: 1) }.disabled(id == ids.last)
                    }
                    .accessibilityAdjustableAction { direction in move(id, by: direction == .increment ? -1 : 1) }
            }
        }
    }

    private var editableOrder: [PanelSectionID] {
        order.filter {
            $0.isAvailable
                && ($0 != .fanControl || showFanControl)
                && ($0 != .brightness || brightnessEnabled)
        }
    }

    /// The tabs the panel would show right now, in order.
    private var visibleSections: [PanelSectionID] {
        _ = visibilityChanges
        return editableOrder.filter(PanelLayout.isVisibleInPanel)
    }

    /// The tab the miniature opens: the row under the pointer, else the one
    /// last clicked, else the panel's own first tab. A hidden section has no
    /// tab to open, so it falls through.
    private var previewSection: PanelSectionID? {
        let visible = visibleSections
        return [hovered, selected].compactMap { $0 }.first { visible.contains($0) } ?? visible.first
    }
}

private extension PanelSectionID {
    func description(_ text: GeneralSettingsStrings) -> String {
        switch self {
        case .keepAwake: return text.sectionKeepAwake
        case .brightness: return text.sectionDisplays
        case .mixer: return text.sectionMixer
        case .system: return text.sectionSystem
        case .network: return text.sectionNetwork
        case .disk: return text.sectionDisks
        case .power: return text.sectionPower
        case .fanControl: return text.sectionFanControl
        case .utilities: return text.sectionUtilities
        case .controls: return text.sectionControls
        case .toggles: return text.sectionToggles
        case .wallpaper: return FeatureStrings.wallpaper(L10n.shared.language).panelDescription
        }
    }
}

/// One section of the panel: drag handle, icon, name, what it shows, and the
/// switch backed by that section's own visibility key so the live panel
/// updates immediately.
private struct PanelSectionRow: View {
    let id: PanelSectionID
    let title: String
    let description: String
    let isActive: Bool
    let isHovered: Bool
    let isDragging: Bool
    let showsSwitch: Bool
    let canHide: Bool
    let dragProvider: () -> NSItemProvider
    let onSelect: () -> Void
    let onHover: (Bool) -> Void
    let onVisibilityChange: () -> Void
    @AppStorage private var shown: Bool

    init(id: PanelSectionID, title: String, description: String, isActive: Bool, isHovered: Bool,
         isDragging: Bool, showsSwitch: Bool, canHide: Bool, dragProvider: @escaping () -> NSItemProvider,
         onSelect: @escaping () -> Void, onHover: @escaping (Bool) -> Void,
         onVisibilityChange: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.description = description
        self.isActive = isActive
        self.isHovered = isHovered
        self.isDragging = isDragging
        self.showsSwitch = showsSwitch
        self.canHide = canHide
        self.dragProvider = dragProvider
        self.onSelect = onSelect
        self.onHover = onHover
        self.onVisibilityChange = onVisibilityChange
        _shown = AppStorage(wrappedValue: id.shownByDefault, id.visibilityKey)
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 14)
                Image(systemName: id.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(shown ? UtilityStyle.accent : Color.secondary)
                    .frame(width: 34, height: 34)
                    .background((shown ? UtilityStyle.accent : Color.secondary).opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(shown ? .primary : .secondary)
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onDrag(dragProvider)
            if showsSwitch {
                Toggle(title, isOn: $shown)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(shown && !canHide)
                    .onChange(of: shown) { _, _ in onVisibilityChange() }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(rowFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .opacity(isDragging ? 0.45 : 1)
        .onHover(perform: onHover)
        .onTapGesture(perform: onSelect)
    }

    private var rowFill: Color {
        if isActive { return UtilityStyle.accent.opacity(0.10) }
        return Color.primary.opacity(isHovered ? 0.08 : 0.04)
    }
}

private struct PanelOrderDropDelegate: DropDelegate {
    let target: PanelSectionID
    @Binding var order: [PanelSectionID]
    @Binding var dragging: PanelSectionID?

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target else { return }
        var result = order
        guard let start = result.firstIndex(of: source), let end = result.firstIndex(of: target) else { return }
        result.remove(at: start)
        result.insert(source, at: end)
        withAnimation(.easeInOut(duration: 0.12)) { order = result }
        PanelLayout.setOrder(order)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        PanelLayout.setOrder(order)
        return true
    }
}
