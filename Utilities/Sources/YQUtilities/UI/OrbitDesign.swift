// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import SwiftUI

/// A composable surface for the utility windows. Its outline is drawn inside
/// the content bounds so it never changes the target of a drag or a click.
struct OrbitSurface: View {
    enum Depth { case sheet, panel, well }
    var depth: Depth = .panel
    var radius: CGFloat = 15
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let light = scheme == .light
        let ink = light ? Color.black : Color.white
        let base = light ? Color.white : Color(red: 0.16, green: 0.15, blue: 0.16)
        let elevated = depth != .well
        ZStack {
            if opaque || depth == .sheet {
                shape.fill(base)
            } else {
                shape.fill(elevated && light ? Color.white.opacity(0.62) : ink.opacity(elevated ? 0.067 : 0.048))
            }
            shape.fill(LinearGradient(colors: [UtilityStyle.peach.opacity(elevated ? 0.055 : 0.025), .clear],
                                      startPoint: .topLeading, endPoint: .center))
            shape.strokeBorder(ink.opacity(contrast == .increased ? 0.34 : 0.095), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Rounded type and a compact symbol disc identify tools even in a short panel.
struct OrbitHeading: View {
    let title: String
    let symbol: String
    var compact = false
    var active = true

    var body: some View {
        HStack(spacing: compact ? 7 : 10) {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: compact ? 11 : 14, weight: .semibold))
                .foregroundStyle(active ? UtilityStyle.accent : Color.secondary)
                .frame(width: compact ? 21 : 30, height: compact ? 21 : 30)
                .background(UtilityStyle.peach.opacity(active ? 0.16 : 0.055), in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: compact ? 12 : 16, weight: .semibold, design: .rounded))
                .multilineTextAlignment(.leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct OrbitCount: View {
    let value: Int
    var body: some View {
        Text(value.formatted())
            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(UtilityStyle.accent)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(UtilityStyle.peach.opacity(0.13), in: Capsule())
    }
}

/// Preserves label geometry for the fixed-size panels and floating tools.
struct OrbitPress: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(UtilityStyle.peach.opacity(0.23))
                        .allowsHitTesting(false)
                }
            }
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.48)
    }
}

/// Keep the native switch, including its keyboard and VoiceOver behaviour.
/// Labels can wrap independently of the accessory column.
struct OrbitPreferenceSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) {
            HStack(spacing: 12) {
                configuration.label.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch)
    }
}

/// One scroll owner for the settings search anchors. No nested List or
/// lazy off-screen rows that would discard in-progress shortcut edits.
struct OrbitPreferences<Rows: View>: View {
    @ViewBuilder var rows: Rows
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { rows }
                .frame(maxWidth: 840, alignment: .leading)
                .padding(18)
                .frame(maxWidth: .infinity)
        }
        .tint(UtilityStyle.accent)
        .toggleStyle(OrbitPreferenceSwitch())
        .background {
            LinearGradient(colors: [UtilityStyle.peach.opacity(0.045), .clear],
                           startPoint: .topLeading, endPoint: .center)
                .allowsHitTesting(false)
        }
    }
}

struct OrbitGroup<Rows: View, Heading: View, Note: View>: View {
    private let rows: Rows
    private let heading: Heading
    private let note: Note

    init(@ViewBuilder _ rows: () -> Rows,
         @ViewBuilder header: () -> Heading = { EmptyView() },
         @ViewBuilder footer: () -> Note = { EmptyView() }) {
        self.rows = rows()
        self.heading = header()
        self.note = footer()
    }

    init(_ title: String, @ViewBuilder content: () -> Rows) where Heading == Text, Note == EmptyView {
        self.init(content, header: { Text(title) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if Heading.self != EmptyView.self {
                HStack(spacing: 9) {
                    Capsule().fill(UtilityStyle.peach.gradient).frame(width: 4, height: 15)
                    heading.font(.system(size: 14, weight: .semibold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                }
            }
            rows
            if Note.self != EmptyView.self {
                Divider()
                VStack(alignment: .leading, spacing: 5) { note }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(OrbitSurface(depth: .sheet))
    }
}

extension View {
    /// The warm leading edge keeps the current item visible without obscuring
    /// a thumbnail, highlighted search string or artwork.
    func orbitSelection(_ selected: Bool, radius: CGFloat = 10) -> some View {
        background {
            if selected {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(UtilityStyle.peach.opacity(0.16))
                    .overlay(alignment: .leading) {
                        Capsule().fill(UtilityStyle.accent).frame(width: 3).padding(.vertical, 6)
                    }
                    .allowsHitTesting(false)
            }
        }
    }

    func orbitPane(radius: CGFloat = 12) -> some View {
        background(OrbitSurface(depth: .well, radius: radius))
    }
}

/// A single search and refresh target for live lists. The query keeps focus
/// when a new snapshot arrives or the activity indicator changes.
struct OrbitListFilter: View {
    let placeholder: String
    @Binding var query: String
    let refreshing: Bool
    let refreshTitle: String
    let refresh: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(UtilityStyle.accent)
                .accessibilityHidden(true)
            TextField(placeholder, text: $query)
                .textFieldStyle(.plain)
            if refreshing { ProgressView().controlSize(.small) }
            Button(action: refresh) {
                Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
            }
            .buttonStyle(OrbitPress())
            .help(refreshTitle)
            .accessibilityLabel(refreshTitle)
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .orbitPane(radius: 10)
    }
}
