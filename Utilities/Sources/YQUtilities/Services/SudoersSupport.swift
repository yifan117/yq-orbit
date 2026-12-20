// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 to parse pmset fields and build the UID rule.

import Foundation

enum SudoersSupport {
    static func sleepDisabled(inPmsetOutput output: String) -> Bool {
        // Preserve the substring match across whitespace, including line breaks.
        let fields = output.split(whereSeparator: \.isWhitespace)
        return zip(fields, fields.dropFirst()).contains { name, value in
            value.first == "1" && name.hasSuffix("SleepDisabled")
        }
    }

    // Numeric IDs also cover SSO accounts with email-style short names (#915).
    static func clamshellRule(uid: uid_t) -> String {
        let command = "/usr/bin/pmset disablesleep"
        return "#\(uid) ALL=(root) NOPASSWD: \(command) 1, \(command) 0"
    }
}
