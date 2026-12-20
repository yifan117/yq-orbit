#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/dimming.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/build/dimming-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

directory = "Sources/YQUtilities/Services/Display/"
service = directory + "BrightnessService.swift"
support = directory + "BrightnessSupport.swift"
fixture = Path("Tests/OrbitDimming/Fixture.swift.in").read_text()
methods = "".join(declaration(service, "    private func " + name + "(")
                  for name in ("tearDownDisplayControls", "runFunctionKeyTap",
                               "clearFunctionKeyThread", "stepDisplayBrightness"))
model = declaration(support, "    enum KeyStep:") + declaration(support, "    static func shortcutDisplay(")
step, = [line for line in Path(support).read_text().splitlines() if line.startswith("    static let brightnessKeyStep =")]
for marker, body in [("// METHODS", methods), ("// MODEL", step + "\n" + model),
                     ("// SUITE", declaration("Tests/TestSuite.swift", "final class TestSuite {"))]:
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, body)
Path(sys.argv[1]).write_text(fixture)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
