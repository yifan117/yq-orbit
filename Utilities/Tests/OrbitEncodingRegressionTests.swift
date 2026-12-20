// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Check editor ownership across consecutive exports.

import Foundation

enum OrbitEncodingRegressionTests {
    static func run(_ suite: TestSuite) {
        let actions = RecorderExportActionFixture()
        let target = URL(fileURLWithPath: "/fixture/clip.gif")
        var deliveries: [URL] = []
        for failure in [RecorderExporter.Failure.cancelled, .writeFailed] {
            actions.run(.gif, to: target) { deliveries.append($0) }
            actions.model.completion?(failure)
            suite.expect(!actions.exported && deliveries.isEmpty, "failed exports never deliver a file")
        }
        actions.run(.gif, to: target) {
            suite.expect(actions.exported, "the recording is safe before the save callback")
            deliveries.append($0)
        }
        actions.model.completion?(nil)
        let copy = target.appendingPathExtension("copy")
        actions.run(.gif, to: copy, rememberDestination: false) { deliveries.append($0) }
        actions.model.completion?(nil)
        suite.expect(actions.exported && deliveries == [target, copy],
                     "clipboard work preserves a previous successful save and routes its own URL")
    }
}
