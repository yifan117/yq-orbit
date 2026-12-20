// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitSnapshotsRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Style = ScreenshotSupport.BackdropStyle
        do {
            let legacy = Data(#"{"kind":"none","padding":0,"cornerRadius":1}"#.utf8)
            let style = try JSONDecoder().decode(Style.self, from: legacy)
            let encoded = try JSONEncoder().encode(style)
            let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            suite.expect(object?.count == 4 && object?["kind"] as? String == "none"
                         && object?["padding"] as? Double == 0 && object?["cornerRadius"] as? Double == 1
                         && object?["blur"] as? Double == 0,
                         "Legacy presets gain a zero blur and omit all missing optional fields")
            let raw = Style(kind: .gradient, presetID: "", colors: [[1, 0, 0], [0, 0, 2]],
                            imagePath: "fixture", padding: -1, cornerRadius: 2, blur: 0.5)
            let restored = try JSONDecoder().decode(Style.self, from: JSONEncoder().encode(raw))
            suite.expect(restored == raw, "Encoding retains empty and inactive metadata before sanitisation")
            suite.expect(Style(blur: .infinity).encoded().isEmpty, "Invalid numbers propagate encoder failure")
        } catch {
            suite.expect(false, "Backdrop persistence failed with \(error)")
        }
    }
}
