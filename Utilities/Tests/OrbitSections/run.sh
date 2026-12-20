#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20 for isolated menu panel checks.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/sections.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$PWD/build/sections-cache}"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

ui = "Sources/YQUtilities/UI/"
menu = ui + "MenuPanel/MenuPanelView.swift"
layout = declaration(ui + "MenuPanel/PanelLayout.swift", "enum PanelSectionID:")
source = "import SwiftUI\n" + declaration("Tests/TestSuite.swift", "final class TestSuite")
source += layout.split("    var id:")[0].replace(", Identifiable", "") + "}\n#sourceLocation()\n"
source += declaration(ui + "Settings/FeatureVisibilitySupport.swift", "enum SettingsPage:")
source += declaration(menu, "enum PanelRowMetrics")
source += Path("Tests/OrbitSections/Checks.swift").read_text()
section = declaration(menu, "    private func section(for")
source += "extension PanelProbe {\n" + section.replace("private func", "@ViewBuilder private func", 1)
source += "}\nextension ToolProbe {\n" + declaration(menu, "    private var hostedSettingsPage:")
source += "}\nextension RowProbe {\n"
for prefix in ["func rowContent(", "var showsCaption:", "var iconColor:", "var captionColor:", "var isHiddenInEditor:"]:
    source += declaration(menu, "    private " + prefix, scope="struct UtilityActionButton:")
source += "}\nMainActor.assumeIsolated { runChecks() }\n"
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
