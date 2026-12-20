// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitCataloguesRegressionTests {
    static func run(_ suite: TestSuite) {
        for language in AppLanguage.allCases {
            let download = WhatsAppDownloadStrings.localized(language)
            let messages = WhatsAppDownloadStrings.operational(language)
            let fields = LocalizationTests.fields(download)
            let actionFields = LocalizationTests.fields(messages)
            suite.expect(!actionFields.isEmpty && actionFields.allSatisfy { fields[$0.key] == $0.value },
                         "each download action uses its catalogue language")
            let compact = FeatureStrings.compactCaptureTitle(.text, language)
            suite.expect(compact == FeatureStrings.screenshot(language).copyTextButton,
                         "compact text capture uses the copy label")
            let awake = FeatureStrings.keepAwakeAutomation(language)
            suite.expect(awake.activeStatus(for: [.externalDisplay, .power], waitingForPower: false)
                         == awake.automationActive, "multiple power conditions share the activity label")
            suite.expect(awake.activeStatus(for: [.power], waitingForPower: true)
                         == awake.waitingForPower, "the power delay takes precedence")
        }
        let split = FeatureStrings.captureTitleLines("🇪🇸 de pantalla", tool: .screenshot, language: .es)
        suite.expect(split?.0 == "🇪🇸" && split?.1 == "de pantalla", "capture labels split once after the first word")
        suite.expect(FeatureStrings.captureTitleLines("one", tool: .color, language: .fr) == nil,
                     "single-word labels stay together")
        suite.expect(FeatureStrings.captureTitleLines("a b", tool: .recording, language: .es) == nil,
                     "word boundaries depend on the capture tool")
    }
}
