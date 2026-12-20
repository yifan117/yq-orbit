#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Run Shelf handlers with synthetic events only.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-drawer.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration
shelf = "Sources/YQUtilities/Services/Shelf/ShelfService.swift"
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration("Sources/YQUtilities/Core/Localization.swift", "enum CountAgreement"))
print(Path("Tests/OrbitDrawer/Fixtures.swift").read_text())
print("extension ShelfService {")
for method in ["struct Item:", "private func registerHotkey(", "private func unregisterHotkey(",
               "private func startDragMonitor(", "private func handleDrag(", "func handleShortcut(",
               "private func restoredItem(", "private static func batchFace(", "private func batchItem("]:
    print(declaration(shelf, "    " + method))
print("}")
print("func runDrawerTests() {")
print("let suite = TestSuite()")
print("OrbitDrawerRegressionTests.run(suite)")
print("ShelfService().check(suite)")
print("suite.finish()")
print("}\nrunDrawerTests()")
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    Sources/YQUtilities/Services/{PrivateFileStore,Shelf/ShelfSupport}.swift \
    Tests/OrbitDrawerRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
