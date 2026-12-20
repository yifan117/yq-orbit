// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitPasteRegressionTests {
    static func run(_ suite: TestSuite) {
        let resolve = TextSnippetSupport.resolvedTimeZoneIdentifier(for:matches:)
        let tokyo = ["Asia/Tokyo"]
        suite.expect(resolve("", tokyo) == nil, "empty input cannot confirm a stale selection")
        suite.expect(resolve("america/new YORK", tokyo) == "America/New_York",
                     "normalised full names take precedence over supplied matches")
        suite.expect(resolve("pSt", []) == "America/Los_Angeles",
                     "abbreviation wins even when picker results are empty")
        suite.expect(resolve("tokyo", []) == nil && resolve("tokyo", nil) == tokyo.first,
                     "only an absent result list triggers a search")
        suite.expect(resolve("asia", tokyo) == tokyo.first && resolve("asia", tokyo + tokyo) == nil,
                     "confirmation requires exactly one supplied row")
    }
}
