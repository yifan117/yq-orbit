#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-tiling.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration as read

root = "Sources/YQUtilities/Services/"
layout = root + "WindowLayout/WindowLayoutService.swift"
support = root + "WindowLayout/WindowLayoutSupport.swift"
gesture = root + "WindowLayout/WindowGestureSupport.swift"

print("import CoreGraphics\nimport Foundation")
print(read("Tests/TestSuite.swift", "final class TestSuite"))
# Use the action cases without the app's shortcut and localisation dependencies.
action = read(support, "enum WindowLayoutAction:")
print(action.split("    static let shortcutActions:")[0] + "}\n#sourceLocation()")
for prefix in ["enum WindowLayoutMargin {", "enum WindowLayoutGeometry {", "struct WindowLayoutFrame:",
               "struct WindowLayoutSettledFrame:", "struct WindowLayoutWindowKey:"]:
    print(read(support, prefix))
for prefix in ["struct WindowGestureResizeEdges:", "struct WindowLayoutPointerDemand:", "enum WindowEdgeSnapSystemDrag {"]:
    print(read(gesture, prefix))
for prefix in ["struct PendingWindowGesture", "struct WindowPointerGesture", "enum WindowEdgeSnapPointerInput"]:
    print(read(layout, "private " + prefix).replace("private ", "", 1))
for host, source, methods in [
    ("Bookmarks", root + "Wallpaper/WallpaperService.swift", ["removeOwnBookmark", "clearExclusions"]),
    ("Layout", layout, ["scheduleSettledFrameRefresh", "recordLateResize", "accepted", "cancelSettle",
                        "promote", "snapWindowForMove"]),
]:
    print("extension " + host + " {")
    for method in methods:
        print(read(source, "    private func " + method + "("))
    print("}")
for name in ["Wallpaper", "Layout"]:
    print(Path("Tests/OrbitTiling/" + name + ".swift.in").read_text())
PY
swiftc -j 1 -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$scratch/main.swift" Tests/OrbitTilingRegressionTests.swift -o "$scratch/check"
"$scratch/check" "$scratch"
