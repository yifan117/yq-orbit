// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: parse shell exports with bounded key and value splitting.

import Foundation

/// The environment `brew` runs with. An app launched from Finder gets launchd's
/// environment, not the one a Terminal has after `~/.zprofile`, so a proxy or a
/// mirror exported there never reached the brew this app runs (issue #1290).
/// The login shell is asked once per launch for its exports, and only the names
/// brew itself keeps (the filter in `bin/brew`) are handed on.
enum HomebrewEnvironment {
    /// The app's own environment plus the login shell's proxy and HOMEBREW_*
    /// exports. The first read runs the login shell and may take up to twice
    /// `loginShellTimeout`, so it belongs on a work queue; a shell that fails
    /// or stalls contributes nothing and brew runs as before.
    static let forBrew: [String: String] = ProcessInfo.processInfo.environment
        .merging(exportsFromLoginShell(shellPath: HomebrewCommandBuilder.currentShellPath)) { _, shell in shell }

    static let loginShellTimeout: TimeInterval = 10

    /// brew's own list: the lowercase proxy names curl and git read, the
    /// uppercase ones brew forwards, and every HOMEBREW_* setting.
    static let passedThroughNames: Set<String> = [
        "http_proxy", "https_proxy", "ftp_proxy", "no_proxy", "all_proxy",
        "HTTPS_PROXY", "FTP_PROXY", "ALL_PROXY",
    ]

    static func isPassedThrough(_ name: String) -> Bool {
        passedThroughNames.contains(name) || name.hasPrefix("HOMEBREW_")
    }

    static func passthrough(_ environment: [String: String]) -> [String: String] {
        environment.filter { isPassedThrough($0.key) }
    }

    /// Printed immediately before the dump so the startup files' own output
    /// can be told from it. Startup writes no trailing NUL, so without this the
    /// greeting and the first entry arrive as one NUL-terminated run and that
    /// entry is lost, and the first entry can be the proxy or mirror setting.
    static let dumpMarker = "__YQUTILITIES_ENV_DUMP__"

    /// Set for both runs so a startup file can tell it is only being read for
    /// its exports and skip slow or interactive work, the way editors that read
    /// the shell environment mark their run: `[[ -n $YQUTILITIES_RESOLVING_ENVIRONMENT ]]`.
    /// The run is a child of this app, so a protected folder a startup file
    /// touches asks for access in YQUtilities's name.
    static let resolvingVariable = "YQUTILITIES_RESOLVING_ENVIRONMENT"

    /// A login shell reads `~/.zprofile`; an interactive one also reads
    /// `~/.zshrc`, which is where a proxy line is just as likely to live, so a
    /// Terminal window's environment needs both. `env -0` ends each entry with
    /// NUL so a value may contain anything, newlines included.
    static func loginShellCommand(shellPath: String, interactive: Bool = true) -> HomebrewCommand {
        HomebrewCommand(executable: shellPath,
                        arguments: (interactive ? ["-l", "-i"] : ["-l"])
                            + ["-c", "printf %s \(dumpMarker); /usr/bin/env -0"])
    }

    static func loginShellEnvironment(base: [String: String]) -> [String: String] {
        base.merging([resolvingVariable: "1"]) { _, resolving in resolving }
    }

    /// The login shell's exports that brew keeps.
    static func exportsFromLoginShell(shellPath: String,
                                      timeout: TimeInterval = loginShellTimeout,
                                      baseEnvironment: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: String] {
        passthrough(loginShellExports(shellPath: shellPath, timeout: timeout, baseEnvironment: baseEnvironment))
    }

    /// Every export a Terminal window's shell has. A `.zshrc` that takes the
    /// shell over, a multiplexer autostart that fails without a terminal and
    /// exits or an `exec` into another shell, ends the interactive run before
    /// the marker. The plain login run still finds the `~/.zprofile` exports
    /// then, so it is tried whenever the interactive one gives no dump. Both
    /// run in a session of their own, so an app started from a terminal gets
    /// the same result as one started from Finder instead of a shell stopped
    /// for trying to take that terminal over.
    static func loginShellExports(shellPath: String,
                                  timeout: TimeInterval = loginShellTimeout,
                                  baseEnvironment: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: String] {
        if shellPath.isEmpty { return [:] }
        let environment = loginShellEnvironment(base: baseEnvironment)
        let marker = Data(dumpMarker.utf8)
        func dump(interactive: Bool) -> [String: String]? {
            let shell = loginShellCommand(shellPath: shellPath, interactive: interactive)
            let process = BoundedProcessRunner.runInNewSession(shell.executable, shell.arguments,
                                                              timeout: timeout, maxOutputBytes: 1024 * 1024,
                                                              environment: environment)
            guard !process.timedOut, process.status == 0, process.output.range(of: marker) != nil else { return nil }
            return parse(nullSeparated: process.output)
        }
        // An empty but correctly marked environment is a successful read.
        return dump(interactive: true) ?? dump(interactive: false) ?? [:]
    }

    /// Everything up to and including the marker is whatever the startup files
    /// wrote: a greeting, a warning about a tool that is gone, or a shell's own
    /// "no job control" line, since stdout and stderr arrive on the one pipe.
    /// The last occurrence is the real one: an earlier one can only be startup
    /// echoing it, which belongs to the part being dropped. An entry whose name
    /// is not an identifier is still dropped, which is what is left of a
    /// greeting from a shell that never reached the marker at all.
    static func parse(nullSeparated data: Data) -> [String: String] {
        let start = data.range(of: Data(dumpMarker.utf8), options: .backwards)?.upperBound ?? data.startIndex
        return data[start...].split(separator: 0).reduce(into: [:]) { exports, field in
            let pair = field.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return }
            let key = String(decoding: pair[0], as: UTF8.self)
            if key.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil {
                exports[key] = String(decoding: pair[1], as: UTF8.self)
            }
        }
    }
}
