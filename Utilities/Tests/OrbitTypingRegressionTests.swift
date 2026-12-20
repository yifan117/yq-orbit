// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitTypingRegressionTests {
    static func run(_ suite: TestSuite) {
        let id = UUID()
        let original: [String: Any] = [
            "id": id.uuidString, "name": "Greeting", "trigger": "hi", "replacement": "Olá",
            "expansion": "immediate", "enabled": false
        ]
        func decode(_ row: [String: Any]) -> [TextSnippet] {
            TextSnippetSupport.decode(try? JSONSerialization.data(withJSONObject: [row]))
        }
        var expected = TextSnippet(id: id, name: "Greeting", trigger: "hi",
                                   replacement: "Olá", expansion: .immediate, enabled: false)
        suite.expect(decode(original) == [expected], "original rows retain identity and disabled state")
        for key in original.keys {
            var incomplete = original
            incomplete.removeValue(forKey: key)
            suite.expect(decode(incomplete).isEmpty, "a missing required field rejects the row (\(key))")
        }
        var row = original
        for key in ["ignoresCase", "folder", "showsInLibrary"] {
            row[key] = NSNull()
            suite.expect(decode(row) == [expected], "null behaves like a missing option (\(key))")
            var invalid = row
            invalid[key] = ["invalid"]
            suite.expect(decode(invalid).isEmpty, "malformed options cannot silently default (\(key))")
        }
        row["ignoresCase"] = true
        row["folder"] = "  🌿  "
        row["showsInLibrary"] = false
        expected.ignoresCase = true
        expected.folder = "  🌿  "
        expected.showsInLibrary = false
        suite.expect(decode(row) == [expected], "explicit options survive without trimming or coercion")
    }
}
