// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import SwiftUI

/// Chooses the tool whose options the page shows. The tool names can need
/// more room than the narrowest window leaves the page, in English and more so
/// in longer languages, and a page wider than its column is centered and cut
/// on both sides, under the sidebar. The segments give way to a menu whenever
/// they don't fit.
struct ScreenCaptureToolPicker: View {
    let tools: [ScreenCaptureTool]
    let strings: Strings
    let language: AppLanguage
    @Binding var selection: ScreenCaptureTool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                ForEach(tools, id: \.self) { tool in
                    Button { selection = tool } label: {
                        Label(tool.settingsTitle(strings, language: language), systemImage: tool.systemImageName)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .fixedSize().padding(.horizontal, 10).padding(.vertical, 7)
                            .foregroundStyle(selection == tool ? UtilityStyle.accent : Color.secondary)
                            .background(UtilityStyle.peach.opacity(selection == tool ? 0.19 : 0), in: Capsule())
                    }
                    .buttonStyle(OrbitPress())
                    .accessibilityAddTraits(selection == tool ? .isSelected : [])
                }
            }
            .fixedSize()
            picker
                .pickerStyle(.menu)
        }
    }

    private var picker: some View {
        Picker(FeatureStrings.screenshot(language).screenCaptureTitle, selection: $selection) {
            ForEach(tools, id: \.self) { tool in
                Label(tool.settingsTitle(strings, language: language),
                      systemImage: tool.systemImageName)
                    .tag(tool)
            }
        }
        .labelsHidden()
    }
}
