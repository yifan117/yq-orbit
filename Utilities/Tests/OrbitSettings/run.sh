#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/OrbitSettings.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$scratch/cache}"

# Compile only the editor methods, substituting in-memory services.
python3 -B - "$scratch" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

folder = "Sources/YQUtilities/UI/Settings/"
def methods(file, names):
    return "".join(declaration(folder + file + ".swift", "    private func " + name + "(")
                   .replace("    private func ", "    func ", 1) for name in names.split())

source = Path("Tests/OrbitSettings/Editors.swift").read_text()
parts = {
    "Radial": methods("RadialMenuSettings", "editLevel upsert remove move swap reorder deleteProfile"),
    "Finder": methods("FinderNewFileSettings", "save remove commitEntries"),
    "Mouse": methods("MouseButtonSettings", "handleCapture captureRefusal handleSpacesCapture"),
    "Links": methods("URLCleanerSettings", "setDisabled addParameter remove"),
    "Layout": methods("WindowLayoutSettings", "save clear"),
    "Central": methods("ShortcutsSettings", "save"),
    "Rename": methods("CutPasteSettings", "saveRenameShortcut"),
}
for host, body in parts.items():
    source += "\nextension " + host + " {\n" + body + "}\n"
source += "\n" + declaration(folder + "ShortcutsSettings.swift", "enum SettingsShortcutEditor {").replace("enum SettingsShortcutEditor", "@MainActor enum SettingsShortcutEditor")
Path(sys.argv[1], "main.swift").write_text(source)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$scratch/main.swift" \
    Sources/YQUtilities/OrbitCore/LinkFilter.swift -o "$scratch/editors"
"$scratch/editors"
