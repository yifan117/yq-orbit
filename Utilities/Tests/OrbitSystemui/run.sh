#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/OrbitSystemui.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
python3 -B - "$scratch" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

fixtures = Path("Tests/OrbitSystemui")
source = "import AppKit\nimport SwiftUI\n"
source += declaration("Tests/TestSuite.swift", "final class TestSuite {")
for name in ["Panel", "Services", "Settings"]:
    source += (fixtures / (name + ".swift")).read_text()

def inject(host, file, *prefixes):
    global source
    source += "extension " + host + " {\n"
    for prefix in prefixes:
        part = declaration("Sources/YQUtilities/" + file + ".swift", "    " + prefix.lstrip("@"))
        if prefix.startswith("@"):
            part = part.replace("    private ", "    @ViewBuilder private ", 1)
        source += part
    source += "}\n"

inject("Panel", "App/AppDelegate", "private func toggleMainPopover(", "private func correctedPopoverMidX(",
       "private func statusScreen(", "private func returnActivation(", "private func presentUpdateIntros(")
inject("Awake", "Services/KeepAwakeManager", "func refreshPasswordlessStatus(", "private func finishClamshellRestore(")
inject("Migration", "Core/BundleMigration", "private static func retireStrayOldBundle(")
inject("Thumbnails", "Services/Wallpaper/WallpaperService", "static func loadSync(", "static func matchesGeneration(",
       "private static func key(")
inject("Settings", "UI/Settings/EnergySettings", "private var keepAwakeOptionsCard:", "private func awakeOption(",
       "private var jiggleOptions:", "private var batteryLimitRow:", "@private var lidOptions:", "private var clamshellCaption:",
       "private func displayRow(", "@private func brightnessControls(")
inject("Settings", "UI/Settings/HomebrewSettings", "private var detailPane:", "@private var detailNotices:")
inject("Settings", "UI/Theme", "@private var surface:", "private var glassTintOpacity:")
source += """
let suite = TestSuite()
OrbitSystemuiRegressionTests.run(suite)
Panel().check(suite)
Awake().check(suite)
Migration.check(suite)
Thumbnails.check(suite)
MainActor.assumeIsolated { var settings = Settings(); settings.check(suite) }
suite.finish()
"""
Path(sys.argv[1], "main.swift").write_text(source)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target "$(uname -m)-apple-macosx14.0" \
    Tests/OrbitSystemuiRegressionTests.swift Sources/YQUtilities/Core/ColorValue.swift \
    Sources/YQUtilities/App/StatusItemAnchorSupport.swift Sources/YQUtilities/Services/Switcher/SpaceHopSupport.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
