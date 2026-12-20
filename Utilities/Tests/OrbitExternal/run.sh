#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-external.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration
directory = "Sources/YQUtilities/Services/Display/"
service = directory + "BrightnessService.swift"
support = directory + "BrightnessSupport.swift"
source = Path("Tests/OrbitExternal/Fixture.swift.in").read_text()
members = [
    "    private struct GammaTable {", "    private struct ExternalService {",
    "    enum DisplayControlFailure:", "    func isDisplayPending(",
    "    func toggleDisplay(", "    private static func externalServices(",
]
body = "".join(declaration(service, member) for member in members)
model = "".join(declaration(support, member) for member in [
    "    struct ServiceIdentity {", "    struct DisplayTopology:",
    "    static func canDisableDisplay(", "    static func drawableDisplayIDs(",
    "    static func ddcChipAddress(",
])
for marker, code in [("// SERVICE", body), ("// MODEL", model),
                     ("// ASSERTIONS", declaration("Tests/TestSuite.swift", "final class TestSuite"))]:
    assert source.count(marker) == 1
    source = source.replace(marker, code)
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
