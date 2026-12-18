// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

/// The tool picker must never make the Screen capture page wider than its
/// column: a wider page is centered and cut on both sides, under the sidebar.
enum ScreenCaptureToolPickerTests {
    static func run(_ suite: TestSuite) {
        // The narrowest page row: the Settings window's minimum width, less
        // the sidebar at its widest, page margins and card insets.
        let narrowestRow = CGFloat(SettingsWindowSupport.minContentWidth) - 240 - 2 * (18 + 16)
        for (language, strings) in LocalizationTests.languages {
            let picker = NSHostingController(rootView: ScreenCaptureToolPicker(
                tools: ScreenCaptureTool.allCases, strings: strings, language: language,
                selection: .constant(.screenshot)))
            let narrow = picker.sizeThatFits(in: CGSize(width: narrowestRow, height: 200)).width
            suite.expect(narrow > 0 && narrow <= narrowestRow,
                         "\(language.rawValue): the five capture tools fit the narrowest Settings page "
                         + "(\(Int(narrow)) of \(Int(narrowestRow)) points)")
            let group = NSHostingController(rootView: OrbitGroup {
                ScreenCaptureToolPicker(tools: ScreenCaptureTool.allCases, strings: strings, language: language,
                                        selection: .constant(.screenshot))
                Toggle(strings.showMenuBarIcon, isOn: .constant(true))
                Toggle(strings.showMenuBarIcon, isOn: .constant(false)).disabled(true)
            } header: {
                Text(FeatureStrings.screenshot(language).screenCaptureTitle)
            } footer: {
                Text(strings.shortcutsPageCaption)
            }.toggleStyle(OrbitPreferenceSwitch()))
            let column = narrowestRow + 32
            let measured = group.sizeThatFits(in: CGSize(width: column, height: 2000))
            suite.expect(measured.width > 0 && measured.width <= column + 0.5
                         && measured.height > 80 && measured.height < 2000,
                         "settings cards fit a narrow column with wrapped notes in \(language.rawValue)")
            if language == .enUS {
                let roomy = picker.sizeThatFits(in: CGSize(width: 2000, height: 200)).width
                suite.expect(roomy > narrowestRow,
                             "the capture tools show labelled tabs when there is room")
            }
        }
    }
}
