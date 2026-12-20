#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "$PWD/tiles-tests.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
services = root + "Services/"
gesture = services + "WindowLayout/WindowGestureSupport.swift"
print("import AppKit\nimport SwiftUI")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(root + "Core/Localization.swift", "enum CountAgreement"))
for prefix in ["enum WindowDirectionalModifierInputPolicy", "struct WindowDirectionalModifierPointerSnapshot",
               "enum WindowDirectionalModifierStartupOutcome", "enum WindowDirectionalModifierStartupGuard",
               "struct WindowLayoutPointerDemand"]:
    print(declaration(gesture, prefix))
print(Path("Tests/OrbitTiles/Fixtures.swift").read_text())
for host, file, methods in [
    ("Watch", "Services/SpacesOrder/SpacesOrderHold.swift", ["watch(", "scheduleRearrangementCheck("]),
    ("Layout", "Services/WindowLayout/WindowLayoutService.swift", ["pruneWindowState(", "handlePointerTapEvent("]),
    ("Picker", "UI/WindowGestureControls.swift", ["zoneCell(", "areaName("]),
]:
    print("extension " + host + " {")
    for method in methods:
        print(declaration(root + file, "    private func " + method))
    print("}")
print("extension Tile {")
print(declaration(root + "UI/Shelf/ShelfTilesView.swift", "    override func mouseUp(")
      .replace("override func", "func", 1))
print("}")
PY
swiftc -j 1 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/{PrivateFileStore,Shelf/ShelfSupport}.swift \
    Tests/OrbitTilesRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
