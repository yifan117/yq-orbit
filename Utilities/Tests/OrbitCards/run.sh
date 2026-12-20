#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/OrbitCards.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
python3 -B - "$scratch" <<'PY'
from pathlib import Path
import re, sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
fixture = Path("Tests/OrbitCards")
out = (fixture / "Controls.swift").read_text()
brew = root + "Services/Homebrew/HomebrewSupport.swift"
for name in ["enum HomebrewPackageKind:", "struct HomebrewPackage:", "struct HomebrewPackageUpdate:",
             "struct HomebrewOperation {", "struct HomebrewPendingAction {"]:
    out += declaration(brew, name)

def methods(file, *names):
    source = root + "UI/Settings/" + file + ".swift"
    result = ""
    for name in names:
        body = declaration(source, "    private " + name.lstrip("@"))
        if name.startswith("@"):
            body = body.replace("    private ", "    @ViewBuilder private ", 1)
        result += body
    return result

panel = root + "UI/Settings/MonitorPanelConfig.swift"
out += declaration(panel, "private enum PanelConfigBlock:")
out += "extension MonitorPanelConfig {\n"
out += methods("MonitorPanelConfig", "var availableBlocks:", "func master(", "struct PanelItem:",
               "func panelItems(", "@func itemTiles(", "func summary(", "func chartSummary(",
               "func chartOption(", "@var rowLayout:")
out += methods("MouseSettings", "var scrollInversionEnabled:", "var scrollDirectionEnabled:", "var scrollCard:")
out += methods("EnergySettings", "var displaysCard:")
out += methods("HomebrewSettings", "func packageDetail(")
out += methods("ShortcutsSettings", "@func featureRows(")
out += methods("CommandBarAppShortcutsView", "func shortcutField(", "func record(", "func report(")
out += "}\n"
# Isolate every monitor preference in a separate in-memory binding.
prefs = re.findall(r'@AppStorage\(DefaultsKey\.monitor\w+\) private var (\w+ = (?:true|false))', Path(panel).read_text())
out = out.replace("// MONITOR_PREFS", "\n    ".join("@Cell var " + p for p in prefs))
out += (fixture / "Checks.swift").read_text()
Path(sys.argv[1], "main.swift").write_text(out)
PY
# Check native SwiftUI overloads before substituting eager test controls.
swiftc -j 1 -typecheck -D NATIVE -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target arm64-apple-macosx14.0 "$scratch/main.swift"
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target arm64-apple-macosx14.0 \
    "$scratch/main.swift" -o "$scratch/cards"
"$scratch/cards"
