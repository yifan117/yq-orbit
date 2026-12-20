// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Darwin
import Foundation

/// Starting something that has to outlive this app: the update installer, the
/// uninstall and rename scripts, and the relaunch helpers — every one of them
/// waits for this process to go away before it does its work.
///
/// `nohup` is not enough: it only makes the child ignore SIGHUP. The child
/// stays in this app's session and launchd job, so whatever tears that job
/// down takes the installer with it, and the swap never happens (issue #731,
/// reported under Endpoint Privilege Management). Leaving the session is the
/// property that makes the child survive, and setsid(2) is the only way to
/// get it.
enum DetachedProcess {
    /// POSIX_SPAWN_SETSID: the kernel makes the child its own session leader
    /// before it execs, so there is no window where it belongs to us.
    /// CLOEXEC_DEFAULT keeps this app's other descriptors out of a child that
    /// outlives it, as `Process` already did for the children it spawned.
    /// Returns the child pid, or throws the spawn errno.
    @discardableResult
    static func spawn(_ executablePath: String, _ arguments: [String]) throws -> pid_t {
        func check(_ status: Int32) throws {
            guard status != 0 else { return }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(status))])
        }

        var attributes: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))

        var files: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&files))
        defer { posix_spawn_file_actions_destroy(&files) }
        // Reserve the standard descriptors before the helper opens any file.
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            let mode = descriptor == STDIN_FILENO ? O_RDONLY : O_WRONLY
            try check(posix_spawn_file_actions_addopen(&files, descriptor, "/dev/null", mode, 0))
        }

        var argv: [UnsafeMutablePointer<CChar>?] = []
        defer { argv.forEach { free($0) } }
        for word in [executablePath] + arguments {
            guard let copy = strdup(word) else { throw POSIXError(.ENOMEM) }
            argv.append(copy)
        }
        argv.append(nil)
        var child: pid_t = 0
        try check(posix_spawn(&child, executablePath, &files, &attributes, argv, environ))
        return child
    }

    /// The same detachment for a command that can only travel as a shell
    /// string: the elevated installer goes through the system administrator
    /// prompt, which takes one command, not an argument vector.
    ///
    /// macOS ships no setsid(1), so the session is left by the smallest tool
    /// present on every macOS that can call setsid(2). If it is ever missing,
    /// the command falls back to the previous nohup form — a child that may
    /// still be swept away beats an update that cannot start at all.
    ///
    /// The branch is taken on whether perl is *there*, never on an exit code:
    /// perl execs the payload, so the status the shell sees is the payload's
    /// own, and an `||` fallback would rerun the whole installer — as root —
    /// every time it exited non-zero. perl therefore carries the setsid(2)
    /// failure case itself, degrading to nohup's ignored SIGHUP (a signal
    /// disposition survives exec) instead of handing the decision back.
    ///
    /// `quotedArgv` is the program and its arguments, already quoted for sh.
    static func detachedShellCommand(quotedArgv: String) -> String {
        let setsid = "/usr/bin/perl -e 'use POSIX (); "
            + "POSIX::setsid(); $SIG{HUP} = \"IGNORE\"; exec @ARGV; exit 127'"
        return "set -- \(quotedArgv); { if [ -x /usr/bin/perl ]; then exec \(setsid) \"$@\"; "
            + "else exec /usr/bin/nohup \"$@\"; fi; } >/dev/null 2>&1 &"
    }
}
