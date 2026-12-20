#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-packages.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

template = Path("Tests/OrbitPackages/Fixtures.swift").read_text()
def insert(marker, source, *prefixes):
    global template
    path = "Sources/YQUtilities/" + source + ".swift"
    body = "".join(declaration(path, prefix) for prefix in prefixes)
    if marker == "CleanerView":
        # declaration() starts at the property, after any result builder attribute.
        for name in ("scanIntroduction", "idleDownloads", "scheduleDetails", "scheduleNotifications", "scheduleRunTimes"):
            body = body.replace("private var " + name + ":", "@ViewBuilder private var " + name + ":")
    template = template.replace("// " + marker + "\n", body)

insert("Models", "Services/Homebrew/HomebrewSupport", "enum HomebrewPackageKind:", "struct HomebrewPackageUpdate:",
       "struct HomebrewCaskRecord:")
template = template.replace("// Suite", declaration("Tests/TestSuite.swift", "final class TestSuite"))
insert("Discovery", "Services/AppUpdates/AppUpdatesService", "    private static func folderApplicationPaths(",
       "    private static func applicationPaths(in")
insert("Cleaner", "Services/Cleaner/JunkCleaner", "    private static func hasLivingLeftoverOwner(")
insert("Removal", "Services/Uninstall/AppUninstaller", "    private static func removalIsStillSafe(")
insert("Sleep", "Services/SelfUninstall", "    private static func restoreSleepBeforeRemoval(")
insert("Identity", "Services/KillProcess/KillProcessService", "    private static func currentStartTime(",
       "    private static func executablePath(")
insert("Install", "Services/DiskImageInstaller/DiskImageInstallerService", "    private enum InstallFailure",
       "    private enum InstallOutcome", "    private struct InstallResult", "    private func beginInstall(",
       "    private func showInstallResult(")
insert("CleanerView", "UI/Cleaner/CleanerView", *("    private var " + name + ":" for name in
       ("idleState", "scanIntroduction", "idleDownloads", "scheduleDetails", "schedulePickers",
        "scheduleNotifications", "scheduleRunTimes")))
Path(sys.argv[1]).write_text(template)
PY
services=Sources/YQUtilities/Services
swiftc -j 1 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    "$services"/AppUpdates/{AppUpdatesSupport,AppUpdateFeedSupport}.swift "$services"/Cleaner/CleanerSupport.swift \
    "$services"/Uninstall/UninstallerSupport.swift "$services"/SudoersSupport.swift \
    Tests/OrbitPackagesRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
