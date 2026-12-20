#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-regions.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - "$scratch/Extracted.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

selection = "Sources/YQUtilities/Services/QuickTools/ScreenshotSelectionController.swift"
def extend(host, *members):
    return "extension " + host + " {\n" + "".join(
        declaration(selection, "    private " + member) for member in members) + "}\n"

Path(sys.argv[1]).write_text(
    Path("Tests/OrbitRegions/Fixtures.swift").read_text()
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(selection, "private struct CaptureKeyHint:")
    + declaration(selection, "private struct CaptureChromeBackdrop")
    + extend("Guide", "var standardGuide:", "var standardHints:")
    + extend("Loupe", "func drawLoupeInfo(", "func loupeLabel(", "func loupeLayout("))
PY
swiftc -swift-version 5 -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -target "$(uname -m)-apple-macosx14.0" -parse-as-library "$scratch/Extracted.swift" -o "$scratch/check"
"$scratch/check"
