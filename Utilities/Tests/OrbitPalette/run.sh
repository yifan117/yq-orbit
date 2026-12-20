#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-palette.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
export SWIFT_MODULECACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
export CLANG_MODULE_CACHE_PATH="$SWIFT_MODULECACHE_PATH"

# Extract the app methods unchanged. The fixture shadows all system boundaries.
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Tests')
from generate_sources import declaration
service = "Sources/YQUtilities/Services/CommandBar/CommandBarService.swift"
clipboard = "Sources/YQUtilities/Services/Clipboard/ClipboardHistorySupport.swift"
Path(sys.argv[1]).write_text(
    "import Foundation\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + declaration(clipboard, "enum ClipboardHistoryPasteTarget {")
    + "extension Host {\n"
    + declaration(service, "    private func startBackgroundLoads(")
    + declaration(service, "    private func paste(_ entry:")
    + "}\n"
    + Path("Tests/OrbitPalette/Fixture.swift").read_text())
PY
swiftc -j 1 -module-cache-path "$SWIFT_MODULECACHE_PATH" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
