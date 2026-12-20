// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: isolate removal outcomes and sleep verification.

import Foundation
import ServiceManagement

/// `YQUtilities --uninstall`: cleanly detaches the app from the system
/// before its bundle is removed. It unregisters the fan helper daemon and the
/// login item — so no dead entry lingers in System Settings › General › Login
/// Items — restores normal sleep if a closed-lid session left it disabled, and
/// puts back the Space rearranging setting.
///
/// Used by `Tools/uninstall.sh`. Must run from the installed bundle, since
/// `SMAppService.mainApp` is scoped to the running app's bundle identifier.
enum Uninstaller {
    /// Keep diagnostics in teardown order. The script verifies the two settings
    /// independently. Only a surviving daemon changes the exit status.
    static func runAndExit() -> Never {
        let removed = FanControlService.restoreAndUnregisterForRemoval()
        report(removed, "fan helper daemon unregistered", "fan helper daemon still registered")
        if UserDefaults.standard.bool(forKey: DefaultsKey.sleepDisabledFlag) {
            report(restoreSleep(), "normal sleep restored", "sleep is still disabled")
        }
        if SpacesOrderHold.hasPendingRestore {
            report(SpacesOrderHold.restoreForRemoval(), "Space rearranging restored",
                   "Space arrangement restoration could not be confirmed")
        }
        let login = Result { try SMAppService.mainApp.unregister() }
        switch login {
        case .success: print("UNINSTALL: login item unregistered")
        case .failure: print("UNINSTALL: login item was not registered")
        }
        exit(removed ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    private static func report(_ success: Bool, _ confirmed: String, _ unresolved: String) {
        print("UNINSTALL: " + (success ? confirmed : unresolved))
    }

    /// Capture evidence before attempting the restore. This entry point runs
    /// before NSApp exists and cannot prompt for a password.
    private static func restoreSleep() -> Bool {
        let before = Shell.run("/usr/bin/pmset", ["-g"])
        if Sudoers.pmsetDisableSleep(false) { return true }
        guard before.status == 0 else { return false }
        return !SudoersSupport.sleepDisabled(inPmsetOutput: before.output)
    }
}
