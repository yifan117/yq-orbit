#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-$PWD}/orbit-tools.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

def service(file, *names):
    path = "Sources/YQUtilities/Services/" + file + ".swift"
    return "".join(declaration(path, "    " + name) for name in names)

brew = "Sources/YQUtilities/Services/Homebrew/HomebrewSupport.swift"
settings = "Sources/YQUtilities/UI/Uninstall/UninstallerView.swift"
panel = "Sources/YQUtilities/UI/MenuPanel/PanelUninstallerView.swift"
kill = service("KillProcess/KillProcessService", "private enum DirectKillResult",
               "private struct KillTarget", "private static func attemptDirectKill(")
# The fixture must never be able to signal a process.
assert kill.count("Darwin.kill(") == 1

def status(path):
    return declaration(path, "    private var homebrewStatus:").replace(
        "    private var homebrewStatus:", "    @ViewBuilder private var homebrewStatus:")

parts = {
    "records": "".join(declaration(brew, s) for s in
                       ("enum HomebrewPackageKind:", "struct HomebrewPackageUpdate:", "struct HomebrewCaskRecord:")),
    "store": service("AppUpdates/AppUpdatesService", "private struct SourceResult {",
                     "private func storeFindings(", "func update(_ item:", "func openAppStoreUpdates("),
    "kill": kill.replace("Darwin.kill(", "recordSignal("),
    "mount": service("DiskImageInstaller/DiskImageInstallerService", "private func inspect("),
    "terminal": service("Homebrew/HomebrewManager", "private func openTerminal("),
    "preferences": service("SelfUninstall", "private static func removePreferences("),
    "cleanup": service("Uninstall/AppUninstaller", "private static func removeCommandBarState("),
    "markers": service("Update/UpdateInstallerSupport", "static func installFailureCode(",
                       "static func shouldForceAdminInstall("),
    "installer": service("Update/UpdateService", "private func launchInstaller(",
                         "private func consumeInstallResult(", "private func reportInstallFailure("),
    "settings": declaration(settings, "    enum HomebrewStatus {") + status(settings),
    "panel": status(panel),
}
source = Path("Tests/OrbitTools/Checks.swift").read_text()
for name, body in parts.items():
    marker = "// insert " + name + "\n"
    assert source.count(marker) == 1, name
    source = source.replace(marker, body)
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/{BoundedProcessRunner,AppUpdates/AppUpdatesSupport}.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
