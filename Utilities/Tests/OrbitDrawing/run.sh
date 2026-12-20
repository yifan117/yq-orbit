#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-drawing.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/Checks.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

def methods(file, *names):
    path = "Sources/YQUtilities/Services/QuickTools/" + file + ".swift"
    return "".join(declaration(path, "    " + name) for name in names)

source = Path("Tests/OrbitDrawing/Checks.swift").read_text()
source = source.replace("// @suite", declaration("Tests/TestSuite.swift", "final class TestSuite"))
noise = methods("ScreenshotRenderer", "private static func scrambleSamples(")
source = source.replace("// @noise", noise)
source = source.replace("// @support", methods("ScreenshotSupport",
    "enum BlurStrength", "static func pixelBlockSize("))
source = source.replace("// @renderer", methods("ScreenshotRenderer",
    "static func pixelatedImage(", "private static func bitmap(", "private static func sample(",
    "private static func gaussian(") + noise)
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -swift-version 5 -parse-as-library -module-cache-path "$SWIFT_MODULECACHE_PATH" \
    "$scratch/Checks.swift" Tests/OrbitDrawingRegressionTests.swift -o "$scratch/check"
"$scratch/check"
