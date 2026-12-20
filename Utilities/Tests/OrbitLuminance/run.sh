#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/luminance.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/build/luminance-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

suite = declaration("Tests/TestSuite.swift", "final class TestSuite {")
Path(sys.argv[1]).write_text("import Foundation\n" + suite + """
enum DefaultsKey {
    static let ddcVolumeStep = "step", ddcVolumeMinimum = "min", ddcVolumeMaximum = "max"
}
let suite = TestSuite()
OrbitLuminanceRegressionTests.run(suite)
suite.finish()
""")
PY
display=Sources/YQUtilities/Services/Display
swiftc -swift-version 5 -j 1 -whole-module-optimization -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$scratch/main.swift" "$display"/{BrightnessSupport,MonitorVolumeKeySettings}.swift \
    Tests/OrbitLuminanceRegressionTests.swift -o "$scratch/check"
"$scratch/check"
