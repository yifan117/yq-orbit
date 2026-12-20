// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitUpgradesRegressionTests {
    private typealias Updates = AppUpdatesSupport

    static func run(_ suite: TestSuite) {
        for (raw, expected) in [("2.1-abcdef1+notes", "2.1"), ("2.1-abcdef1+12", "2.1-abcdef1-12"),
                                ("2.1-abcdef1+", "2.1"), ("2.1-abcdef1+12+3", "2.1"),
                                ("2.1-ABCDEF1", "2.1-ABCDEF1"), ("dev+1", "dev+1"),
                                ("2.1+１２", "2.1"), ("2.1+9", "2.1-9")] {
            suite.expect(Updates.catalogRelease(raw, installedVersion: "2.1") == expected, "catalog metadata \(raw)")
        }
        for (raw, hidden) in [("1.2.0099", false), ("1.2.0100", true), ("1.2.0.1", true),
                              ("1.3.0.1", false), ("1.2-09", true), ("1.2-009", false),
                              ("1.2-", false), ("", false), ("-2", false), ("1.2-９", false),
                              ("1.2.0-7", true), ("1.2-1-2", false)] {
            suite.expect(Updates.catalogOnlyAddsUnreportedParts(raw, installedVersion: "v01.2,7") == hidden,
                         "unreported catalog parts \(raw)")
        }
        suite.expect(!Updates.catalogOnlyAddsUnreportedParts("2-7", installedVersion: "2")
                     && !Updates.catalogOnlyAddsUnreportedParts("1.2-7", installedVersion: "1.2-6")
                     && !Updates.catalogOnlyAddsUnreportedParts("1.2-7", installedVersion: "1.2.1"),
                     "short revisions require a matching dotted release without its own dash")
    }
}
