#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-bar.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
bar = services + "CommandBar/CommandBar"
support = bar + "Support.swift"
rows = bar + "RowShortcuts.swift"
updates = services + "AppUpdates/AppUpdatesSupport.swift"

def methods(path, names):
    return "".join(declaration(path, "    " + name) for name in names)

Path(sys.argv[1]).write_text(
    "import Foundation\nimport CoreGraphics\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(support, "struct CommandBarPresentationLifecycle ")
    + declaration(support, "private extension CommandBarPresentationLifecycle.Surface ")
    + declaration(support, "struct CommandBarDeferredRowShortcut ")
    + "enum CommandBarRowShortcuts {\n"
    + methods(rows, ["struct PendingAppLaunch ", "static func hidesAppInFront("])
    + "}\nenum AppUpdatesSupport {\n"
    + methods(updates, ["struct InstalledApp:", "static func installedNumber(", "static func versionCore(",
                        "private static func numericParts(", "private static func stripLeadingZeros(",
                        "private static func compareDigits("])
    + "}\nextension Host {\n"
    + methods(bar + "Service.swift", ["private func " + name + "(" for name in [
        "show", "present", "runRow", "loadAppsIfNeeded", "loadMacSettingsIfNeeded",
        "loadKillProcessEntries"]])
    + declaration(bar + "Service.swift", "    private func runDeferredRowShortcutIfReady(")
        .replace("private func", "@discardableResult private func", 1)
    + "}\n"
    + Path("Tests/OrbitBar/Fixture.swift").read_text()
    + Path("Tests/OrbitBar/Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" \
    Tests/OrbitBarRegressionTests.swift -o "$scratch/check"
"$scratch/check"
