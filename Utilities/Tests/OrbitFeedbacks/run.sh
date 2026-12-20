#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-feedbacks.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - > "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/"
support = base + "Switcher/SwitcherSupport.swift"
print(Path("Tests/OrbitFeedbacks/Fixtures.swift").read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite {"))
print("extension Mascot {")
print(declaration(base + "Notch/NotchService.swift", "    fileprivate func flushMascotReaction("))
print("}\nenum SwitcherSupport {")
print(declaration(support, "    struct CaptureQuadCorners:"))
print(declaration(support, "    static func opaqueQuadCorners("))
print("}\nextension Strip {")
print(declaration(base + "Switcher/WindowPreviewProvider.swift", "    private static func rectifiedStripCapture("))
print("}")
PY
swiftc -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" "$scratch/main.swift" -o "$scratch/checks"
"$scratch/checks"
