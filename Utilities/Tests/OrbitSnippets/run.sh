#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-snippets.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

services = "Sources/YQUtilities/Services/"
support = services + "Clipboard/ClipboardHistorySupport.swift"
source = "import Foundation\nimport CoreGraphics\n" + declaration("Tests/TestSuite.swift", "final class TestSuite")
source += declaration(support, "enum ClipboardHistoryWindowPlacement")
source += declaration(support, "enum ClipboardHistoryWindowSizing")
source += Path("Tests/OrbitSnippets/Fixtures.swift.inc").read_text()
for label, file, prefix in [
    ("POSITION", "Clipboard/ClipboardHistoryService", "    private func position("),
    ("FINISH", "Finder/FinderCutPaste", "    private func finishPaste("),
]:
    assert source.count("// " + label) == 1
    source = source.replace("// " + label, declaration(services + file + ".swift", prefix))
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -swift-version 5 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    -target "$(uname -m)-apple-macosx14.0" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
