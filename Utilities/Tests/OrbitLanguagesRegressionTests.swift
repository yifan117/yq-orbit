// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitLanguagesRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Graph = GraphScaleStrings
        let labels: [AppLanguage: Graph] = [
            .enUS: .enUS, .nl: .nl, .ptBR: .ptBR, .es: .es, .ca: .ca, .tr: .tr,
            .sk: .sk, .cs: .cs, .de: .de, .fr: .fr, .it: .it, .ja: .ja, .ko: .ko,
            .ru: .ru, .uk: .uk, .zhHans: .zhHans, .zhHK: .zhHK, .zhTW: .zhTW
        ]
        for language in AppLanguage.allCases {
            suite.expect(Graph.localized(language).title == labels[language]?.title,
                         "graph labels use the selected language \(language.rawValue)")
            let files = ["Blow", "Mezzo", "Basso", "Basso", "音"]
            let sorted = AlertSoundStrings.sortedNames(files, language: language)
            suite.expect(sorted.sorted() == files.sorted(), "sound sorting keeps duplicates and custom files")
            suite.expect(AlertSoundStrings.sortedNames(sorted, language: language) == sorted,
                         "sorting a second time preserves sound order")
        }
        let tw = LocalizationTests.fields(FeatureStrings.cpuCores(.zhTW))
        suite.expect(tw == LocalizationTests.fields(FeatureStrings.cpuCores(.zhHK)),
                     "CPU labels share the Traditional Chinese translation")
        let baseline = LocalizationTests.fields(FinderNewFileStrings.localized("en-US"))
        for missing in ["", "en_GB", "nl-NL", "fr "] {
            suite.expect(LocalizationTests.fields(FinderNewFileStrings.localized(missing)) == baseline,
                         "Finder uses English for unsupported or inexact codes")
        }
        typealias Card = NotchClipboardCardSize
        let item = UUID()
        let body = String(repeating: "漢字 and text ", count: 5)
        for width: CGFloat in [84, 480, 84, .nan, .infinity] {
            let height = Card.openHeight(text: body, width: width, id: item)
            suite.expect(height.isFinite && height == Card.openHeight(text: body, width: width),
                         "cached and fresh clipboard layout agree after resizing")
        }
    }
}
