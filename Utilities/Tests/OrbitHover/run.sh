#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified 20 December 2026 by YQ Software Solutions. Exercise hosted menu sampling.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/orbit-hover.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

print(Path("Tests/OrbitHover/Hosted.swift").read_text())
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print("extension Monitor {")
print(declaration("Sources/YQUtilities/Services/Notch/NotchService.swift",
                  "    private func readHostedStatusItems("))
print("}")
print("let suite = TestSuite()")
print("Monitor.check(suite)")
print("suite.finish()")
PY
swiftc -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" "$scratch/main.swift" -o "$scratch/checks"
"$scratch/checks"
