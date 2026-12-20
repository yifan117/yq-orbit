#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 20 December 2026 by YQ Software Solutions.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-activity.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

# The input sequence, grid and menu reader are production code. Replace
# preference access, event delivery, AX measurement and the two queues.
python3 -B - > "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/"
notch = base + "Notch/NotchService.swift"
support = base + "Notch/NotchSupport.swift"
grid = base + "QuickTools/QuickToolsSupport.swift"
gesture = base + "Notch/NotchGestureSupport.swift"
print(Path("Tests/OrbitActivity/Fixture.swift").read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print("enum QuickToolsSupport {")
for prefix in ("enum GridDirection", "enum GridFlow", "static func gridIndex(after index: Int,\n",
               "static func gridIndex(after index: Int, count:"):
    print(declaration(grid, "    " + prefix))
print("}\nenum NotchSupport {")
for prefix in ("static func adjacentModule(", "private static func neighbour<", "static func gestureIsOverHeader("):
    print(declaration(support, "    " + prefix))
print("}")
source = declaration(gesture, "struct NotchGestureSupport {")
enabled = declaration(gesture, "    static func isEnabled(")
body = enabled.split("\n", 1)[1].split("\n#sourceLocation()")[0]
assert source.count(body) == 1
print(source.replace(body, "    static func isEnabled() -> Bool { true }"))
print("extension Island {")
for method in ("readMenuSpace", "handleGesture", "handleSectionKey"):
    print(declaration(notch, "    private func " + method + "(").replace("private func", "func", 1))
print("}")
print(Path("Tests/OrbitActivity/Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
