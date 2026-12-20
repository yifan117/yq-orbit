// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import Foundation

enum OrbitInstallerRegressionTests {
    static func run(_ suite: TestSuite) {
        let arguments = ["/bin/sh", "-c", #"test "$1" = "A B" && test "$2" = "C'D" && exit 23"#,
                         "fixture", "A B", "C'D"]
        let command = DetachedProcess.detachedShellCommand(
            quotedArgv: arguments.map(UpdateInstallerSupport.shellSingleQuoted).joined(separator: " "))
        suite.expect(command.hasSuffix(" &"), "the installer helper runs asynchronously")
        let foreground = String(command.dropLast(2))
        for branch in [foreground, foreground.replacingOccurrences(of: "/usr/bin/perl", with: "/dev/null/missing")] {
            let probe = "set -- outer; " + branch + "\ncode=$?; test \"$1\" = outer || exit 99; exit \"$code\""
            let result = BoundedProcessRunner.run("/bin/sh", ["-c", probe], timeout: 5, maxOutputBytes: 128)
            suite.expect(!result.timedOut && result.status == 23,
                         "the helper preserves quoted values, parent arguments and the child exit status")
        }
    }
}
