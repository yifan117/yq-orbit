// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitLookupRegressionTests {
    static func run(_ suite: TestSuite) {
        let legacy = #"{"name":"Find","destination":"path","runsDirectly":null}"#
        let data = Data("[\(legacy),\(legacy)]".utf8)
        let links = CommandBarLinks.decode(data)
        suite.expect(links.count == 2 && Set(links.map(\.id)).count == 2 &&
                     links.allSatisfy { $0.kind == .link && !$0.runsWithoutArgument && !$0.runsDirectly },
                     "legacy links get distinct identities and no implicit execution rights")
        suite.expect(CommandBarLinks.decode(CommandBarLinks.encode(links)) == links,
                     "new identities persist on the next save")
        for field in [#""kind":"unknown""#, #""runsDirectly":1"#, #""id":"invalid""#] {
            let broken = Data("[\(legacy),{\(field)}]".utf8)
            suite.expect(CommandBarLinks.decode(broken).isEmpty, "reject malformed fields in the list: \(field)")
        }

        let bar = FeatureStrings.commandBar(.enUS)
        let math = CommandBarFeatureTests.CopyAnswerHost.answerEntry(for: "  ([2+3 =\n", bar: bar)
        suite.expect(math?.subtitle == "([2+3]) · " + bar.copyHint && math?.reusableExpression == "5",
                     "virtual closing brackets replace the trailing equals only in the hint")
        let color = CommandBarFeatureTests.CopyAnswerHost.answerEntry(for: "  #aBc\n", bar: bar)
        suite.expect(color?.title == "#aBc" && color?.isColor == true && color?.countsUsage == false,
                     "colour preview preserves the spelling without outer whitespace or usage learning")
    }
}
